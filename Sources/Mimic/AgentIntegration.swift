//
//  AgentIntegration.swift
//  Mimic
//
//  Created by Василий Маслов on 09.10.2026.
import Foundation
import MimicCore

struct AgentCleanupPreview: Sendable {
    let activityID: UUID
    let project: ProjectContext
    let owner: String?
    let artifacts: [ManagedArtifact]
}

/// Each owner retains its own recent previews. Bound idle owner caches separately so one active owner cannot fill the store.
struct AgentCleanupPreviews {
    private struct Session {
        let owner: String?
        var previews: [(id: UUID, value: AgentCleanupPreview)] = []
    }

    private var sessions: [Session] = []

    func preview(_ id: UUID, owner: String?) -> AgentCleanupPreview? {
        sessions.first { $0.owner == owner }?.previews.first { $0.id == id }?.value
    }

    mutating func insert(_ preview: AgentCleanupPreview, id: UUID) {
        var session = Session(owner: preview.owner)
        if let index = sessions.firstIndex(where: { $0.owner == preview.owner }) {
            session = sessions.remove(at: index)
        }
        if session.previews.count == 100 { session.previews.removeFirst() }
        session.previews.append((id, preview))
        sessions.append(session)
        if sessions.count > 64 { sessions.removeFirst() }
    }

    mutating func remove(owner: String) {
        sessions.removeAll { $0.owner == owner }
    }
}

struct AgentCleanupAdmission {
    let previewID: UUID
    let owner: String?
    let project: ProjectContext
    let reply: Task<BridgeValue, Error>
}

/// Share only in-flight work. Every caller independently checks its binding and receives its own preview ID.
@MainActor final class AgentCleanupPreviewScans {
    private struct Scope: Hashable {
        let activityID: UUID
        let root: URL
        let paths: [URL]
    }

    private let read: @Sendable ([URL], URL) async throws -> [ManagedArtifact]
    private var running: [Scope: Task<[ManagedArtifact], Error>] = [:]

    init(read: @escaping @Sendable ([URL], URL) async throws -> [ManagedArtifact] = { paths, root in
        try await ManagedArtifactReader.inspect(paths, root: root)
    }) {
        self.read = read
    }

    func inspect(_ activityID: UUID, paths: [URL], root: URL) async throws -> [ManagedArtifact] {
        try Task.checkCancellation()
        let scope = Scope(activityID: activityID, root: root, paths: paths)
        let task: Task<[ManagedArtifact], Error>
        if let existing = running[scope] {
            task = existing
        } else {
            task = Task {
                defer { running[scope] = nil }
                return try await read(paths, root)
            }
            running[scope] = task
        }
        let artifacts = try await task.value
        try Task.checkCancellation()
        return artifacts
    }

    func cancel() {
        for task in running.values { task.cancel() }
    }
}

/// Read-only requests share a running scan for the same checkout and rules. Later scans revalidate the stored file digests.
actor SourceRevisionObservations {
    private struct Scope: Hashable { let path: String; let exclusions: [String] }
    private var running: [Scope: Task<SourceRevision, Error>] = [:]
    private var recent: [(Scope, SourceRevisionReader.Observation)] = []

    func observe(path: String, exclusions: [String]) async throws -> SourceRevision {
        try Task.checkCancellation()
        let scope = Scope(path: path, exclusions: exclusions.sorted())
        let task: Task<SourceRevision, Error>
        if let existing = running[scope] {
            task = existing
        } else {
            let previous = recent.first { $0.0 == scope }?.1
            task = Task {
                defer { running[scope] = nil }
                let observation = try await Task.detached(priority: .userInitiated) {
                    try SourceRevisionReader.captureIncremental(path: scope.path, exclusions: scope.exclusions, reusing: previous)
                }.value
                recent.removeAll { $0.0 == scope }
                recent.insert((scope, observation), at: 0)
                if recent.count > 2 { recent.removeLast() }
                return observation.revision
            }
            running[scope] = task
        }
        let revision = try await task.value
        try Task.checkCancellation()
        return revision
    }
}

extension MimicIntegration {
    // MARK: - Strict public contract

    func agentRequest(_ request: MimicBridgeRequest) async throws -> BridgeValue {
        let p = request.parameters, method = request.method, thread = request.threadID
        let owner = request.threadID ?? (request.clientName == "Terminal" ? "terminal" : "desktop")
        if let helper = request.helperIdentity, helper.toolSchemaRevision != AgentWorkflow.schemaRevision, (AgentWorkflow.mutations.contains(method) || method == "get_ci_job_diagnostic") {
            return .object(["status": .string("blocked"), "code": .string("incompatibleToolSchema"), "delivery": AgentWorkflow.delivery(helper)])
        }
        if method == WorkflowContract.restoreBuildResources { return try await restoreAgentBuildResources(request) }
        if method == WorkflowContract.previewMacro { return try await previewAgentMacro(request) }
        if method == WorkflowContract.startMacro { return try await startAgentMacro(request) }
        if WorkflowContract.macroReads.contains(method) { return try macroRead(request) }
        if WorkflowContract.tools.contains(method) { return try await selectionRequest(request) }
        let keys: [String: Set<String>] = [
            "get_agent_state": ["includeActions", "includeWorkflows"], "list_activity_history": ["kind", "cursor", "limit", "status", "workflowID"],
            "start_test_catalogue": ["context", "parameters", "requestID", "workflowID", "enqueue"],
            "get_test_catalogue": ["catalogueID", "filter", "cursor", "limit"],
            "validate_selected_tests": ["catalogueID", "context", "testIdentifiers", "scope"],
            "run_verified_tests": ["selectionID", "context", "requestID", "workflowID", "enqueue"],
            "get_preparation_state": ["platform"], "get_activity_changes": ["activityID", "kind"],
            "preview_artifact_cleanup": ["activityID"], "cleanup_activity_artifacts": ["previewID", "requestID"],
            "get_build_products": ["activityID"], "select_build_product": ["activityID", "productID"],
            "run_simulator_app": ["context", "activityID", "productID", "sessionID", "requestID"],
            "open_simulator_deeplink": ["context", "sessionID", "scenarioID", "url", "requestID"],
            "prepare_simulator_scenario": ["context", "scenarioID", "requestID"],
            "start_simulator_check": ["sessionID", "workflowID", "requestID"], "get_simulator_check": ["checkID"],
            "finish_simulator_check": ["checkID"], "start_simulator_recording": ["checkID", "requestID"], "stop_simulator_recording": ["checkID"]
        ]
        let optional: Set<String> = ["includeActions", "includeWorkflows", "filter", "cursor", "limit", "status", "enqueue"]
        let optionalWorkflow = ["list_activity_history", "start_test_catalogue", "run_verified_tests"].contains(method)
        guard let allowed = keys[method], Set(p.keys).isSubset(of: allowed), allowed.subtracting(optional).subtracting(optionalWorkflow ? ["workflowID"] : []).isSubset(of: Set(p.keys)),
              p.values.allSatisfy({ value in value.string.map { $0.utf8.count <= 4096 && !$0.contains("\0") } ?? true }) else { throw failure("arguments") }
        switch method {
        case "get_agent_state":
            guard ["includeActions", "includeWorkflows"].allSatisfy({ p[$0] == nil || p[$0] == .bool(true) || p[$0] == .bool(false) }) else {
                throw failure("arguments")
            }
            if let current = project(thread) { await model.refreshPanelContext(current.path) }
            return try await agentState(thread: thread, includeActions: p["includeActions"] == .bool(true), includeWorkflows: p["includeWorkflows"] == .bool(true), helper: request.helperIdentity)
        case "get_preparation_state":
            guard project(thread) != nil, let platform = p["platform"]?.string.flatMap(BootstrapPlatform.init(rawValue:)) else { throw failure("arguments") }
            let preparation = try await preparationForCurrentBinding(thread: thread, platform: platform)
            guard preparation.project != nil else { throw failure("context") }
            return preparation.status
        case "list_activity_history": return try activityHistory(p, thread: thread)
        case "start_test_catalogue":
            guard p["enqueue"] == nil || p["enqueue"] == .bool(true) || p["enqueue"] == .bool(false) else { throw WorkflowFieldError("invalidBoolean", field: "enqueue") }
            let project = try expected(p["context"] ?? .null, threadID: thread)
            guard let id = p["requestID"]?.string.flatMap(UUID.init(uuidString:)) else { throw BuildError.arguments }
            let parameters = try BuildBridge.parameters(p["parameters"] ?? .null, operation: .build, intent: .catalogue)
            guard parameters.backend == .cli else { throw BuildError.unsupported }
            let workflow = try workflowID(p["workflowID"])
            let authorize = buildAdmissionAuthorization(p["context"] ?? .null, project: project, thread: thread, workflow: workflow, mappedBuild: parameters)
            try authorize()
            if let existing = model.builds.activity(id) {
                guard canAccess(existing.project, threadID: thread), existing.project == project, existing.parameters == parameters, existing.owner == owner, (existing.enqueue ?? false) == (p["enqueue"] == .bool(true)), existing.workflowID == workflow else { throw BuildError.duplicate }
                return BuildBridge.summary(model.builds.presentation(existing))
            }
            let record = try await model.builds.submit(id: id, project: project, parameters: parameters, source: request.clientName ?? "Codex", workflowID: workflow, sourceRequirement: .required, owner: owner, enqueue: p["enqueue"] == .bool(true), authorize: authorize)
            return BuildBridge.summary(model.builds.presentation(record))
        case "get_test_catalogue":
            let record = try accessibleBuild(p["catalogueID"], thread: thread)
            guard record.parameters.intent == .catalogue else { throw BuildError.arguments }
            var result: [String: BridgeValue] = ["catalogueID": .string(record.id.uuidString), "activity": BuildBridge.summary(model.builds.presentation(record)), "complete": .bool(false)]
            guard let catalogue = record.testCatalogue else { return .object(result) }
            let exclusions = model.activeProfile?.profile.sourceExclusions ?? []
            async let page = TestCataloguePage.payload(catalogue.tests, filter: p["filter"]?.string ?? "", cursor: p["cursor"], limit: p["limit"])
            let revision = try await sourceObservations.observe(path: record.project.path, exclusions: exclusions)
            let payload: Result<[String: BridgeValue], Error>
            do { payload = .success(try await page) } catch { payload = .failure(error) }
            // Both workers use value snapshots. Check the live binding after their final suspension.
            guard canAccess(record.project, threadID: thread) else { throw BuildError.notFound }
            guard (model.activeProfile?.profile.sourceExclusions ?? []) == exclusions else { throw BuildError.context }
            let fresh = revision == record.sourceProvenance?.finished && record.sourceProvenance?.stability == "unchangedObserved"
            result.merge(try payload.get()) { _, pageValue in pageValue }
            result["sourceRevision"] = try .encode(revision)
            result["complete"] = .bool(record.status == .succeeded && fresh); result["stale"] = .bool(!fresh)
            return .object(result)
        case "validate_selected_tests":
            let project = try expected(p["context"] ?? .null, threadID: thread)
            let record = try accessibleBuild(p["catalogueID"], thread: thread)
            guard record.project == project, record.profileRevision == model.activeProfile?.revision, record.status == .succeeded, let catalogue = record.testCatalogue,
                  let ids = p["testIdentifiers"]?.array, ids.allSatisfy({ $0.string != nil }), let scope = p["scope"]?.string else { throw BuildError.arguments }
            let revision = try await sourceRevision(project)
            guard revision == record.sourceProvenance?.finished, record.sourceProvenance?.stability == "unchangedObserved" else { throw BuildError.sourceChanged }
            let pinned = try await BuildDiscovery.pinned(project)
            guard pinned.developerDirectory == catalogue.developerDirectory, project == self.project(thread), model.activeProfile?.revision == record.profileRevision else { throw BuildError.context }
            let expanded = try VerifiedTestSelection.expand(ids.compactMap(\.string), scope: scope, catalogue: catalogue)
            if !expanded.unknown.isEmpty { return .object(["valid": .bool(false), "code": .string("unknownIdentifier"), "unknown": try .encode(expanded.unknown), "suggestions": try .encode(expanded.suggestions)]) }
            guard agentSelections.count < 1024 else { throw BuildError.capacity }
            var parameters = record.parameters; parameters.intent = nil; parameters.operation = .test; parameters.testIdentifiers = expanded.selected
            let expectedCases = catalogue.expectedCases(for: Set(expanded.selected))
            let selection = VerifiedTestSelection(catalogueID: record.id, project: project, parameters: parameters, developer: catalogue.developerDirectory, profileRevision: record.profileRevision, revision: revision, owner: owner, expectedCases: expectedCases)
            try selectionStore.save(selection)
            agentSelections[selection.id] = selection
            return .object(["valid": .bool(true), "selectionID": .string(selection.id.uuidString), "testIdentifiers": try .encode(Array(expanded.selected.prefix(100))), "count": .number(Double(expanded.selected.count)), "responseTruncated": .bool(expanded.selected.count > 100), "sourceRevision": try .encode(revision)])
        case "run_verified_tests":
            guard p["enqueue"] == nil || p["enqueue"] == .bool(true) || p["enqueue"] == .bool(false) else { throw WorkflowFieldError("invalidBoolean", field: "enqueue") }
            let project = try expected(p["context"] ?? .null, threadID: thread)
            guard let id = p["requestID"]?.string.flatMap(UUID.init(uuidString:)), let selectionID = p["selectionID"]?.string.flatMap(UUID.init(uuidString:)) else { throw BuildError.arguments }
            let workflow = try workflowID(p["workflowID"])
            let authorize = buildAdmissionAuthorization(p["context"] ?? .null, project: project, thread: thread, workflow: workflow)
            try authorize()
            if let existing = model.builds.activity(id) {
                guard canAccess(existing.project, threadID: thread), existing.project == project, existing.selectionID == selectionID, existing.workflowID == workflow, existing.owner == owner, (existing.enqueue ?? false) == (p["enqueue"] == .bool(true)) else { throw BuildError.duplicate }
                return BuildBridge.summary(model.builds.presentation(existing))
            }
            guard let selection = try selectionStore.load(selectionID) ?? agentSelections[selectionID], !selection.expired, selection.state == "finalized", selection.owner == owner, selection.project == project, selection.profileRevision == model.activeProfile?.revision else { throw BuildError.selectionExpired }
            let authorizeSelection = buildAdmissionAuthorization(p["context"] ?? .null, project: project, thread: thread, workflow: workflow, mappedBuild: selection.parameters)
            try authorizeSelection()
            guard try await BuildDiscovery.pinned(project).developerDirectory == selection.developer else { throw BuildError.context }
            let record = try await model.builds.submit(id: id, project: project, parameters: selection.parameters, source: request.clientName ?? "Codex", workflowID: workflow, sourceRequirement: .matching(selection.revision), selectionID: selectionID, expectedCases: selection.expectedCases, owner: owner, enqueue: p["enqueue"] == .bool(true), authorize: authorizeSelection)
            return BuildBridge.summary(model.builds.presentation(record))
        case "get_activity_changes":
            let kind = p["kind"]?.string
            let changes: ActivityChanges?
            if kind == "build" { changes = try accessibleBuild(p["activityID"], thread: thread).changes }
            else if kind == "task", let id = p["activityID"]?.string.flatMap(UUID.init(uuidString:)), let record = model.records.first(where: { $0.id == id }), canAccess(record.project, threadID: thread) { changes = record.changes }
            else { throw BuildError.notFound }
            return .object(["changes": try .encode(changes), "attribution": .string("observationsOnly")])
        case "preview_artifact_cleanup":
            let record = try accessibleBuild(p["activityID"], thread: thread)
            let paths = try model.builds.artifacts(record.id), root = model.builds.artifactRoot
            let artifacts = try await cleanupPreviewScans.inspect(record.id, paths: paths, root: root)
            guard canAccess(record.project, threadID: thread), try model.builds.artifacts(record.id) == paths else { throw BuildError.context }
            let id = UUID()
            cleanupPreviews.insert(.init(activityID: record.id, project: record.project, owner: thread, artifacts: artifacts), id: id)
            return .object(["previewID": .string(id.uuidString), "artifacts": try .encode(artifacts), "origin": .string("managedOutput")])
        case "cleanup_activity_artifacts": return try await cleanupArtifacts(p, thread: thread)
        default: return try await simulatorAgentRequest(request)
        }
    }

    // MARK: - Bounded state and stable history cursors

    /// Check the caller and saved CI Repair state on both sides of the admission write.
    func buildAdmissionAuthorization(_ context: BridgeValue, project: ProjectContext, thread: String?, workflow: String?, mappedBuild: BuildParameters? = nil) -> () throws -> Void {
        let repairID = workflow.flatMap(UUID.init(uuidString:)).flatMap { ciRepairBuildSession($0)?.id }
        let interruption = repairID.flatMap { model.ciRepair.interruptionRevision(for: $0) }
        return { [weak self] in
            guard let self, try self.expected(context, threadID: thread) == project else { throw BuildError.context }
            guard let repairID else { return }
            guard self.model.ciRepair.interruptionRevision(for: repairID) == interruption,
                  let session = self.ciRepairBuildSession(repairID), !session.finished,
                  session.stage != "interrupted", session.stage != "blocked" else { throw BuildError.context }
            if mappedBuild != nil || session.mode == .repairAndPush {
                guard session.owner == thread, session.worktree == project.path else { throw BuildError.context }
            }
            if let mappedBuild {
                guard session.mode == .repairAndPush || mappedBuild.platform != .tvos,
                      session.selectedJobs.contains(where: { job in
                          !session.skippedJobs.contains(job.id) && session.mappings.contains {
                              $0.name == job.name && $0.matches(mappedBuild, workspace: project.appleTarget?.path)
                          }
                      }) else { throw BuildError.context }
            }
        }
    }

    private func ciRepairBuildSession(_ id: UUID) -> CIRepairSession? {
        model.ciRepair.sessions.first { $0.id == id } ?? (try? model.ciRepair.store.load(id))
    }

    func sourceRevision(_ project: ProjectContext) async throws -> SourceRevision {
        let exclusions = model.activeProfile?.profile.sourceExclusions ?? []
        return try await Task.detached { try SourceRevisionReader.capture(path: project.path, exclusions: exclusions) }.value
    }
    func accessibleBuild(_ value: BridgeValue?, thread: String?) throws -> BuildActivity {
        guard let id = value?.string.flatMap(UUID.init(uuidString:)), let record = model.builds.activity(id), canAccess(record.project, threadID: thread) else { throw BuildError.notFound }; return record
    }
    func paginate<T>(_ values: [T], cursor: BridgeValue?, limit: BridgeValue?, id: (T) -> String) throws -> (items: [T], next: String?) {
        guard cursor == nil || cursor?.string != nil, limit == nil || limit?.integer != nil else { throw BuildError.arguments }
        let limit = limit?.integer ?? 20; guard (1...100).contains(limit) else { throw BuildError.arguments }
        let start: Int
        if let cursor = cursor?.string { guard let index = values.firstIndex(where: { id($0) == cursor }) else { throw BuildError.context }; start = index + 1 }
        else { start = 0 }
        let items = Array(values.dropFirst(start).prefix(limit)); return (items, start + items.count < values.count ? items.last.map(id) : nil)
    }
    func agentState(thread: String?, includeActions: Bool, includeWorkflows: Bool = false, helper: AgentHelperIdentity?) async throws -> BridgeValue {
        let preparation = try await preparationForCurrentBinding(thread: thread, platform: .ios)
        return agentStateSnapshot(project: preparation.project, preparation: preparation.status, thread: thread, includeActions: includeActions, includeWorkflows: includeWorkflows, helper: helper)
    }

    private func preparationForCurrentBinding(thread: String?, platform: BootstrapPlatform) async throws -> (project: ProjectContext?, status: BridgeValue) {
        // Retry once if preparation was collected for a binding that changed while awaiting it.
        for _ in 0..<2 {
            let current = project(thread)
            let profileID = model.activeProfile?.id
            let profileRevision = model.activeProfile?.revision
            let preparation: BridgeValue
            if let current {
                preparation = await model.preparationState(project: current, platform: platform)
            } else {
                preparation = .null
            }
            try Task.checkCancellation()
            guard project(thread) == current, model.activeProfile?.id == profileID,
                  model.activeProfile?.revision == profileRevision else { continue }
            return (current, preparation)
        }
        throw failure("context")
    }

    private func agentStateSnapshot(project current: ProjectContext?, preparation: BridgeValue, thread: String?, includeActions: Bool, includeWorkflows: Bool, helper: AgentHelperIdentity?) -> BridgeValue {
        let builds = model.builds.records.filter { $0.project.path == current?.path && ($0.status.isPending || $0.status == .unknown && $0.queueReleased != true) }.map { BuildBridge.summary(model.builds.presentation($0)) }
        let tasks = model.records.filter {
            $0.project.path == current?.path && ([.queued, .running].contains($0.status)
                || $0.resourceRecovery?.owner == thread && $0.resourceRecovery?.verified == false && model.agentMetadataPending.contains($0.id))
        }.map(task)
        let simulators = model.simulatorScreen.records.filter { $0.project.path == current?.path && ($0.status.isPending || $0.holdsQueue) }.map(\.metadata)
        var blockers: [BridgeValue] = []
        if current == nil { blockers.append(.object(["code": .string("needsBinding")])) }
        if model.admissionsClosed { blockers.append(.object(["code": .string("admissionsClosed")])) }
        if model.builds.records.contains(where: { $0.status == .unknown && $0.queueReleased != true }) || model.simulatorScreen.records.contains(where: { $0.status == .unknown && $0.holdsQueue }) { blockers.append(.object(["code": .string("unknownOperation")])) }
        if model.switchingBranch { blockers.append(.object(["code": .string("branchSwitch")])) }
        if let helper, helper.toolSchemaRevision != AgentWorkflow.schemaRevision { blockers.append(.object(["code": .string("reconnectPlugin")])) }
        if preparation["blocking"] == .bool(true) { blockers.append(.object(["code": .string("preparationRequired")])) }
        let all = builds + tasks + simulators
        var fields: [String: BridgeValue] = ["version": .number(2), "context": current.map { Self.context($0, profile: model.activeProfile) } ?? .null,
            "needsBinding": .bool(current == nil), "capabilities": AgentWorkflow.capabilities, "delivery": AgentWorkflow.delivery(helper), "blockers": .array(blockers),
            "active": .array(all), "queue": .object(["tasks": .number(Double(model.records.filter { [.running, .queued].contains($0.status) }.count)), "builds": .number(Double(model.builds.records.filter { $0.status.isPending || $0.status == .unknown && $0.queueReleased != true }.count)), "simulator": .number(Double(model.simulatorScreen.records.filter { $0.status.isPending || $0.holdsQueue }.count))]), "preparation": preparation,
            "simulator": .object(["activeOperations": .number(Double(simulators.count)),
                                  "sessions": (try? .encode(simulatorBindings.values.filter { $0.project.path == current?.path })) ?? .array([]),
                                  "viewerSessions": .array(model.simulatorScreen.agentViewerSessions(thread: thread, project: current))])]
        model.work.bind(owner: thread ?? "desktop", project: current, profile: model.activeProfile)
        let work = model.work.contexts.snapshot(thread ?? "desktop")
        fields["work"] = .object(["phase": .string(work.phase), "issueKey": work.issue.map { .string($0.key) } ?? .null, "stale": .bool(work.stale)])
        fields["serviceToolCatalog"] = .array((model.activeProfile?.profile.serviceTools ?? []).filter { tool in tool.mcpAllowed && (current.map { tool.matches($0.path) } ?? false) }.map { .object(["id": .string($0.id), "title": .string($0.title)]) })
        fields["lifecycle"] = model.lifecycleMetadata
        if includeActions { fields["actions"] = .array((model.activeProfile?.profile.actions.filter(\.allowsMCP) ?? []).map { .object(["id": .string($0.id), "title": .string($0.title), "parameters": (try? .encode($0.parameters)) ?? .null]) }) }
        if includeWorkflows { fields["workflows"] = AgentWorkflow.workflows }
        return .object(fields)
    }
    func activityHistory(_ p: [String: BridgeValue], thread: String?) throws -> BridgeValue {
        guard let current = project(thread), let kind = p["kind"]?.string, ["build", "task", "simulator", "remote"].contains(kind), p["status"] == nil || p["status"]?.string != nil else { throw BuildError.arguments }
        var values: [BridgeValue]
        switch kind {
        case "build": values = model.builds.records.filter { $0.project.path == current.path }.reversed().map { BuildBridge.summary(model.builds.presentation($0)) }
        case "task": values = model.records.filter { $0.project.path == current.path }.reversed().map(task)
        case "simulator": values = model.simulatorScreen.records.filter { $0.project.path == current.path }.reversed().map(\.metadata)
        default: values = model.profileRemote.runs.filter { $0.checkout.path == current.path }.map(profileRemoteSummary)
        }
        if let status = p["status"]?.string { values = values.filter { $0["status"].string == status } }
        if let workflow = p["workflowID"] { guard workflow.string.flatMap(UUID.init(uuidString:)) != nil else { throw BuildError.arguments }; values = values.filter { $0["workflowID"] == workflow } }
        let page = try paginate(values, cursor: p["cursor"], limit: p["limit"], id: { $0["id"].string! })
        return .object(["items": .array(page.items), "nextCursor": page.next.map(BridgeValue.string) ?? .null])
    }

    // MARK: - Explicit managed artifact cleanup

    func cleanupArtifacts(_ p: [String: BridgeValue], thread: String?) async throws -> BridgeValue {
        guard let id = p["requestID"]?.string.flatMap(UUID.init(uuidString:)), let previewID = p["previewID"]?.string.flatMap(UUID.init(uuidString:)) else { throw BuildError.arguments }
        let key = id.uuidString
        if let entry = cleanupLedger[key] {
            guard entry["previewID"] == .string(previewID.uuidString), entry["owner"] == thread.map(BridgeValue.string) ?? .null else { throw BuildError.duplicate }
            if let activity = entry["activityID"].string.flatMap(UUID.init(uuidString:)).flatMap(model.builds.activity) {
                guard canAccess(activity.project, threadID: thread) else { throw BuildError.context }
                var fields = entry.object ?? [:]; fields["status"] = .string(activity.status.rawValue); fields["removed"] = try .encode(activity.cleanupRemoved ?? []); return .object(fields)
            }
            return entry
        }
        if let existing = model.builds.activity(id) {
            if let confirmed = existing.cleanupPreviewID {
                guard confirmed == previewID, existing.owner == thread else { throw BuildError.duplicate }
                guard canAccess(existing.project, threadID: thread) else { throw BuildError.context }
                return try cleanupReceipt(existing, previewID: previewID, owner: thread, includesRemoved: true)
            }
            guard canAccess(existing.project, threadID: thread), let preview = cleanupPreviews.preview(previewID, owner: thread),
                  preview.activityID == existing.cleanupActivityID, preview.artifacts == existing.cleanupArtifacts else { throw BuildError.duplicate }
            return BuildBridge.summary(model.builds.presentation(existing))
        }
        if let pending = cleanupAdmissions[id] {
            guard pending.previewID == previewID, pending.owner == thread else { throw BuildError.duplicate }
            guard project(thread) == pending.project else { throw BuildError.context }
            return try await pending.reply.value
        }
        guard let preview = cleanupPreviews.preview(previewID, owner: thread),
              let project = project(thread), project.path == preview.project.path else { throw BuildError.context }
        let context = Self.context(project, profile: model.activeProfile)
        let authorize = buildAdmissionAuthorization(context, project: project, thread: thread, workflow: nil)
        let reply = Task {
            var parameters = try accessibleBuild(.string(preview.activityID.uuidString), thread: thread).parameters
            guard parameters.backend == .cli else { throw BuildError.unsupported }
            parameters.intent = .cleanup; parameters.operation = .build; parameters.testIdentifiers = []; parameters.testPlan = ""
            let record = try await model.builds.submit(id: id, project: project, parameters: parameters, source: "Codex", cleanupArtifacts: preview.artifacts, cleanupActivityID: preview.activityID, cleanupPreviewID: previewID, owner: thread, authorize: authorize)
            return try cleanupReceipt(record, previewID: previewID, owner: thread, includesRemoved: false)
        }
        cleanupAdmissions[id] = AgentCleanupAdmission(previewID: previewID, owner: thread, project: project, reply: reply)
        defer { cleanupAdmissions[id] = nil }
        return try await reply.value
    }

    private func cleanupReceipt(_ record: BuildActivity, previewID: UUID, owner: String?, includesRemoved: Bool) throws -> BridgeValue {
        var fields: [String: BridgeValue] = ["previewID": .string(previewID.uuidString), "owner": owner.map(BridgeValue.string) ?? .null,
                                             "activityID": .string(record.id.uuidString), "status": .string(record.status.rawValue)]
        if includesRemoved { fields["removed"] = try .encode(record.cleanupRemoved ?? []) }
        return .object(fields)
    }
}
