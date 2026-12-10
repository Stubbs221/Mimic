//
//  CIRepairIntegration.swift
//  Mimic
//
//  Created by Василий Маслов on 29.10.2026.
import Foundation
import MimicCore

extension MimicIntegration {
    /// Scope and evidence for the panel. The prompt and worktree stay in their dedicated tools.
    func ciRepairPresentation(_ session: CIRepairSession) -> BridgeValue {
        let jobs = session.selectedJobs.map { job in
            BridgeValue.object(["id": .number(Double(job.id)), "name": .string(job.name),
                                "retried": .bool(session.skippedJobs.contains(job.id)),
                                "passed": session.verifications.first { $0.jobID == job.id }.map { .number(Double($0.passed)) } ?? .null])
        }
        return .object(["id": .string(session.id.uuidString), "mode": .string(session.mode.rawValue),
                        "stage": .string(session.stage), "summary": Self.compactCI(session.snapshot.summary),
                        "branch": .string(session.source?.branch ?? session.snapshot.summary.branch),
                        "sha": (session.source?.headSHA ?? session.snapshot.summary.sha).map(BridgeValue.string) ?? .null,
                        "error": session.error.map(BridgeValue.string) ?? .null, "commit": session.commitSHA.map(BridgeValue.string) ?? .null,
                        "sending": .bool(session.sending), "deliveryFailed": .bool(!session.sending && session.blockerCode == "delivery"),
                        "canResume": .bool(session.canResume), "canStop": .bool(session.canStop && !session.sending),
                        "jobs": .array(jobs)])
    }

    // MARK: - Explicit intent and one-chat delivery

    /// A nil thread creates a private draft; it cannot be delivered by a panel heartbeat.
    func prepareCIRequest(_ summary: CICompactSummary, mode: CIRequestMode, thread: String?, requestID: UUID = UUID(), selectedIDs: [Int]? = nil) throws -> CIRepairSession {
        let coordinator = model.ciRepair
        if let old = try? coordinator.store.load(requestID) {
            guard old.owner == thread, thread != nil || old.awaitingDraft,
                  old.mode == mode, old.snapshot.summary.identity == summary.identity, old.snapshot.project.path == summary.checkout,
                  selectedIDs == nil || Set(old.selectedJobs.map(\.id)) == Set(selectedIDs!) else { throw BuildError.duplicate }
            return old
        }
        if var previous = coordinator.latest(for: summary), !previous.finished {
            guard previous.mode == mode, previous.profileRevision == model.activeProfile?.revision,
                  selectedIDs == nil || Set(previous.selectedJobs.map(\.id)) == Set(selectedIDs!),
                  !coordinator.busy.contains(previous.id),
                  thread != nil && previous.owner == thread || previous.canResume else { throw CIRepairError.busy }
            if previous.canResume {
                previous.owner = thread
                previous.delivery = thread == nil ? "draft" : "pending"
                previous.draftToken = thread == nil ? previous.draftToken ?? UUID() : nil
                try coordinator.save(previous)
            }
            return previous
        }
        let snapshot = try model.ciAnalysisSnapshot(summary, mode: mode, selectedIDs: selectedIDs, id: requestID)
        let jobs = (snapshot.summary.failedChecks ?? []).filter { selectedIDs == nil || selectedIDs!.contains($0.id) }
        guard !jobs.isEmpty, selectedIDs == nil || Set(jobs.map(\.id)) == Set(selectedIDs!) else { throw CIRepairError.context }
        var session = CIRepairSession(snapshot: snapshot, mode: mode, jobs: jobs, profileRevision: model.activeProfile?.revision, owner: thread)
        if thread == nil {
            session.delivery = "draft"
            session.draftToken = UUID()
        }
        try coordinator.save(session); return session
    }

    func panelCIRequest(_ request: MimicBridgeRequest) async throws -> BridgeValue {
        guard let thread = request.threadID, let current = project(thread) else { throw BuildError.context }
        let p = request.parameters, coordinator = model.ciRepair
        if request.method == "panel_ci_delivery" {
            guard Set(p.keys) == ["canSend"], case let .bool(canSend)? = p["canSend"] else { throw BuildError.arguments }
            coordinator.heartbeat(thread: thread, checkout: current.path, canSend: canSend)
            if canSend, let session = try coordinator.reserveDelivery(thread: thread, checkout: current.path) {
                return .object(["sessionID": .string(session.id.uuidString), "prompt": .string(session.prompt)])
            }
            return .null
        }
        if request.method == "panel_ci_control" {
            guard Set(p.keys) == ["sessionID", "operation"], let id = p["sessionID"]?.string.flatMap(UUID.init(uuidString:)), let operation = p["operation"]?.string, ["resume", "stop"].contains(operation) else { throw BuildError.arguments }
            let session = try coordinator.store.load(id)
            guard session.owner == thread, session.snapshot.project.path == current.path || session.worktree == current.path,
                  !coordinator.busy.contains(id) else { throw CIRepairError.context }
            if operation == "stop" {
                try model.stopCIRepair(session)
            } else {
                guard session.canResume, session.profileRevision == model.activeProfile?.revision else { throw CIRepairError.context }
                var resumed = session
                resumed.delivery = "pending"
                try coordinator.save(resumed)
            }
            return .object(["done": .bool(true)])
        }
        if request.method == "panel_ci_delivery_result" {
            guard Set(p.keys) == ["sessionID", "sent"], let id = p["sessionID"]?.string.flatMap(UUID.init(uuidString:)), case let .bool(sent)? = p["sent"] else { throw BuildError.arguments }
            try coordinator.deliveryResult(id: id, thread: thread, sent: sent); return .object(["done": .bool(true)])
        }
        guard request.method == "panel_prepare_ci_request", Set(p.keys).isSubset(of: ["identity", "checkout", "mode", "requestID", "selectedJobIDs"]),
              p["checkout"] == nil || p["checkout"]?.string == current.path,
              let identity = p["identity"]?.string, let mode = p["mode"]?.string.flatMap(CIRequestMode.init(rawValue:)),
              let id = p["requestID"]?.string.flatMap(UUID.init(uuidString:)),
              let connection = model.ciSettings.connection(forCheckout: current.path, services: model.activeProfile?.profile.services),
              let anchor = model.ciMonitor.heartbeat(threadID: thread, context: CIContext(project: current, connection: connection)),
              let state = model.ciMonitor.state(for: anchor), identity.hasPrefix(anchor.scopeID + ":"),
              let entry = state.inspectPersonalEntry(String(identity.dropFirst(anchor.scopeID.count + 1)), viewer: thread),
              var summary = state.compactSummary(for: entry), summary.identity == identity else { throw BuildError.context }
        summary.checkout = current.path
        let ids: [Int]?
        if let selected = p["selectedJobIDs"] { guard let array = selected.array, !array.isEmpty, array.count <= 100, array.allSatisfy({ ($0.integer ?? 0) > 0 }) else { throw BuildError.arguments }; ids = array.compactMap(\.integer) } else { ids = nil }
        let session = try prepareCIRequest(summary, mode: mode, thread: thread, requestID: id, selectedIDs: ids)
        return .object(["sessionID": .string(session.id.uuidString), "prompt": .string(session.prompt)])
    }

    // MARK: - Durable agent workflow

    func ciRepairRequest(_ request: MimicBridgeRequest) async throws -> BridgeValue {
        try CIRepairContract.validate(request.parameters, method: request.method)
        guard let thread = request.threadID, let id = request.parameters["sessionID"]?.string.flatMap(UUID.init(uuidString:)) else { throw BuildError.arguments }
        let coordinator = model.ciRepair, p = request.parameters
        var session = try coordinator.store.load(id)
        if let token = p["draftToken"]?.string.flatMap(UUID.init(uuidString:)) {
            session = try coordinator.redeemDraft(session, token: token, thread: thread, checkout: project(thread)?.path,
                                                  profileRevision: model.activeProfile?.revision)
        }
        guard session.owner == thread else { throw BuildError.notFound }
        if request.method == "get_ci_repair" { return try repairMetadata(session) }
        guard !coordinator.busy.contains(id), !["cancelled", "analyzed"].contains(session.stage) else { throw CIRepairError.busy }
        coordinator.busy.insert(id); defer { coordinator.busy.remove(id) }
        do {
            if request.method == "claim_ci_repair" {
                if session.stage == "interrupted", session.delivery != "sent" { throw CIRepairError.context }
                guard project(thread)?.path == session.snapshot.project.path || project(thread)?.path == session.worktree,
                      session.profileRevision == model.activeProfile?.revision else { throw BuildError.context }
                if session.stage == "pushed" || session.stage == "noChanges" { return try repairMetadata(session) }
                guard let state = model.ciMonitor.state(for: session.snapshot.summary) else { throw BuildError.context }
                let evidence = try await state.collectEvidence(session.snapshot)
                session.skippedJobs = session.selectedJobs.filter { selected in evidence.items.contains { $0.kind == "job" && $0.facts["jobID"].integer == selected.id && $0.facts["confirmedSuccessfulRetryID"].integer != nil } }.map(\.id)
                if session.mode == .repairAndPush, session.skippedJobs.count < session.selectedJobs.count {
                    if session.source == nil { session.source = try await state.repairSource(session.snapshot); session.currentRemoteHead = session.source?.headSHA }
                    if session.worktree == nil { session.worktree = FileManager.default.temporaryDirectory.appendingPathComponent("MimicCIRepair-" + id.uuidString).path }
                    session.stage = "preparingWorktree"; try coordinator.save(session)
                    try await coordinator.git.prepare(session)
                    let profile = model.activeProfile, path = session.worktree!, sha = session.source!.headSHA, names = session.selectedJobs.map(\.name)
                    let mappings = try await Task.detached { try CIJobMappingResolver.resolve(profile: profile, checkout: path, sha: sha, jobs: names) }.value
                    session.replaceMappings(mappings)
                }
                if session.mode == .analyze, session.skippedJobs.count < session.selectedJobs.count {
                    if session.worktree == nil { session.worktree = FileManager.default.temporaryDirectory.appendingPathComponent("MimicCIAnalysis-" + id.uuidString).path }
                    try coordinator.save(session); try await coordinator.git.prepareAnalysis(session)
                    let profile = model.activeProfile, path = session.worktree!, sha = session.snapshot.summary.sha ?? "", names = session.selectedJobs.map(\.name)
                    session.mappings = try await Task.detached { try CIJobMappingResolver.resolve(profile: profile, checkout: path, sha: sha, jobs: names) }.value
                }
                session.stage = "reproduction"; session.error = nil; session.blockerCode = nil
            } else if request.method == "record_ci_repair" {
                guard session.stage != "interrupted" else { throw CIRepairError.context }
                guard !["pushed", "noChanges"].contains(session.stage) else { return try repairMetadata(session) }
                if let mapping = p["mapping"] {
                    guard let jobID = p["jobID"]?.integer, let selected = session.selectedJobs.first(where: { $0.id == jobID }), let path = session.worktree else { throw BuildError.arguments }
                    var value = try JSONDecoder().decode(CILocalJob.self, from: JSONEncoder().encode(mapping)); try value.validate()
                    guard value.name == selected.name, value.workspace == model.activeProfile?.profile.appleTarget?.path,
                          session.mappings.first(where: { $0.name == selected.name }).map({ $0.platform == value.platform }) != false else { throw BuildError.configuration }
                    value.inputPaths = nil; value.excludedInputPaths = nil // Only the trusted profile can attest dependency boundaries.
                    value.sourceRevision = session.source?.headSHA
                    let researched = value
                    value.configurationDigest = try await Task.detached { try researched.fingerprint(path: path) }.value
                    session.replaceMappings(session.mappings.filter { $0.name != value.name } + [value])
                }
                let ids = p["activityIDs"]?.array?.compactMap { $0.string.flatMap(UUID.init(uuidString:)) } ?? []
                for activity in ids {
                    let record = try accessibleBuild(.string(activity.uuidString), thread: thread)
                    guard record.project.path == session.worktree, record.owner == thread, record.workflowID == session.id.uuidString else { throw BuildError.context }
                    if !session.activities.contains(activity) { session.activities.append(activity) }
                    session.localActions[activity.uuidString] = BuildBridge.metadata(record)
                }
                for task in p["taskIDs"]?.array?.compactMap({ $0.string.flatMap(UUID.init(uuidString:)) }) ?? [] {
                    guard let record = model.records.first(where: { $0.id == task }), record.project.path == session.worktree else { throw BuildError.context }
                    if !session.preparationTaskIDs.contains(task) { session.preparationTaskIDs.append(task) }
                    session.localActions["task:" + task.uuidString] = self.task(record)
                }
                if let job = p["jobID"]?.integer, p["mapping"] == nil { try await verifyCIJob(job, activities: ids, session: &session, thread: thread) }
                if let stage = p["stage"]?.string { guard stage != "analyzed" || session.mode == .analyze else { throw BuildError.arguments }; session.stage = stage }
                if session.stage == "analyzed", session.worktree != nil { try await coordinator.git.cleanupAnalysis(session); try await restoreCIRepairBinding(session, thread: thread) }
                session.error = p["reason"]?.string.map { DiagnosticText.bounded(DiagnosticText.clean($0), limit: 2048).text }
            } else if request.method == "publish_ci_repair" {
                guard session.mode == .repairAndPush else { throw CIRepairError.context }
                if session.stage == "pushed" || session.stage == "noChanges" { return try repairMetadata(session) }
                if session.skippedJobs.count == session.selectedJobs.count { session.stage = "noChanges"; try coordinator.save(session); return try repairMetadata(session) }
                guard let path = session.worktree, session.profileRevision == model.activeProfile?.revision else { throw BuildError.context }
                let tree = try await coordinator.git.verifiedPublicationTree(session)
                guard session.commitSHA == nil || tree == session.verifiedTree else { throw CIRepairError.inputsChanged }
                if session.commitSHA == nil, let source = session.source {
                    session.currentRemoteHead = try await coordinator.git.remoteHead(source, checkout: path)
                    guard session.currentRemoteHead == source.headSHA else { throw CIRepairError.remoteChanged }
                }
                guard session.profileRevision == model.activeProfile?.revision else { throw BuildError.context }
                session.verifiedTree = tree
                session.stage = "committing"
                try coordinator.save(session)
                if session.commitSHA == nil { session.commitSHA = try await coordinator.git.commit(session); try coordinator.save(session) }
                guard session.commitSHA != nil else { session.stage = "noChanges"; try coordinator.save(session); try await coordinator.git.cleanup(session); try await restoreCIRepairBinding(session, thread: thread); return try repairMetadata(session) }
                session.stage = "pushing"; try coordinator.save(session)
                try await coordinator.git.push(session); session.currentRemoteHead = session.commitSHA; session.stage = "pushed"; session.error = nil; session.blockerCode = nil; try coordinator.save(session)
                do { try await coordinator.git.cleanup(session); try await restoreCIRepairBinding(session, thread: thread) } catch { session.error = "Push выполнен; рабочая копия сохранена: " + path }
            } else if request.method == "cancel_ci_repair" {
                guard !model.builds.records.contains(where: { $0.workflowID == id.uuidString && $0.status.isPending }) else { throw CIRepairError.busy }
                session.stage = "cancelled"
            }
            try coordinator.save(session); return try repairMetadata(session)
        } catch {
            session.stage = "blocked"; session.blockerCode = (error as? CIRepairError)?.code ?? (error as? BuildError)?.rawValue ?? "ciRepairFailed"
            session.error = DiagnosticText.bounded(DiagnosticText.clean((error as? CIRepairError)?.errorDescription ?? String(describing: error)), limit: 2048).text
            try coordinator.save(session); return try repairMetadata(session)
        }
    }

    private func verifyCIJob(_ jobID: Int, activities: [UUID], session: inout CIRepairSession, thread: String) async throws {
        guard session.mode == .repairAndPush, let job = session.selectedJobs.first(where: { $0.id == jobID }),
              let mapping = session.mappings.first(where: { $0.name == job.name }),
              let path = session.worktree, !activities.isEmpty else { throw CIRepairError.verificationRequired }
        var seen = Set<UUID>()
        let activities = activities.filter { seen.insert($0).inserted }
        let profile = model.activeProfile, exclusions = profile?.profile.sourceExclusions ?? []
        let fingerprint = try await Task.detached { try mapping.fingerprint(path: path) }.value
        let revision = try await SourceRevisionReader.observe(path: path, exclusions: exclusions)
        var covered = Set<String>(), passed = 0, developer: String?, destination: String?
        var projects: [ProjectContext] = []
        for id in activities {
            let record = try accessibleBuild(.string(id.uuidString), thread: thread)
            guard record.status == .succeeded, record.parameters.operation == .test, record.project.path == path,
                  record.owner == thread, record.workflowID == session.id.uuidString, record.profileRevision == session.profileRevision,
                  mapping.matches(record.parameters, workspace: record.project.appleTarget?.path),
                  record.sourceProvenance?.stability == "unchangedObserved" else { throw CIRepairError.verificationRequired }
            guard revision == record.sourceProvenance?.finished else { throw BuildError.sourceChanged }
            let result = try await model.builds.result(id)
            guard result.verification?.verdict == "passed", let summary = result.testSummary, summary.failed == 0, summary.passed > 0 else { throw CIRepairError.verificationRequired }
            if let developer { guard developer == record.selectedDeveloperDirectory else { throw BuildError.context } }
            if let destination { guard destination == record.parameters.destinationID else { throw BuildError.context } }
            developer = record.selectedDeveloperDirectory; destination = record.parameters.destinationID
            covered.formUnion(record.parameters.testIdentifiers); passed += summary.passed
            if !projects.contains(record.project) { projects.append(record.project) }
        }
        var expected = Set<String>()
        for catalogue in model.builds.records {
            guard projects.contains(catalogue.project), catalogue.parameters.intent == .catalogue,
                  catalogue.status == .succeeded, catalogue.owner == thread, catalogue.workflowID == session.id.uuidString,
                  catalogue.profileRevision == session.profileRevision,
                  mapping.matches(catalogue.parameters, workspace: catalogue.project.appleTarget?.path),
                  catalogue.selectedDeveloperDirectory == developer, catalogue.parameters.destinationID == destination,
                  catalogue.sourceProvenance?.finished == revision,
                  catalogue.sourceProvenance?.stability == "unchangedObserved" else { continue }
            if let tests = catalogue.testCatalogue?.tests { expected.formUnion(tests.lazy.map(\.id)) }
        }
        guard !expected.isEmpty, covered == expected, let developer, let destination else { throw CIRepairError.verificationRequired }
        let publicationFingerprint = try await model.ciRepair.git.publicationFingerprint(session, mapping: mapping)
        guard try await Task.detached(operation: { try mapping.fingerprint(path: path) }).value == fingerprint else {
            throw CIRepairError.verificationRequired
        }
        // All shards must match one checkout observation, bracketed around gathering the proof.
        guard try await SourceRevisionReader.observe(path: path, exclusions: exclusions) == revision else { throw BuildError.sourceChanged }
        guard model.activeProfile == profile else { throw BuildError.context }
        session.verifications.removeAll { $0.jobID == jobID }
        session.verifications.append(.init(jobID: jobID, activityIDs: activities, fingerprint: fingerprint,
                                           publicationFingerprint: publicationFingerprint, developer: developer, destinationID: destination, passed: passed))
    }

    private func restoreCIRepairBinding(_ session: CIRepairSession, thread: String) async throws {
        guard project(thread)?.path == session.worktree else { return }
        let original = try await model.bindPanelCheckout(session.snapshot.project.path)
        if thread.hasPrefix("mcp-session:") { clientCheckouts[thread] = original.path }
        else { var workspace = workspaceStore.load(thread); workspace.checkout = original.path; try workspaceStore.save(workspace, for: thread) }
    }

    func canAccessCISnapshot(_ snapshot: CIAnalysisSnapshot, thread: String?) -> Bool {
        if canAccess(snapshot.project, threadID: thread) { return true }
        guard let thread else { return false }
        return model.ciRepair.sessions.contains { $0.id == snapshot.taskID && $0.owner == thread && $0.snapshot.connection == snapshot.connection && project(thread)?.path == $0.worktree }
    }

    private func repairMetadata(_ session: CIRepairSession) throws -> BridgeValue {
        var value = try BridgeValue.encode(session).object ?? [:]
        value["status"] = .string(session.stage == "blocked" ? "blocked" : session.stage)
        value["mappings"] = .array(try session.mappings.map { mapping in
            var fields = try BridgeValue.encode(mapping).object ?? [:]
            fields["localAction"] = .string(mapping.localAction)
            fields["profileRevision"] = session.profileRevision.map(BridgeValue.string) ?? .null
            return .object(fields)
        })
        value["pipelineSHA"] = session.snapshot.summary.sha.map(BridgeValue.string) ?? .null
        value["sourceBranch"] = session.source.map { .string($0.branch) } ?? .null
        value["sourceHEAD"] = session.source.map { .string($0.headSHA) } ?? .null
        value["code"] = session.blockerCode.map(BridgeValue.string) ?? .null
        value["instructions"] = .string(session.prompt)
        value["localPASSIsCIPASS"] = .bool(false)
        value["ciURL"] = session.source?.mergeRequestURL.map { .string($0 + "/pipelines") } ?? session.snapshot.summary.gitlabURL.map { .string($0.absoluteString) } ?? .null
        return .object(value)
    }
}

extension TaskCoordinator {
    /// Stop the saved workflow before cancelling its pending work so late acknowledgements cannot restart it.
    func stopCIRepair(_ session: CIRepairSession) throws {
        let stopped = try ciRepair.interrupt(session.id)
        builds.interruptWorkflow(stopped.id)
        for record in records where record.project.path == stopped.worktree && [.queued, .running].contains(record.status) {
            cancel(id: record.id, reschedule: false)
        }
        builds.schedule()
    }
}
