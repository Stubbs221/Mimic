//
//  MimicIntegration.swift
//  Mimic
//
//  Created by Василий Маслов on 04.10.2026.
import AppKit
import Combine
import Foundation
import MimicCore

/// Constrained MCP facade over the native queue. No shell, terminal input, credentials or CI logs cross it.
@MainActor final class MimicIntegration: ObservableObject {
    @Published private(set) var connectionMessage = ""
    @Published private(set) var connecting = false
    unowned let model: TaskCoordinator
    private let listener = MimicBridgeListener()
    private struct PanelPollSnapshot {
        let modelRevision: UInt64
        let epoch: UInt64
        let project: ProjectContext?
        let defaultViewerVersion: String
        let token: String
    }
    private var panelPollSnapshots: [String: PanelPollSnapshot] = [:]
    private var panelPollEpoch: UInt64 = 0
    private var profilePresentation: (id: String?, revision: String?, fields: [String: BridgeValue])?
    let discovery: BuildDiscovery
    let defaults: UserDefaults
    let workspaceStore: PanelWorkspaceStore
    let layoutStore: PanelLayoutStore
    var terminalChannels: [UUID: PanelTerminalSubscription] = [:] { didSet { self.scheduleTerminalExpiry() } }
    /// One weak-owner deadline task exists only while encrypted terminal subscriptions exist.
    var terminalExpiryTask: Task<Void, Never>?
    var terminalExpiryDeadline: Date?
    var credentialsWindow: NSWindow?
    var credentialSettings: CISettingsModel?
    var credentialCheckout: String?
    let notifications: PanelNotifications
    var activeAgentMacroReviewID: UUID?
    private var admissions: [UUID: Task<BridgeValue, Error>] = [:]
    private var ledger: [String: BridgeValue] = [:]
    private struct CatalogueQuery {
        let context: BridgeValue
        let project: ProjectContext
        let pinned: ProjectContext
        let thread: String?
        let scheme: String
        let includeTestPlans: Bool
        let startedAt = Date()
        var result: Result<BuildCatalogue, BuildError>?
    }
    private var catalogueQueries: [UUID: CatalogueQuery] = [:]
    let sourceObservations = SourceRevisionObservations()
    private let pinBuildProject: @Sendable (ProjectContext) async throws -> ProjectContext
    /// Connection bindings never enter the durable Codex workspace store.
    var clientCheckouts: [String: String] = [:]
    var ciEvidenceQueries: [UUID: (owner: String?, snapshot: CIAnalysisSnapshot, task: Task<CIEvidence, Error>)] = [:]
    var ciEvidenceResults: [UUID: Result<CIEvidence, Error>] = [:]
    var artifactQueries: [String: Task<TestArtifactCatalogue, Error>] = [:]
    var agentSelections: [UUID: VerifiedTestSelection] = [:]
    var cleanupPreviews = AgentCleanupPreviews()
    let cleanupPreviewScans: AgentCleanupPreviewScans
    var cleanupAdmissions: [UUID: AgentCleanupAdmission] = [:]
    var cleanupLedger: [String: BridgeValue] = [:]
    var simulatorChecks: [UUID: SimulatorCheckRecord] = [:]
    var pendingSimulatorBindings: [UUID: SimulatorBuildBinding] = [:]
    var simulatorBindings: [UUID: SimulatorBuildBinding] = [:]
    private var activeRequests = 0
    /// Private development hook; deliberately absent from the public MCP tool catalog.
    private let developmentUpdateID = UUID()
    /// Retain the prepared reservation so installer polling can retry an idle exit without another backup.
    private var updatePreparation: (id: UUID, owner: UUID, task: Task<Void, Error>, finished: Bool)?
    var developmentExit: (() -> Void)?
    var prepareUpdateBackup: (() async throws -> Void)?
    var developmentUpdateReady: Bool {
        self.developmentUpdateBlockers.isEmpty
    }
    var isPreparingUpdate: Bool {
        guard let preparation = self.updatePreparation, preparation.owner == self.model.updateOwner else { return false }
        return !preparation.finished
    }
    var canTerminateForUpdate: Bool {
        guard let preparation = self.updatePreparation, preparation.owner == self.model.updateOwner else { return false }
        return preparation.finished && self.developmentUpdateReady && !self.model.hasUnflushedHistory
    }
    var developmentUpdateBlockers: [String] {
        var blockers = self.model.developmentUpdateBlockers
        if self.connecting { blockers.append("plugin") }
        if catalogueQueries.values.contains(where: { if case .none = $0.result { return true }; return false }) { blockers.append("discovery") }
        if NSApp?.modalWindow != nil || self.credentialsWindow?.isVisible == true { blockers.append("dialog") }
        if self.credentialSettings?.checking == true { blockers.append("credentials") }
        if !self.admissions.isEmpty || self.activeRequests != 0 { blockers.append("requests") }
        if self.developmentExit == nil { blockers.append("owner") }
        return blockers
    }
    /// A single reservation covers native, CLI and MCP admission throughout backup and replacement.
    func prepareUpdate(owner: UUID) async throws -> Bool {
        let preparationID: UUID
        let preparation: Task<Void, Error>
        if let existing = updatePreparation {
            guard existing.owner == owner, model.updateOwner == owner else { return false }
            preparationID = existing.id
            preparation = existing.task
        } else {
            guard self.developmentUpdateReady, self.model.reserveUpdate(owner: owner) else { return false }
            preparationID = UUID()
            preparation = Task {
                try await self.model.flushHistoryForUpdate()
                try await self.prepareUpdateBackup?()
            }
            updatePreparation = (preparationID, owner, preparation, false)
        }
        do {
            try await preparation.value
            guard self.updatePreparation?.id == preparationID else { return false }
            guard self.developmentUpdateReady, model.updateOwner == owner, !model.hasUnflushedHistory else {
                self.releaseUpdate(owner: owner); return false
            }
            self.updatePreparation?.finished = true
            return true
        } catch {
            if self.updatePreparation?.id == preparationID { self.releaseUpdate(owner: owner) }
            throw error
        }
    }
    func releaseUpdate(owner: UUID) {
        if updatePreparation?.owner == owner { updatePreparation?.task.cancel(); updatePreparation = nil }
        self.model.releaseUpdate(owner: owner)
    }
    init(model: TaskCoordinator, defaults: UserDefaults = .standard, discovery: BuildDiscovery = .shared,
         pinBuildProject: @escaping @Sendable (ProjectContext) async throws -> ProjectContext = BuildDiscovery.pinned,
         cleanupPreviewScans: AgentCleanupPreviewScans = AgentCleanupPreviewScans()) {
        self.model = model; self.defaults = defaults; self.discovery = discovery
        self.pinBuildProject = pinBuildProject
        self.cleanupPreviewScans = cleanupPreviewScans
        self.notifications = PanelNotifications(model: model, defaults: defaults)
        self.workspaceStore = PanelWorkspaceStore(defaults: defaults, compatibility: model.activeProfile?.profile.compatibility); self.layoutStore = PanelLayoutStore(defaults: defaults, compatibility: model.activeProfile?.profile.compatibility)
        model.branchSwitch.worktreeOwner = { [weak self] path in
            guard let self else { return (nil, false) }
            let owned = self.model.branchSwitch.operations.contains { $0.worktree == path && !$0.phase.holdsCheckout }
                || self.model.ciRepair.sessions.contains { $0.worktree == path && ["pushed", "noChanges", "analyzed"].contains($0.stage) }
            return (self.workspaceStore.relatedThread(checkout: path), owned)
        }
        let agent = model.supportDirectory.appendingPathComponent("Agent")
        if let data = try? Data(contentsOf: agent.appendingPathComponent("cleanup.json")), let saved = try? JSONDecoder().decode([String: BridgeValue].self, from: data) { cleanupLedger = saved }
        if let data = try? Data(contentsOf: agent.appendingPathComponent("checks.json")), let saved = try? JSONDecoder().decode([UUID: SimulatorCheckRecord].self, from: data) { simulatorChecks = saved }
        for id in simulatorChecks.keys where simulatorChecks[id]?.status == "recording" { simulatorChecks[id]?.status = "interrupted"; simulatorChecks[id]?.finishedAt = Date() }
        if !simulatorChecks.isEmpty { try? saveSimulatorChecks() }
        model.simulatorScreen.onAgentOperation = { [weak self] in self?.recordSimulatorOperation($0) }
        model.simulatorScreen.onAgentSessionClosed = { [weak self] in self?.simulatorSessionClosed($0) }
        if let data = defaults.data(forKey: "mcpLocalRequests"), let ledger = try? JSONDecoder().decode([String: BridgeValue].self, from: data) { self.ledger = ledger }
    }
    // MARK: - Bridge lifecycle

    func start() {
        do { try self.listener.start { [weak self] request in
            guard let self else { return .init(id: request.id, error: "unavailable") }
            do { return .init(id: request.id, result: try await self.handle(request)) }
            catch let error as IntegrationError { return .init(id: request.id, error: error.code, message: text("mcp.error." + error.code)) }
            catch let blocker as BranchSwitchBlocker { return .init(id: request.id, error: "branchSwitch", message: blocker.message) }
            catch let error as BranchSwitchError {
                let message: String
                if case let .command(output) = error { message = output }
                else { message = text("branch.error." + String(describing: error)) }
                return .init(id: request.id, error: "branchSwitch", message: message)
            }
            catch let error as AtlassianError { return .init(id: request.id, error: error.rawValue, message: text("work.error." + error.rawValue)) }
            catch let error as WorkflowFieldError { return .init(id: request.id, result: error.payload, error: error.code, message: text("build.error." + error.code)) }
            catch let error as BuildError { return .init(id: request.id, error: error.rawValue, message: text("build.error." + error.rawValue)) }
            catch let error as AppleSimulatorError { let code = String(describing: error); return .init(id: request.id, error: code, message: text("simulator.error." + code)) }
            catch let error as JenkinsConnectionError { return .init(id: request.id, error: error.localizationKey, message: text(error.localizationKey)) }
            catch let error as CIError { return .init(id: request.id, error: error.localizationKey, message: text(error.localizationKey)) }
            catch ServiceToolError.persistence { return .init(id: request.id, error: "servicePersistence", message: text("service.persistence")) }
            catch { return .init(id: request.id, error: "unavailable", message: text("mcp.error.unavailable")) }
        } } catch { self.connectionMessage = text("mcp.error.unavailable") }
    }
    func stop() {
        cleanupPreviewScans.cancel()
        self.terminalExpiryTask?.cancel(); self.terminalExpiryTask = nil; self.terminalExpiryDeadline = nil
        for subscription in self.terminalChannels.values { subscription.stop() }
        self.terminalChannels.removeAll(); self.listener.stop()
    }
    deinit { self.terminalExpiryTask?.cancel() }
    struct IntegrationError: Error { let code: String }
    func failure(_ code: String) -> IntegrationError { .init(code: code) }
    // MARK: - State and immutable identities

    static func context(_ project: ProjectContext, profile: ProfileSnapshot? = nil) -> BridgeValue {
        .object(["checkoutId": .string(project.path), "branch": .string(project.branch), "sha": .string(project.commit), "xcode": .string(project.developerDirectory ?? ""), "appleTarget": (try? BridgeValue.encode(project.appleTarget)) ?? .null, "profileID": profile.map { .string($0.id) } ?? .null, "profileRevision": profile.map { .string($0.revision) } ?? .null])
    }
    func task(_ record: TaskRecord) -> BridgeValue {
        var result: [String: BridgeValue] = ["id": .string(record.id.uuidString), "actionID": .string(record.profileExecution?.actionID ?? record.action.rawValue), "progress": self.model.profileProgress[record.id].map(BridgeValue.string) ?? .null, "title": .string(record.displayTitle ?? (record.action == .bootstrap ? text("quick.bootstrap." + record.options.platform.rawValue) : text(record.action.titleKey))), "status": .string(record.status.rawValue), "createdAt": .string(record.createdAt.ISO8601Format()), "context": Self.context(record.executionProject, profile: record.profileExecution?.snapshot), "diagnosticAvailable": .bool(record.status == .failed || record.status == .interrupted), "needsInput": .bool(model.awaitingInput.contains(record.id)), "canCancel": .bool(record.status == .queued || record.status == .running)]
        result["panelResult"] = (try? record.panelResult.map(BridgeValue.encode)) ?? .null
        result["toolID"] = ProjectTool.identify(record).map { .string($0.rawValue) } ?? .null
        result["isPreview"] = .bool(record.profileExecution?.preview == true)
        result["terminalAvailable"] = .bool(model.terminalAvailable(for: record))
        result["startedAt"] = record.startedAt.map { .string($0.ISO8601Format()) } ?? .null
        result["finishedAt"] = record.finishedAt.map { .string($0.ISO8601Format()) } ?? .null
        if let recovery = record.resourceRecovery, recovery.owner != nil {
            result["resourceID"] = .string(recovery.resourceID)
            result["error"] = record.error.map(BridgeValue.string) ?? .null
            if record.status == .succeeded, !recovery.verified {
                result["status"] = .string("verifying")
                result["finishedAt"] = .null
            }
        }
        if record.cleanupTool != nil { result["cleanupPhase"] = .string(model.cleanupPhase(record)) }
        if record.action == .bootstrap {
            let phase: String
            switch self.model.launchState {
            case .blockedByXcode(record.id): phase = "blocked"
            case .closingXcode(record.id): phase = "closing"
            case .checking(record.id): phase = "checking"
            default: phase = record.status.rawValue
            }
            // Additive presentation metadata uses the same observed stages as the native card.
            var progress = self.model.bootstrapProgressID == record.id ? self.model.bootstrapProgress
                : self.model.quickBootstrapActivity.flatMap { $0.request.id == record.id ? $0.progress : nil } ?? BootstrapProgress(options: record.options)
            if record.status == .succeeded { progress.finish(succeeded: true) }
            result["bootstrap"] = .object(["platform": .string(record.options.platform.rawValue), "phase": .string(phase),
                "fraction": .number(progress.fraction),
                "resolvedSteps": .number(Double(progress.resolvedStepCount)), "totalSteps": .number(Double(progress.steps.count)),
                "canRepeat": .bool(self.bootstrapRepeatExecution(for: record) != nil),
                "stages": .array(progress.stages.map { .string($0.rawValue) }),
                "currentStage": progress.stage.map { .string($0.rawValue) } ?? .null,
                "completedStages": .array(progress.stages.filter { progress.completed.contains($0) }.map { .string($0.rawValue) })])
            result["startedAt"] = record.startedAt.map { .string($0.ISO8601Format()) } ?? .null
            result["finishedAt"] = record.finishedAt.map { .string($0.ISO8601Format()) } ?? .null
            result["error"] = record.error.map(BridgeValue.string) ?? .null
        }
        return .object(result)
    }

    /// Panel repeats use the saved parameters only while their profile remains authorized.
    func bootstrapRepeatExecution(for record: TaskRecord) -> ProfileExecution? {
        guard record.action == .bootstrap, ![.queued, .running].contains(record.status),
              let execution = record.profileExecution, !execution.preview, execution.binding?.role == .bootstrap,
              execution.action?.allowsMCP == true, execution.snapshot == self.model.activeProfile else { return nil }
        return execution
    }

    /// Only disclose the current checkout's cleanup identity and controls.
    private func cleanupState(for current: ProjectContext?) -> BridgeValue {
        let active = model.activeCleanup
        let elsewhere = active.map { $0.project.path != current?.path } ?? false
        var fields: [String: BridgeValue] = ["busyElsewhere": .bool(elsewhere)]
        if let active, !elsewhere, let tool = active.cleanupTool {
            var activity: [String: BridgeValue] = [
                "id": .string(active.id.uuidString), "toolID": .string(tool.rawValue),
                "phase": .string(model.cleanupPhase(active)),
                "canCancel": .bool(active.status == .queued || active.status == .running)
            ]
            if let progress = model.cleanupProgress[active.id] {
                activity["progress"] = .object([
                    "unit": .string(progress.unit.rawValue),
                    "completed": .number(Double(progress.completed)), "total": .number(Double(progress.total))
                ])
            }
            fields["active"] = .object(activity)
        }
        if let current, let result = model.latestCleanupResult(checkout: current.path),
           let tool = result.cleanupTool, let finishedAt = result.finishedAt {
            fields["result"] = .object([
                "id": .string(result.id.uuidString), "status": .string(result.status.rawValue),
                "toolID": .string(tool.rawValue),
                "finishedAtMS": .number(finishedAt.timeIntervalSince1970 * 1000)
            ])
        }
        return .object(fields)
    }
    private func remote(_ run: RemoteTestRun) -> BridgeValue {
        .object(["id": .string(run.id.uuidString), "branch": .string(run.branch), "plan": .string(run.plan.rawValue), "status": .string(run.status), "createdAt": .string(run.createdAt.ISO8601Format()), "updatedAt": run.updatedAt.map { .string($0.ISO8601Format()) } ?? .null, "error": run.error.map { .string(text($0)) } ?? .null, "jenkinsURL": (run.buildURL ?? run.queueURL).map { .string($0.absoluteString) } ?? .null, "gitlabURL": run.pipelineURL.map { .string($0.absoluteString) } ?? .null, "allureURL": run.allureURL.map { .string($0.absoluteString) } ?? .null, "pipelineID": run.pipelineID.map { .number(Double($0)) } ?? .null, "sha": run.sha.map(BridgeValue.string) ?? .null, "jobs": .array(run.jobs.map { .object(["name": .string($0.name), "status": .string($0.status), "allowFailure": .bool($0.allowFailure), "url": .string($0.url.absoluteString)]) })])
    }
    func project(_ threadID: String?) -> ProjectContext? {
        guard let threadID else { return model.project }
        if threadID.hasPrefix("mcp-session:") {
            return model.projects.first { $0.path == clientCheckouts[threadID] }
        }
        return model.projects.first { $0.path == workspaceStore.load(threadID).checkout }
    }
    static func compactCI(_ summary: CICompactSummary?) -> BridgeValue {
        guard let summary else { return .null }
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        guard let value = (try? JSONDecoder().decode(BridgeValue.self, from: encoder.encode(summary)))?.object else { return .null }
        return .object(value)
    }

    /// Profile definitions are encoded once per imported revision, independent of task and panel updates.
    private func profileFields() -> [String: BridgeValue] {
        let profile = model.activeProfile
        if let cached = profilePresentation, cached.id == profile?.id, cached.revision == profile?.revision {
            return cached.fields
        }
        let definitions = profile?.profile.actions.filter(\.allowsMCP) ?? []
        let actions: [BridgeValue] = definitions.map {
            .object(["id": .string($0.id), "title": .string($0.title), "presentation": .string($0.presentation.rawValue),
                     "remote": .bool($0.remote != nil), "parameters": (try? BridgeValue.encode($0.parameters)) ?? .array([])])
        }
        let allowed = Set(definitions.map(\.id))
        let interface = profile?.profile.interface.map {
            ProfileInterface(version: $0.version, bindings: $0.bindings.filter { allowed.contains($0.actionID) },
                             toolTitles: $0.toolTitles, generatorTitles: $0.generatorTitles, toolDescriptions: $0.toolDescriptions,
                             toolEffects: $0.toolEffects, generatorDescriptions: $0.generatorDescriptions)
        }
        let fields: [String: BridgeValue] = [
            "profile": (try? BridgeValue.encode(profile.map { ["id": $0.id, "revision": $0.revision, "title": $0.profile.title] })) ?? .null,
            "interface": (try? BridgeValue.encode(interface)) ?? .null,
            "actions": .array(actions)
        ]
        profilePresentation = (profile?.id, profile?.revision, fields)
        return fields
    }

    private func state(threadID: String? = nil, includeAppearance: Bool = false, includeCodexAppearance: Bool = false) -> BridgeValue {
        let current = project(threadID)
        let workOwner = threadID ?? "desktop"
        let surface = OpenCodeMimic.panelSurface(threadID: threadID)

        let ciContext = current.flatMap { project in self.model.ciSettings.connection(forCheckout: project.path, services: self.model.activeProfile?.profile.services).map { CIContext(project: project, connection: $0) } }
        let ciSummaries = threadID.map { self.model.ciMonitor.heartbeatSummaries(threadID: $0, context: ciContext) } ?? self.model.ci.compactSummaries
        let encodedCISummaries = ciSummaries.map(Self.compactCI)
        let ciState = ciContext.flatMap { self.model.ciMonitor.state(for: $0) }
        let simulatorQueue = model.simulatorScreen.records.filter { $0.status.isPending || $0.holdsQueue }.map { record -> BridgeValue in
            var item = record.metadata.object ?? [:]
            item["context"] = Self.context(record.project)
            item["title"] = .string(text("panel.block.simulators"))
            return .object(item)
        }
        var fields: [String: BridgeValue] = ["branchRebase": .bool(current.map { model.branchSwitch.rebaseEnabled(path: $0.path) } ?? false), "branchSwitch": current.flatMap { model.branchSwitch.latest(path: $0.path) }.map(Self.branchMetadata) ?? .null, "checkoutLocked": .bool(model.switchingBranch), "toolsPreferences": (try? BridgeValue.encode(model.toolsPreferences.value)) ?? .null, "ciSummaries": .array(encodedCISummaries), "ciSummary": encodedCISummaries.first ?? .null, "notices": .array(current.map { notifications.poll(checkout: $0.path) } ?? []), "layout": (try? BridgeValue.encode(layoutStore.prepareForPresentation(surface))) ?? .null, "workspace": threadID.flatMap { try? BridgeValue.encode(workspaceStore.load($0)) } ?? .null, "needsBinding": .bool(threadID != nil && current == nil), "queue": .array(self.model.records.filter { $0.status == .running || $0.status == .queued }.map(self.task) + self.model.builds.records.filter { $0.status == .running || $0.status == .queued || $0.status == .preparing }.map { BuildBridge.summary(self.model.builds.presentation($0)) } + simulatorQueue), "simulator": self.model.simulatorScreen.viewerMetadata(thread: threadID, project: current), "context": current.map { Self.context($0, profile: self.model.activeProfile) } ?? .null, "version": .number(3), "builds": .array(self.model.builds.records.filter { current == nil ? threadID == nil : $0.project.path == current?.path }.suffix(100).reversed().map { BuildBridge.summary(self.model.builds.presentation($0)) }), "tasks": .array(self.model.records.filter { current == nil ? threadID == nil : $0.project.path == current?.path }.suffix(100).reversed().map(self.task)), "runs": .array(self.model.profileRemote.runs.filter { current == nil ? threadID == nil : $0.checkout.path == current?.path }.prefix(100).map(self.profileRemoteSummary)), "jenkinsConfigured": .bool(self.model.jenkinsSettings.connection != nil), "progress": .string(self.model.branchSwitch.active.map { text("branch.phase." + $0.phase.rawValue) } ?? (self.model.bootstrapIsBlocked ? text("bootstrap.xcode.waiting") : self.model.busy ? text("status.running") : text("status.idle")))]
        fields.merge(profileFields()) { _, newValue in newValue }
        fields["lifecycle"] = model.lifecycleMetadata
        if includeCodexAppearance, surface == .codex {
            if let preview = model.macroPilotPreview(for: current), let owner = preview.pilotProfileID, let current {
                fields["macroPilot"] = .object([
                    "profileID": .string(owner),
                    "checkout": .string(current.path),
                    "branch": .string(current.branch),
                    "snapshot": (try? preview.state.panelPayload()) ?? .null
                ])
            } else if let preview = model.macroPreview {
                fields["macroPreview"] = try? preview.state.panelPayload()
            }
        }
        fields["cleanup"] = cleanupState(for: current)
        if includeAppearance || includeCodexAppearance {
            let card = current.flatMap { model.builds.panelActivity(project: $0) }
            fields["buildCardActivityID"] = card.map { .string($0.id.uuidString) } ?? .null
            if let card, !(fields["builds"]?.array ?? []).contains(where: { $0["id"].string == card.id.uuidString }) {
                fields["builds"] = .array((fields["builds"]?.array ?? []) + [BuildBridge.summary(card)])
            }
        }
        let panels = model.activeProfile?.profile.panels(checkout: current?.path) ?? []
        if let profile = model.activeProfile, let current {
            fields["layout"] = try? BridgeValue.encode(layoutStore.introduce(panels, profileID: profile.id, checkout: current.path, surface: surface))
        }
        let services = model.activeProfile?.profile.serviceTools?.filter { tool in current.map { tool.matches($0.path) } ?? false } ?? []
        if let profile = model.activeProfile, let current { fields["layout"] = try? BridgeValue.encode(layoutStore.introduceServiceTools(services, profileID: profile.id, checkout: current.path, surface: surface)) }
        fields["ciConfigured"] = .bool(ciContext != nil)
        fields["ciLoading"] = .bool(ciState?.loading == true && ciState?.loadedAt == nil)
        fields["ciAccount"] = ciState?.user.map { .string($0.username) } ?? .null
        fields["ciScopeID"] = ciContext.map { .string($0.connection.id.uuidString + ":" + String($0.connection.projectID) + ":" + (ciState?.user.map { String($0.id) } ?? "unknown")) } ?? .null
        fields["serviceToolCatalog"] = .array(services.filter(\.mcpAllowed).map { .object(["id": .string($0.id), "title": .string($0.title)]) })
        fields["serviceTools"] = .array(services.map { tool in
            var value = tool.catalog.object ?? [:]
            value["block"] = .string(tool.block(profileID: model.activeProfile!.id).rawValue)
            value["environmentPanelID"] = .string(tool.source.panelID)
            return .object(value)
        })
        fields["customPanels"] = .array(panels.map { panel in
            var value = (try? BridgeValue.encode(panel).object) ?? [:]
            value.removeValue(forKey: "requiredFiles")
            value["block"] = .string(panel.block(profileID: model.activeProfile!.id).rawValue)
            return .object(value)
        })
        if includeAppearance { fields["appearance"] = .string(model.appearance.selection.compatibleAppearance.rawValue) }
        if includeCodexAppearance {
            var appearance = (try? BridgeValue.encode(model.codexAppearance.value).object) ?? [:]
            appearance["persistenceFailed"] = .bool(model.codexAppearance.persistenceFailed)
            fields["codexAppearance"] = .object(appearance)
            fields["profileImport"] = .object([
                "importing": .bool(model.importingProfile),
                "failed": .bool(model.profileImportFailed)
            ])
        }
        fields["work"] = (try? workPayload(workOwner)) ?? .null
        fields["capabilities"] = AgentWorkflow.capabilities
        if includeCodexAppearance, let current, let threadID {
            fields["ciConnections"] = ciConnectionPresentation(gitlab: ciContext?.connection)
            if let profile = model.activeProfile, let jenkins = model.jenkinsSettings.connection {
                fields["ciUnconfirmed"] = .array(model.profileRemote.unconfirmedSubmissions(checkout: current.path, snapshot: profile, jenkins: jenkins).compactMap { run in
                    guard let action = run.execution.action, let role = run.execution.binding?.role,
                          [.uiTests, .qualityGates, .beta].contains(role),
                          let parameters = try? ProfileValidation.parameters(run.execution.parameters, action: action) else { return nil }
                    return .object(["actionID": .string(action.id), "parameters": .object(parameters.mapValues(BridgeValue.string))])
                })
            }
            let sessions = model.ciRepair.sessions.filter {
                $0.owner == threadID && ($0.snapshot.project.path == current.path || $0.worktree == current.path)
            }.sorted { $0.updatedAt > $1.updatedAt }
            var runs: Set<String> = []
            fields["ciRepairs"] = .array(sessions.filter {
                runs.insert($0.snapshot.project.path + "\0" + $0.snapshot.summary.identity).inserted
            }.prefix(24).map(ciRepairPresentation))
        }
        return .object(fields)
    }
    func canAccess(_ project: ProjectContext, threadID: String?) -> Bool { threadID == nil || self.project(threadID)?.path == project.path }
    func expected(_ value: BridgeValue, threadID: String? = nil) throws -> ProjectContext {
        guard let current = project(threadID), value == Self.context(current, profile: self.model.activeProfile) else { throw self.failure("context") }
        return current
    }
    func profileRemoteSummary(_ run: ProfileRemoteRun) -> BridgeValue {
        .object(["id": .string(run.id.uuidString), "actionID": .string(run.execution.actionID), "title": .string(run.execution.action?.title ?? run.execution.actionID), "branch": .string(run.branch), "plan": .string(run.execution.action?.title ?? ""), "status": .string(run.status), "createdAt": .string(run.createdAt.ISO8601Format()), "error": run.error.map(BridgeValue.string) ?? .null, "jenkinsURL": (run.buildURL ?? run.queueURL).map { .string($0.absoluteString) } ?? .null, "jenkinsQueueURL": .string(run.jenkins.baseURL.appendingPathComponent("queue").absoluteString), "gitlabURL": run.pipelineURL.map { .string($0.absoluteString) } ?? .null, "allureURL": run.reportURL.map { .string($0.absoluteString) } ?? .null, "jobs": (try? BridgeValue.encode(run.jobs)) ?? .array([])])
    }
    // MARK: - Constrained tools

    /// Every method is checked again here: MCP schemas are advisory, not an authorization boundary.
    func handle(_ request: MimicBridgeRequest) async throws -> BridgeValue {
        if request.method == WorkflowContract.macroCatalogueMarker {
            guard request.parameters.isEmpty else { throw failure("arguments") }
            return .object(["marker": .string(model.macroCatalogueMarker)])
        }
        if request.method == "opencode_attach" {
            guard let thread = request.threadID, OpenCodeMimic.panelSurface(threadID: thread) == .openCode,
                  request.clientName == OpenCodeMimic.clientName,
                  Set(request.parameters.keys) == ["directory"],
                  let directory = request.parameters["directory"]?.string,
                  directory.hasPrefix("/"), directory.utf8.count <= 4096, !directory.contains("\0") else { throw failure("arguments") }
            var workspace = workspaceStore.load(thread)
            if workspace.openCodeDirectory != directory || project(thread) == nil {
                let checked = try await model.bindPanelCheckout(directory)
                workspace = workspaceStore.load(thread)
                workspace.checkout = checked.path
                workspace.openCodeDirectory = directory
                try workspaceStore.save(workspace, for: thread)
                model.work.bind(owner: thread, project: checked, profile: model.activeProfile)
            }
            return .object([:])
        }
        if let sessionID = request.clientSessionID {
            guard request.threadID == nil || request.threadID == "", let uuid = UUID(uuidString: sessionID) else { throw failure("arguments") }
            let identity = "mcp-session:" + uuid.uuidString
            if request.method == "release_client_session" {
                guard request.parameters.isEmpty else { throw failure("arguments") }
                model.work.contexts.release(identity)
                clientCheckouts[identity] = nil
                cleanupPreviews.remove(owner: identity)
                agentSelections = agentSelections.filter { $0.value.owner != identity }
                catalogueQueries = catalogueQueries.filter { $0.value.thread != identity }
                return .object([:])
            }
            // Host-specific panel and branch ownership cannot be acquired by a connection ID.
            guard request.method != "open_panel", !PanelBridge.appTools.contains(request.method),
                  !(BranchSwitchBridge.tools + BranchSwitchBridge.appTools + SimulatorBridge.appTools).contains(request.method) else { throw failure("arguments") }
            return try await handle(.init(method: request.method, parameters: request.parameters, id: request.id, version: request.version, threadID: identity, presentationMetadataVersion: request.presentationMetadataVersion, clientName: request.clientName, helperIdentity: request.helperIdentity))
        }
        if let helper = request.helperIdentity, helper.toolSchemaRevision != AgentWorkflow.schemaRevision,
           AgentWorkflow.mutations.contains(request.method) || ["build_project", "build_for_testing", "run_selected_tests", "cli_build_project", "cli_build_for_testing", "cli_run_selected_tests", "cancel_build_activity"].contains(request.method) {
            return .object(["status": .string("blocked"), "code": .string("incompatibleToolSchema"), "delivery": AgentWorkflow.delivery(helper)])
        }
        if (ServiceToolBridge.tools + ServiceToolBridge.appTools).contains(request.method) {
            guard !model.updateReserved || !["run_service_tool_action", "panel_service_run", "panel_service_save"].contains(request.method) else { throw failure("updating") }
            return try serviceRequest(request)
        }
        if (AtlassianBridge.tools + AtlassianBridge.appTools).contains(request.method) { return try await workRequest(request) }
        // Private developer inspection; available only while the user-enabled footer is sampling.
        if request.method == "get_frame_diagnostics" {
            guard request.threadID == nil, request.parameters.isEmpty || request.parameters == ["reset": .bool(true)] else { throw self.failure("arguments") }
            guard let view = FramePerformanceTrace.view, view.displayLink != nil else { return .object(["sampling": .bool(false)]) }
            if request.parameters["reset"] == .bool(true) { view.resetMeasurements() }
            return .object(["sampling": .bool(true), "cadence": try BridgeValue.encode(view.report), "mainThreadCPUSeconds": .number(view.mainThreadCPUSeconds)])
        }
        if ["prepare_development_update", "get_development_update_state"].contains(request.method) {
            guard request.parameters.isEmpty else { throw self.failure("arguments") }
            let ready = request.method == "prepare_development_update" ? try await self.prepareUpdate(owner: self.developmentUpdateID) : self.developmentUpdateReady
            if ready, request.method == "prepare_development_update", let preparationID = self.updatePreparation?.id {
                // Recheck on the exit turn: another request may have arrived while the reply was sent.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.updatePreparation?.id == preparationID else { return }
                    guard self.canTerminateForUpdate else { self.releaseUpdate(owner: self.developmentUpdateID); return }
                    self.developmentExit?()
                }
            }
            return .object(["ready": .bool(ready), "blockers": .array(self.developmentUpdateBlockers.map(BridgeValue.string))])
        }
        if request.method == "panel_poll_state" {
            guard let owner = request.threadID, !owner.isEmpty, Set(request.parameters.keys) == ["afterRevision"],
                  request.parameters["afterRevision"]?.string != nil else { throw failure("arguments") }
            await model.simulatorScreen.prepareViewerMetadata(for: project(owner))
            let current = project(owner), previous = panelPollSnapshots[owner]
            let defaultVersion = current?.developerDirectory == nil ? model.simulatorScreen.cachedDefaultViewerVersion : ""
            if let previous, previous.modelRevision == model.presentationRevision, previous.epoch == panelPollEpoch,
               previous.project == current, previous.defaultViewerVersion == defaultVersion,
               previous.token == request.parameters["afterRevision"]?.string {
                return .object(["revision": .string(previous.token), "changed": .bool(false)])
            }
            if previous?.project != current || previous == nil { model.work.bind(owner: owner, project: current, profile: model.activeProfile) }
            let token = UUID().uuidString
            if panelPollSnapshots.count >= 128 { panelPollSnapshots.removeAll() }
            panelPollSnapshots[owner] = PanelPollSnapshot(modelRevision: model.presentationRevision, epoch: panelPollEpoch,
                                                          project: current, defaultViewerVersion: defaultVersion, token: token)
            let interval = ResourceTrace.begin("Panel snapshot", cause: "revision changed")
            defer { ResourceTrace.end("Panel snapshot", interval) }
            var snapshot = state(threadID: owner, includeAppearance: true, includeCodexAppearance: true).object ?? [:]
            let surface = OpenCodeMimic.panelSurface(threadID: owner)
            snapshot["aiUsage"] = layoutStore.load(surface).blocks.contains(.ai) ? model.aiUsage.panelUsage : .null
            snapshot["delivery"] = AgentWorkflow.delivery(request.helperIdentity)
            return .object(["revision": .string(token), "changed": .bool(true), "state": .object(snapshot)])
        }
        if request.method.hasPrefix("panel_"), !["panel_branch_heartbeat", "panel_ci_delivery", "panel_get_tool_configuration", "panel_get_ci_details", "panel_get_ci_feed", "panel_get_workspace", "panel_get_preview", "panel_terminal_poll", "panel_work_context", "panel_work_search", "panel_work_page", "panel_service_configuration", "panel_service_result"].contains(request.method) {
            panelPollEpoch &+= 1
        }
        if self.model.updateReserved {
            // Reads remain available to existing observers. Mutations fail before request-ledger admission.
            let reads = ["get_build_readiness", "wait_build_activity", "get_build_result", "get_build_configuration_state", "get_state", "get_action_configuration", "get_task", "get_task_log", "get_build_activity", "get_build_log", "get_simulator_activity", "get_simulator_screen", "get_panel_state"]
            guard reads.contains(request.method) || AgentWorkflow.tools.contains(request.method) && !AgentWorkflow.mutations.contains(request.method) else { throw self.failure("updating") }
        }
        self.activeRequests += 1
        defer { self.activeRequests -= 1 }
        if (SimulatorBridge.tools + SimulatorBridge.appTools + ["refresh_simulator_screen"]).contains(request.method) { return try await simulatorRequest(request) }
        if AgentWorkflow.tools.contains(request.method) { do { return try await agentRequest(request) } catch let error as WorkflowFieldError { return error.payload } }
        if BuildBridge.tools.contains(request.method) || ["get_build_log", "cli_build_project", "cli_build_for_testing", "cli_run_selected_tests"].contains(request.method) { do { return try await buildRequest(request) } catch let error as WorkflowFieldError { return error.payload } }
        let p = request.parameters
        if let method = ["preview_generator": "panel_preview_generator", "get_generator_preview": "panel_get_preview", "generate_files": "panel_generate"][request.method] {
            return try await panelRequest(.init(method: method, parameters: p, threadID: request.threadID))
        }
        if BranchSwitchBridge.tools.contains(request.method) { return try await branchRequest(request) }
        if BranchSwitchBridge.appTools.contains(request.method) { return try await panelBranchRequest(request) }
        if PanelBridge.appTools.contains(request.method) { return try await panelRequest(request) }
        if request.method == "open_native_task", Set(p.keys) == ["taskID"], let id = p["taskID"]?.string.flatMap(UUID.init(uuidString:)), let record = model.builds.records.first(where: { $0.id == id }), canAccess(record.project, threadID: request.threadID) { model.showBuildResult(id); return BuildBridge.metadata(model.builds.presentation(record)) }
        let allowed: [String: Set<String>] = ["open_panel": ["checkout"], "bind_project": ["checkout"], "get_state": [], "get_task": ["taskID"], "get_task_diagnostic": ["taskID"], "cancel_local_task": ["taskID"], "open_native_task": ["taskID"], "list_remote_branches": ["query"], "run_local_action": ["actionID", "parameters", "context", "requestID"], "run_remote_action": ["actionID", "parameters", "context", "requestID"], "get_remote_run": ["runID"], "get_action_configuration": ["actionID"]]
        guard let keys = allowed[request.method], Set(p.keys).isSubset(of: keys), (["list_remote_branches", "open_panel"].contains(request.method) || Set(p.keys) == keys) else { throw self.failure("arguments") }
        switch request.method {
        case "open_panel", "bind_project", "get_state":
            if request.method == "bind_project", p["checkout"]?.string == nil { throw failure("arguments") }
            if ["open_panel", "bind_project"].contains(request.method), let checkout = p["checkout"]?.string {
                guard let threadID = request.threadID, !threadID.isEmpty, checkout.hasPrefix("/"), checkout.utf8.count <= 4096 else { throw failure("arguments") }
                let checked = try await model.bindPanelCheckout(checkout)
                if threadID.hasPrefix("mcp-session:") {
                    guard clientCheckouts.count < 1024 || clientCheckouts[threadID] != nil else { throw BuildError.capacity }
                    clientCheckouts[threadID] = checked.path
                } else {
                    var workspace = workspaceStore.load(threadID); workspace.checkout = checked.path
                    try workspaceStore.save(workspace, for: threadID)
                }
            }
            if let current = project(request.threadID) { await model.refreshPanelContext(current.path) }
            await model.simulatorScreen.prepareViewerMetadata(for: project(request.threadID))
            model.work.bind(owner: request.threadID ?? "desktop", project: project(request.threadID), profile: model.activeProfile)
            var fields = self.state(threadID: request.threadID, includeAppearance: request.presentationMetadataVersion == 1 || request.presentationMetadataVersion == 2, includeCodexAppearance: request.presentationMetadataVersion == 2).object ?? [:]
            fields["delivery"] = AgentWorkflow.delivery(request.helperIdentity)
            return .object(fields)
        case "get_task", "get_task_diagnostic", "cancel_local_task", "open_native_task":
            guard let id = p["taskID"]?.string.flatMap(UUID.init(uuidString:)) else { throw self.failure("notFound") }
            if let recovery = try agentResourceTask(id, owner: request.threadID, cancel: request.method == "cancel_local_task") {
                if request.method == "get_task" || request.method == "cancel_local_task" { return recovery }
            }
            if request.method == "cancel_local_task" {
                await model.simulatorScreen.prepareViewerMetadata(for: project(request.threadID))
            }
            if request.method == "cancel_local_task", let admission = model.cleanupAdmission,
               admission.id == id, project(request.threadID)?.path == admission.project.path {
                model.cancel(id: id)
                return self.state(threadID: request.threadID)
            }
            guard let record = self.model.records.first(where: { $0.id == id }), canAccess(record.project, threadID: request.threadID) else { throw self.failure("notFound") }
            if request.method == "cancel_local_task" { self.model.cancel(id: id); return self.state(threadID: request.threadID) }
            if request.method == "open_native_task" { self.model.showHistory(id: id, focusTerminal: true); return self.task(record) }
            if request.method == "get_task" { return self.task(record) }
            guard record.status == .failed || record.status == .interrupted else { throw self.failure("diagnostic") }
            let snapshot = self.model.diagnosticSnapshot(for: record)
            return .object(["task": self.task(record), "text": .string(snapshot.text), "truncated": .bool(snapshot.truncated), "outputUnavailable": .bool(snapshot.outputUnavailable), "analysisPrompt": .string(snapshot.prompt(fragment: snapshot.text, comment: ""))])
        case "get_action_configuration":
            guard let current = project(request.threadID), let profile = model.activeProfile,
                  let id = p["actionID"]?.string, let action = profile.profile.actions.first(where: { $0.id == id && $0.allowsMCP && $0.remote != nil }), let connection = self.model.jenkinsSettings.connection else { throw self.failure("arguments") }
            let contract = try await self.model.profileRemote.contract(action: action, connection: connection)
            guard project(request.threadID) == current, model.activeProfile == profile, model.jenkinsSettings.connection == connection else { throw failure("context") }
            return .object(["actionID": .string(id), "context": Self.context(current, profile: profile), "fields": (try? BridgeValue.encode(contract.fields)) ?? .object([:])])
        case "run_local_action": return try await self.local(p, threadID: request.threadID)
        case "list_remote_branches":
            guard let current = project(request.threadID), let connection = self.model.ciSettings.connection(forCheckout: current.path, services: self.model.activeProfile?.profile.services) else { throw self.failure("credentials") }
            let query = p["query"]?.string ?? ""
            guard query.utf8.count <= 1024 else { throw self.failure("arguments") }
            let names = try await self.model.ciSettings.authenticatedClient.branches(connection: connection, search: query, token: self.model.ciSettings.token(for: connection))
            return .object(["branches": .array(names.map(BridgeValue.string))])
        case "run_remote_action": return try await self.remoteProfile(p, threadID: request.threadID)
        case "get_remote_run":
            guard let id = p["runID"]?.string.flatMap(UUID.init(uuidString:)), let run = self.model.profileRemote.runs.first(where: { $0.id == id }), canAccess(run.checkout, threadID: request.threadID) else { throw self.failure("notFound") }
            return self.profileRemoteSummary(run)
        default: throw self.failure("arguments")
        }
    }

    // MARK: - Agent resource recovery

    /// Reserves the caller's task ID before awaiting native admission so a lost MCP reply cannot trigger another run.
    func restoreAgentBuildResources(_ request: MimicBridgeRequest) async throws -> BridgeValue {
        let method = WorkflowContract.restoreBuildResources
        let p = request.parameters
        try WorkflowContract.validate(p, method: method)
        guard let owner = request.threadID, let id = p["requestID"]?.string.flatMap(UUID.init(uuidString:)),
              let context = p["context"], let resourceID = p["resourceID"]?.string,
              context["checkoutId"].string == self.project(owner)?.path else { throw failure("context") }

        let recovery = BuildResourceRecovery(resourceID: resourceID, expectedVersion: p["expectedVersion"]?.string, owner: owner)
        let key = id.uuidString
        let fingerprint = BridgeValue.object([
            "owner": .string(owner), "context": context, "resourceID": .string(resourceID),
            "expectedVersion": p["expectedVersion"] ?? .null
        ])
        if let entry = ledger[key] {
            guard entry["resourceRecovery"] == fingerprint else { throw failure("duplicate") }
            if let pending = admissions[id] { return try await pending.value }
            return resourceTaskResult(id, entry: entry)
        }
        guard ledger["remote:" + key] == nil, admissions[id] == nil else { throw failure("duplicate") }
        if let record = model.records.first(where: { $0.id == id }) {
            guard record.resourceRecovery?.owner == owner, record.resourceRecovery?.resourceID == resourceID,
                  record.resourceRecovery?.expectedVersion == recovery.expectedVersion,
                  context == Self.context(record.project, profile: record.profileExecution?.snapshot) else { throw failure("duplicate") }
            return task(record)
        }

        let project = try expected(context, threadID: owner)
        guard ledger.count < 10_000 else { throw failure("capacity") }
        ledger[key] = .object(["resourceRecovery": fingerprint])
        defaults.set(try JSONEncoder().encode(ledger), forKey: "mcpLocalRequests")
        let operation = Task<BridgeValue, Error> {
            do {
                try Task.checkCancellation()
                _ = try await model.restoreBuildResources(project: project, platform: .ios, resourceID: resourceID, requestID: id, agent: recovery) {
                    (try? self.expected(context, threadID: owner)) == project
                }
            } catch {
                if !model.records.contains(where: { $0.id == id }) {
                    let cancelled = Task.isCancelled || (error as? BuildError) == .stopped
                    let status = cancelled ? "cancelled" : "blocked"
                    let code = cancelled ? "cancelled" : (error as? BuildError)?.rawValue ?? "unavailable"
                    ledger[key] = .object(["resourceRecovery": fingerprint, "status": .string(status), "code": .string(code)])
                    defaults.set(try JSONEncoder().encode(ledger), forKey: "mcpLocalRequests")
                }
            }
            return resourceTaskResult(id, entry: ledger[key] ?? .null)
        }
        admissions[id] = operation
        defer { admissions[id] = nil }
        return try await operation.value
    }

    /// Authorize access to the exact recovery, including the interval before a task record exists.
    private func agentResourceTask(_ id: UUID, owner: String?, cancel: Bool) throws -> BridgeValue? {
        let entry = ledger[id.uuidString] ?? .null
        let identity = entry["resourceRecovery"]
        let record = model.records.first(where: { $0.id == id })
        guard let caller = identity["owner"].string ?? record?.resourceRecovery?.owner else { return nil }
        let checkout = identity["context"]["checkoutId"].string ?? record?.project.path
        guard caller == owner, checkout == project(owner)?.path else { throw failure("notFound") }
        if cancel {
            if record != nil {
                model.cancel(id: id)
            } else {
                admissions[id]?.cancel()
                model.resourceRecoveryRequests[id]?.task.cancel()
            }
        }
        if record == nil, entry["status"].string == nil, admissions[id] != nil {
            return .object(["id": .string(id.uuidString), "status": .string(cancel ? "cancelling" : "admitting"), "canCancel": .bool(!cancel)])
        }
        return resourceTaskResult(id, entry: entry)
    }

    private func resourceTaskResult(_ id: UUID, entry: BridgeValue) -> BridgeValue {
        if let record = model.records.first(where: { $0.id == id }) { return task(record) }
        var fields: [String: BridgeValue] = [
            "id": .string(id.uuidString), "resourceID": entry["resourceRecovery"]["resourceID"],
            "status": entry["status"].string.map(BridgeValue.string) ?? .string("unknown"), "canCancel": .bool(false)
        ]
        if let code = entry["code"].string { fields["code"] = .string(code) }
        return .object(fields)
    }

    // MARK: - Profile actions

    func local(_ p: [String: BridgeValue], threadID: String? = nil, preview: Bool = false, allowGenerator: Bool = false, preventToolRepeat: Bool = false, repeatedBootstrap: TaskRecord? = nil) async throws -> BridgeValue {
        guard let id = p["requestID"]?.string.flatMap(UUID.init(uuidString:)), let actionName = p["actionID"]?.string, let values = p["parameters"]?.object, values.values.allSatisfy({ $0.string != nil }) else { throw self.failure("arguments") }
        var fingerprintFields = p; fingerprintFields["threadID"] = threadID.map(BridgeValue.string) ?? .null; fingerprintFields["preview"] = .bool(preview)
        if let repeatedBootstrap { fingerprintFields["repeatedBootstrap"] = .string(repeatedBootstrap.id.uuidString) }
        let fingerprint = BridgeValue.object(fingerprintFields)
        if let entry = self.ledger[id.uuidString] {
            guard entry["parameters"] == fingerprint else { throw self.failure("duplicate") }
            if let inflight = self.admissions[id] { return try await inflight.value }
            if let record = self.model.records.first(where: { $0.id == id }) { return self.task(record) }
            if let error = entry["error"].string { throw self.failure(error) }
            throw self.failure("unknown")
        }
        guard !model.records.contains(where: { $0.id == id && $0.resourceRecovery?.owner != nil }) else { throw failure("duplicate") }
        let context = try self.expected(p["context"] ?? .null, threadID: threadID)
        let execution: ProfileExecution
        if let repeatedBootstrap {
            guard repeatedBootstrap.project.path == context.path, !self.model.bootstrapLocked,
                  let captured = repeatedBootstrap.profileExecution else { throw self.failure("admission") }
            execution = captured
        } else {
            guard let snapshot = self.model.activeProfile else { throw self.failure("arguments") }
            execution = ProfileExecution(snapshot: snapshot, actionID: actionName, parameters: values.mapValues { $0.string! }, preview: preview)
        }
        guard let action = execution.action, action.allowsMCP, action.remote == nil,
              action.presentation != .generator || allowGenerator else { throw self.failure("arguments") }
        guard (try? ProfileValidation.parameters(execution.parameters, action: action)) != nil else { throw self.failure("arguments") }
        var toolAdmission: String?
        if repeatedBootstrap != nil {
            let key = context.path + "|bootstrap"
            guard !model.toolAdmissions.contains(key),
                  !model.records.contains(where: { $0.project.path == context.path && $0.action == .bootstrap && [.queued, .running].contains($0.status) }) else { throw failure("toolBusy") }
            model.toolAdmissions.insert(key); toolAdmission = key
        } else if preventToolRepeat {
            guard let role = execution.binding?.role, let tool = ProjectTool.allCases.first(where: { $0.roles.contains(role) }) else { throw failure("arguments") }
            if !tool.isCleanup {
                let key = context.path + "|" + tool.rawValue
                guard !model.toolAdmissions.contains(key), !model.records.contains(where: { $0.project.path == context.path && ProjectTool.identify($0) == tool && [.queued, .running].contains($0.status) }) else { throw failure("toolBusy") }
                model.toolAdmissions.insert(key); toolAdmission = key
            }
        }
        defer { if let toolAdmission { model.toolAdmissions.remove(toolAdmission) } }
        guard self.ledger.count < 10000 else { throw self.failure("capacity") }
        self.ledger[id.uuidString] = .object(["parameters": fingerprint])
        self.defaults.set(try JSONEncoder().encode(self.ledger), forKey: "mcpLocalRequests")
        let operation = Task<BridgeValue, Error> {
            let record: TaskRecord? = try await withCheckedThrowingContinuation { continuation in
                // Check on the same actor turn as requestProfile's reservation. Replays were handled above the admission gate.
                if execution.cleanupTool != nil, self.model.activeCleanup != nil {
                    continuation.resume(throwing: self.failure("cleanupBusy"))
                    return
                }
                self.model.requestProfile(execution: execution, expected: context, recordID: id, reveal: false) { continuation.resume(returning: $0) }
            }
            guard let record else { throw self.failure("admission") }
            return self.task(record)
        }
        self.admissions[id] = operation
        defer { self.admissions[id] = nil }
        do { return try await operation.value }
        catch let error as IntegrationError {
            self.ledger[id.uuidString] = .object(["parameters": fingerprint, "error": .string(error.code)])
            self.defaults.set(try JSONEncoder().encode(self.ledger), forKey: "mcpLocalRequests")
            throw error
        }
    }

    private func remoteProfile(_ p: [String: BridgeValue], threadID: String? = nil) async throws -> BridgeValue {
        guard let id = p["requestID"]?.string.flatMap(UUID.init(uuidString:)) else { throw self.failure("arguments") }
        guard ledger[id.uuidString]?["resourceRecovery"].object == nil else { throw failure("duplicate") }
        var fingerprintFields = p; fingerprintFields["threadID"] = threadID.map(BridgeValue.string) ?? .null
        let fingerprint = BridgeValue.object(fingerprintFields)
        let key = "remote:" + id.uuidString
        if let entry = self.ledger[key] {
            guard entry["parameters"] == fingerprint else { throw self.failure("duplicate") }
            if let pending = self.admissions[id] { return try await pending.value }
            if let run = self.model.profileRemote.runs.first(where: { $0.requestID == id || $0.id.uuidString == entry["runID"].string }) {
                return self.profileRemoteSummary(run)
            }
            if let error = entry["error"].string { throw self.failure(error) }
            throw self.failure("unknown")
        }
        let context = try self.expected(p["context"] ?? .null, threadID: threadID)
        guard let snapshot = self.model.activeProfile, let actionID = p["actionID"]?.string,
              let action = snapshot.profile.actions.first(where: { $0.id == actionID && $0.allowsMCP && $0.remote != nil }),
              let values = p["parameters"]?.object, values.values.allSatisfy({ $0.string != nil }), self.ledger.count < 10000 else { throw self.failure("arguments") }
        guard (try? ProfileValidation.parameters(values.mapValues { $0.string! }, action: action)) != nil else { throw self.failure("arguments") }
        self.ledger[key] = .object(["parameters": fingerprint])
        self.defaults.set(try JSONEncoder().encode(self.ledger), forKey: "mcpLocalRequests")
        let pending = Task<BridgeValue, Error> {
            let run = try await self.model.submitRemoteProfile(snapshot: snapshot, action: action, parameters: values.mapValues { $0.string! }, requestID: id, expected: context)
            guard context == run.checkout || (run.submissionUnconfirmed && context.path == run.checkout.path) else { throw self.failure("context") }
            return self.profileRemoteSummary(run)
        }
        self.admissions[id] = pending
        defer { self.admissions[id] = nil }
        do {
            let result = try await pending.value
            self.ledger[key] = .object(["parameters": fingerprint, "runID": result["id"]])
            self.defaults.set(try JSONEncoder().encode(self.ledger), forKey: "mcpLocalRequests")
            return result
        }
        catch {
            self.ledger[key] = .object(["parameters": fingerprint, "error": .string("admission")])
            self.defaults.set(try JSONEncoder().encode(self.ledger), forKey: "mcpLocalRequests")
            throw error
        }
    }

    // MARK: - Codex connection

    /// Exports a relocatable plugin definition using the current app's signed helper path.
    func exportPlugin() {
        guard !self.model.admissionsClosed, !self.connecting else { return }
        do {
            let root = try MimicPluginExporter.export(app: Bundle.main.bundleURL, readme: text("mcp.install.instructions"), description: text("mcp.plugin.description"), shortDescription: text("mcp.plugin.shortDescription"))
            if let codex = MimicPluginInstaller.findCodex() {
                let revision = try MimicPluginExporter.installationRevision(app: Bundle.main.bundleURL)
                self.connecting = true
                Task {
                    defer { self.connecting = false }
                    do {
                        try await MimicPluginInstaller.install(marketplace: root, codex: codex)
                        self.defaults.set(MimicVersion.build, forKey: "mimic.pluginBuild")
                        self.defaults.set(revision, forKey: "mimic.pluginRevision")
                        self.connectionMessage = text("mcp.installed")
                    }
                    catch { self.connectionMessage = text("mcp.exported"); NSWorkspace.shared.activateFileViewerSelecting([root.appendingPathComponent("README.md")]) }
                }
                return
            }
            self.connectionMessage = text("mcp.exported")
            NSWorkspace.shared.activateFileViewerSelecting([root.appendingPathComponent("README.md")])
        } catch { self.connectionMessage = text("mcp.error.export") }
    }
    /// Refresh only an existing connection; first-time integration remains an explicit setup action.
    func refreshInstalledPluginIfNeeded() {
        let root = self.model.supportDirectory.appendingPathComponent("CodexPlugin")
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("plugins/mimic/.mcp.json").path),
              !self.connecting, let codex = MimicPluginInstaller.findCodex() else { return }
        let revision: String
        do { revision = try MimicPluginExporter.installationRevision(app: Bundle.main.bundleURL) }
        catch { self.connectionMessage = text("mcp.error.export"); return }
        guard self.defaults.string(forKey: "mimic.pluginBuild") != MimicVersion.build ||
              self.defaults.string(forKey: "mimic.pluginRevision") != revision else { return }
        self.connecting = true
        Task {
            defer { self.connecting = false }
            do {
                _ = try MimicPluginExporter.export(app: Bundle.main.bundleURL, directory: root, readme: text("mcp.install.instructions"),
                    description: text("mcp.plugin.description"), shortDescription: text("mcp.plugin.shortDescription"))
                try await MimicPluginInstaller.install(marketplace: root, codex: codex)
                self.defaults.set(MimicVersion.build, forKey: "mimic.pluginBuild")
                self.defaults.set(revision, forKey: "mimic.pluginRevision")
                self.connectionMessage = text("update.plugin.ready")
            } catch { self.connectionMessage = text("mcp.error.export") }
        }
    }
}

extension MimicIntegration {
    func workflowID(_ value: BridgeValue?) throws -> String? {
        guard let value else { return nil }
        guard let text = value.string, let id = UUID(uuidString: text) else { throw BuildError.arguments }
        return id.uuidString
    }

    /// Discovery is advisory and belongs to this exact caller, context, scheme and test scope.
    /// Actual admission and queued execution independently repeat their checks.
    private func buildReadiness(_ p: [String: BridgeValue], threadID: String?) async throws -> BridgeValue {
        guard let operation = p["operation"]?.string.flatMap(BuildOperation.init(rawValue:)),
              case let .bool(confirmed) = p["simulatorConfirmed"] else { throw BuildError.arguments }
        let parameters = try BuildBridge.parameters(p["parameters"] ?? .null, operation: operation)
        func response(_ status: String, _ reason: String? = nil) -> BridgeValue {
            .object(["status": .string(status), "blockers": .array(reason.map { [.object(["code": .string($0)])] } ?? []),
                     "queueBusy": .bool(model.busy || model.pendingCount > 0), "context": p["context"] ?? .null])
        }
        let project: ProjectContext
        do { project = try expected(p["context"] ?? .null, threadID: threadID) }
        catch { return response("blocked", "context") }
        if let blocker = model.builds.readinessBlocker(project: project, parameters: parameters, simulatorConfirmed: confirmed) {
            return response("blocked", blocker.rawValue)
        }
        let resources = try await model.refreshBuildResources(project: project, platform: parameters.platform ?? .ios)
        _ = try expected(p["context"] ?? .null, threadID: threadID)
        if resources.blocking {
            var fields = response("blocked", "resourcesRequired").object ?? [:]
            fields["resources"] = model.buildResourceMetadata(project: project, platform: parameters.platform ?? .ios, state: resources, includeAgentRecovery: true)
            return .object(fields)
        }
        let preparation = await model.preparationState(project: project, platform: parameters.platform ?? .ios)
        if preparation["blocking"] == .bool(true) { return response("blocked", "preparationRequired") }
        let developer: String
        do { developer = try await model.builds.inspectReadiness(project: project) }
        catch { return response("blocked", (error as? BuildError)?.rawValue ?? "context") }
        do { _ = try expected(p["context"] ?? .null, threadID: threadID) }
        catch { return response("blocked", "context") }
        guard let queryValue = p["configurationQueryID"] else { return response("discoveryRequired") }
        guard let id = queryValue.string.flatMap(UUID.init(uuidString:)) else { throw BuildError.arguments }
        guard let query = catalogueQueries[id], query.thread == threadID else { return response("discoveryRequired") }
        guard query.context == p["context"], query.scheme == parameters.scheme,
              !operation.usesTestPlan || query.includeTestPlans else { return response("discoveryRequired") }
        do {
            guard developer == query.pinned.developerDirectory else { return response("blocked", "context") }
            _ = try expected(p["context"] ?? .null, threadID: threadID)
        } catch { return response("blocked", "context") }
        guard let result = query.result else { return response("pending") }
        switch result {
        case let .failure(error): return response("blocked", error.rawValue)
        case let .success(catalogue):
            if parameters.backend == .cli {
                do { try catalogue.validate(parameters) }
                catch { return response("blocked", (error as? BuildError)?.rawValue ?? "configuration") }
            }
        }
        // The caller's context may have changed while resolving Xcode.
        if let blocker = model.builds.readinessBlocker(project: project, parameters: parameters, simulatorConfirmed: confirmed) {
            return response("blocked", blocker.rawValue)
        }
        return response("ready")
    }

    /// Keeps the legacy successful payload stable for both asynchronous and synchronous clients.
    private func catalogueProgressPayload(_ progress: BuildCatalogueProgress) -> BridgeValue {
        .object(["phase": .string(progress.phase.rawValue), "completed": .number(Double(progress.completed)), "total": .number(Double(progress.total)), "startedAt": .string(progress.startedAt.formatted(.iso8601))])
    }
    private func cataloguePayload(_ catalogue: BuildCatalogue, context: BridgeValue, project: ProjectContext) throws -> BridgeValue {
        .object(["context": context, "cli": try BridgeValue.encode(catalogue), "backends": .array([.string("cli")] + (model.builds.xcode.project == project ? [.string("xcodeMCP")] : [])), "xcode": .object(["version": .string(model.builds.xcode.version), "workspaces": .object(model.builds.xcode.windows.mapValues(BridgeValue.string)), "settings": .string(text("build.xcode.settings")), "liveLog": .bool(false), "canCancel": .bool(false)])])
    }

    /// Raw log access is private to MimicCLI; these methods are deliberately absent from MCP tools/list.
    func buildRequest(_ request: MimicBridgeRequest) async throws -> BridgeValue {
        let threadID = request.threadID
        let p = request.parameters
        let method = request.method.replacingOccurrences(of: "cli_", with: "")
        let keys: Set<String>
        switch method {
        case "get_build_configuration": keys = ["context", "scheme"]
        case "start_build_configuration": keys = ["context", "scheme", "includeTestPlans"]
        case "get_build_configuration_state": keys = ["queryID"]
        case "build_project", "build_for_testing", "run_selected_tests": keys = ["context", "requestID", "parameters", "simulatorConfirmed", "workflowID", "enqueue"]
        case "get_build_activity", "cancel_build_activity", "get_build_diagnostic", "get_build_result": keys = ["activityID"]
        case "wait_build_activity": keys = ["activityID", "afterRevision", "timeoutMs"]
        case "get_build_readiness": keys = ["context", "operation", "parameters", "configurationQueryID", "simulatorConfirmed"]
        case "get_build_log": keys = ["activityID", "cursor"]
        default: throw BuildError.arguments
        }
        let optional: Set<String> = method == "wait_build_activity" ? ["afterRevision", "timeoutMs"] : method == "get_build_readiness" ? ["configurationQueryID"] : ["build_project", "build_for_testing", "run_selected_tests"].contains(method) ? ["workflowID", "enqueue"] : []
        guard Set(p.keys).isSubset(of: keys), keys.subtracting(optional).isSubset(of: Set(p.keys)) else { throw BuildError.arguments }
        switch method {
        case "get_build_configuration", "start_build_configuration":
            let context = p["context"] ?? .null
            let project = try self.expected(context, threadID: threadID)
            guard model.projects.contains(project), let scheme = p["scheme"]?.string, scheme.utf8.count <= 1024,
                  !scheme.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw BuildError.arguments }
            let tests: Bool
            if method == "start_build_configuration" {
                guard case let .bool(value) = p["includeTestPlans"] else { throw BuildError.arguments }; tests = value
            } else { tests = false }
            let pinned = try await pinBuildProject(project)
            _ = try self.expected(context, threadID: threadID)
            if method == "get_build_configuration" {
                let catalogue = try await self.discovery.catalogue(project: pinned, scheme: scheme, includeTestPlans: tests, profileID: context["profileID"].string, profileRevision: context["profileRevision"].string, useCache: true)
                guard try await pinBuildProject(project) == pinned else { throw BuildError.context }
                _ = try self.expected(context, threadID: threadID)
                return try cataloguePayload(catalogue, context: context, project: project)
            }
            // Bounded handles belong to this chat and full profile context; polling never waits for xcodebuild.
            if catalogueQueries.count >= 64 { catalogueQueries = catalogueQueries.filter { if case .none = $0.value.result { return true }; return false } }
            guard catalogueQueries.count < 64 else { throw BuildError.capacity }
            let id = UUID()
            let query = CatalogueQuery(context: context, project: project, pinned: pinned, thread: threadID, scheme: scheme, includeTestPlans: tests)
            catalogueQueries[id] = query
            Task {
                let result: Result<BuildCatalogue, BuildError>
                do { result = .success(try await self.discovery.catalogue(project: pinned, scheme: scheme, includeTestPlans: tests, profileID: context["profileID"].string, profileRevision: context["profileRevision"].string, useCache: true)) }
                catch { result = .failure(error as? BuildError ?? .catalogueProcess) }
                self.catalogueQueries[id]?.result = result
            }
            return .object(["queryID": .string(id.uuidString), "status": .string("pending"), "progress": catalogueProgressPayload(BuildCatalogueProgress(startedAt: query.startedAt))])
        case "get_build_configuration_state":
            guard let id = p["queryID"]?.string.flatMap(UUID.init(uuidString:)), let query = catalogueQueries[id], query.thread == threadID else { throw BuildError.notFound }
            _ = try expected(query.context, threadID: threadID)
            var payload: [String: BridgeValue] = ["queryID": .string(id.uuidString), "status": .string("pending")]
            let progress = await discovery.progress(project: query.pinned, scheme: query.scheme, includeTestPlans: query.includeTestPlans, profileID: query.context["profileID"].string, profileRevision: query.context["profileRevision"].string)
            _ = try expected(query.context, threadID: threadID)
            guard let latest = catalogueQueries[id] else { throw BuildError.notFound }
            payload["progress"] = catalogueProgressPayload(progress ?? BuildCatalogueProgress(startedAt: query.startedAt))
            if let result = latest.result {
                // Pending polls observe only shared state; exposing a completed result revalidates system Xcode.
                guard try await pinBuildProject(query.project) == query.pinned else { throw BuildError.context }
                _ = try expected(query.context, threadID: threadID)
                guard catalogueQueries[id] != nil else { throw BuildError.notFound }
                switch result {
                case let .success(catalogue): payload["status"] = .string("ready"); payload["result"] = try cataloguePayload(catalogue, context: query.context, project: query.project)
                case let .failure(error): payload["status"] = .string("failed"); payload["errorCode"] = .string(error.rawValue); payload["message"] = .string(text("build.error." + error.rawValue))
                }
            }
            return .object(payload)
        case "get_build_readiness": return try await buildReadiness(p, threadID: threadID)
        case "build_project", "build_for_testing", "run_selected_tests":
            guard p["enqueue"] == nil || p["enqueue"] == .bool(true) || p["enqueue"] == .bool(false) else { throw WorkflowFieldError("invalidBoolean", field: "enqueue") }
            guard let id = p["requestID"]?.string.flatMap(UUID.init(uuidString:)), case let .bool(confirmed) = p["simulatorConfirmed"] else { throw BuildError.arguments }
            let context = p["context"] ?? .null
            let project = try self.expected(context, threadID: threadID)
            let parameters = try BuildBridge.parameters(p["parameters"] ?? .null, operation: method == "build_project" ? .build : method == "build_for_testing" ? .buildForTesting : .test)
            let workflow = try workflowID(p["workflowID"])
            let authorize = buildAdmissionAuthorization(context, project: project, thread: threadID, workflow: workflow, mappedBuild: parameters)
            let record = try await model.builds.submit(id: id, project: project, parameters: parameters, source: request.method.hasPrefix("cli_") ? "Terminal" : request.clientName == "Claude Code" ? "Claude Code" : request.clientName == "MCP" ? "MCP" : "Codex", simulatorConfirmed: confirmed, workflowID: workflow, owner: threadID ?? (request.clientName == "Terminal" ? "terminal" : "desktop"), enqueue: p["enqueue"] == .bool(true), authorize: authorize)
            return BuildBridge.metadata(model.builds.presentation(record))
        default:
            guard let id = p["activityID"]?.string.flatMap(UUID.init(uuidString:)) else { throw BuildError.notFound }
            let cached = model.builds.activity(id)
            if let cached, !canAccess(cached.project, threadID: threadID) { throw BuildError.notFound }
            if method == "wait_build_activity" {
                guard p["afterRevision"] == nil || p["afterRevision"]?.integer != nil,
                      p["timeoutMs"] == nil || p["timeoutMs"]?.integer != nil else { throw BuildError.arguments }
                let result = try await model.builds.waitForActivity(id, afterRevision: p["afterRevision"]?.integer, timeoutMs: p["timeoutMs"]?.integer ?? 25_000)
                guard canAccess(result.activity.project, threadID: threadID) else { throw BuildError.notFound }
                return .object(["activity": BuildBridge.summary(model.builds.presentation(result.activity)), "timedOut": .bool(result.timedOut)])
            }
            let observation = method == "get_build_result" || method == "get_build_activity"
            let selected = observation ? try await model.builds.observedActivity(id) : cached
            guard let record = selected, canAccess(record.project, threadID: threadID) else { throw BuildError.notFound }
            if method == "get_build_result" {
                let snapshot = try await model.builds.result(record)
                guard canAccess(record.project, threadID: threadID) else { throw BuildError.context }
                let freshness: String
                if let recorded = record.sourceProvenance?.finished,
                   let revision = try? await sourceObservations.observe(path: record.project.path, exclusions: record.sourceExclusions ?? []) {
                    freshness = revision == recorded ? "current" : "stale"
                } else { freshness = "unknown" }
                try Task.checkCancellation()
                guard let current = model.builds.activity(id), canAccess(current.project, threadID: threadID),
                      current.stateRevision == record.stateRevision, current.status == record.status else { throw BuildError.context }
                var result = try model.builds.resultForDelivery(snapshot, activity: current)
                result.sourceFreshness = freshness
                let verification = result.verification?.compactMetadata ?? .null
                // Executions and diagnostics have their own bounded tools. Omit them before encoding this summary.
                result.diagnosticText = ""; result.executions = nil; result.verification = nil
                var payload = try BridgeValue.encode(result).object ?? [:]
                payload["diagnosticText"] = nil
                payload["verification"] = verification
                payload["activity"] = BuildBridge.summary(model.builds.presentation(current))
                return .object(payload)
            }
            if method == "cancel_build_activity" {
                let alreadyCancelled = record.status == .cancelled && record.cancellationOutcome == "cancelledBeforeStart"
                guard record.canCancel || alreadyCancelled else { throw BuildError.unsupported }
                if !alreadyCancelled { model.builds.cancel(id) }
                if record.status == .queued || alreadyCancelled { try await model.builds.flushHistory() }
                guard let current = model.builds.activity(id), canAccess(current.project, threadID: threadID) else { throw BuildError.notFound }
                return BuildBridge.metadata(current)
            }
            if method == "get_build_diagnostic" {
                let diagnostic = try await model.builds.diagnosticPayload(id)
                guard let current = model.builds.activity(id), canAccess(current.project, threadID: threadID),
                      current.diagnosticAvailable, current.stateRevision == record.stateRevision else { throw BuildError.context }
                return .object(["task": BuildBridge.summary(current), "analysisPrompt": .string(diagnostic.prompt), "truncated": .bool(current.truncated || diagnostic.truncated)])
            }
            if method == "get_build_log" {
                guard let cursor = p["cursor"]?.integer else { throw BuildError.arguments }
                let slice = try model.builds.readLog(id, after: cursor)
                return .object(["text": .string(slice.text), "nextCursor": .number(Double(slice.nextCursor)), "gap": .bool(slice.gap), "activity": BuildBridge.metadata(model.builds.presentation(record))])
            }
            return BuildBridge.metadata(model.builds.presentation(record))
        }
    }
}

// MARK: - Simulator facade

extension MimicIntegration {
    /// Every payload is validated natively. Observations stay private until the caller explicitly asks for them.
    func simulatorRequest(_ request: MimicBridgeRequest) async throws -> BridgeValue {
        if request.method == "simulator_ui_observe", let operation = request.parameters["operation"]?.string, SimulatorBridge.viewerTools.contains(operation) {
            var parameters = request.parameters; parameters["operation"] = nil
            return try await simulatorViewerRequest(.init(method: operation, parameters: parameters, id: request.id, threadID: request.threadID, helperIdentity: request.helperIdentity))
        }
        if SimulatorBridge.viewerTools.contains(request.method) { return try await simulatorViewerRequest(request) }
        let threadID = request.threadID
        let method = request.method == "simulator_ui_action" ? "perform_simulator_action" : request.method
        let p = request.parameters, owner = model.simulatorScreen
        let keys: Set<String>
        switch method {
        case "get_simulator_configuration": keys = ["context"]
        case "start_simulator_session": keys = ["context", "requestID", "deviceID"]
        case "perform_simulator_action": keys = ["context", "requestID", "sessionID", "revision", "action"]
        case "install_simulator_app", "close_simulator_session", "refresh_simulator_screen": keys = ["context", "requestID", "sessionID"]
        case "observe_simulator", "simulator_ui_observe", "simulator_ui_heartbeat": keys = ["sessionID"]
        case "get_simulator_activity", "simulator_ui_release_unknown": keys = ["activityID"]
        default: throw AppleSimulatorError.arguments
        }
        guard Set(p.keys) == keys else { throw AppleSimulatorError.arguments }
        if method == "get_simulator_configuration" {
            let project = try expected(p["context"] ?? .null, threadID: threadID)
            var result = try await owner.configuration(project: project).object ?? [:]
            // Discovery is asynchronous; reject a changed binding/profile before exposing choices.
            _ = try expected(p["context"] ?? .null, threadID: threadID)
            result["context"] = Self.context(project, profile: model.activeProfile)
            if result["availability"] == .string("requiresNativeAccess") { result["nextStep"] = .object(["code": .string("nativeAccessRequired"), "kind": .string("humanAction"), "surface": .string("codexPanel"), "action": .string("selectWorkspaceInPanel"), "humanDialog": result["humanDialog"] ?? .bool(false), "instructions": .string(text("simulator.access.instructions"))]) }
            return .object(result)
        }
        if method == "get_simulator_activity" || method == "simulator_ui_release_unknown" {
            await owner.prepareViewerMetadata(for: project(threadID))
            guard let id = p["activityID"]?.string.flatMap(UUID.init(uuidString:)), let record = owner.activity(id), (request.method == "simulator_ui_release_unknown" || record.deviceOnly == true || canAccess(record.project, threadID: threadID)) else { throw BuildError.notFound }
            if method == "simulator_ui_release_unknown" { try await owner.releaseUnknown(id) }
            return .object(["activity": owner.activity(id)?.metadata ?? record.metadata, "state": owner.viewerMetadata(thread: threadID, project: project(threadID))])
        }
        if ["observe_simulator", "simulator_ui_observe", "simulator_ui_heartbeat"].contains(method) {
            guard let id = p["sessionID"]?.string.flatMap(UUID.init(uuidString:)) else { throw AppleSimulatorError.arguments }
            guard owner.sessionAllowed(id, thread: threadID, project: project(threadID)) else { throw BuildError.context }
            if method == "simulator_ui_heartbeat" { try owner.heartbeat(id); return owner.metadata }
            let observation = try owner.observation(sessionID: id)
            if method == "observe_simulator" { try recordSimulatorObservation(session: id, observation: observation) }
            return observation
        }
        let project = try self.expected(p["context"] ?? .null, threadID: threadID)
        guard let requestID = p["requestID"]?.string.flatMap(UUID.init(uuidString:)) else { throw AppleSimulatorError.arguments }
        if method == "start_simulator_session" {
            guard let device = p["deviceID"]?.string.flatMap(UUID.init(uuidString:)) else { throw AppleSimulatorError.arguments }
            if owner.activity(requestID) == nil,
               owner.agentViewerSessions(thread: threadID, project: project).contains(where: { $0["deviceID"].string == device.uuidString }) {
                throw AppleSimulatorError.occupied
            }
            return try await owner.submit(id: requestID, kind: .start, project: project, device: device).metadata
        }
        guard let sessionID = p["sessionID"]?.string.flatMap(UUID.init(uuidString:)) else { throw AppleSimulatorError.arguments }
        let previous = owner.activity(requestID)
        if let previous {
            guard previous.project == project, previous.sessionID == sessionID else { throw BuildError.duplicate }
        } else {
            guard owner.sessionAllowed(sessionID, thread: threadID, project: project) else { throw BuildError.context }
        }
        let device = previous?.deviceID ?? owner.sessionOwner(sessionID)?.descriptor?.deviceID
        guard let device else { throw AppleSimulatorError.noSession }
        let kind: SimulatorActivity.Kind = method == "install_simulator_app" ? .install : method == "perform_simulator_action" ? .action : method == "refresh_simulator_screen" ? .refresh : .close
        if request.method == "simulator_ui_action", previous == nil, model.busy || owner.records.contains(where: { $0.status.isPending }) { throw AppleSimulatorError.occupied }
        let action = kind == .action ? try SimulatorBridge.action(p["action"] ?? .null) : nil
        let revision = kind == .action ? p["revision"]?.integer.flatMap { $0 > 0 ? UInt64($0) : nil } : nil
        if kind == .action, revision == nil { throw AppleSimulatorError.arguments }
        return try await owner.submit(id: requestID, kind: kind, project: project, device: device, sessionID: sessionID, action: action, revision: revision).metadata
    }
}


// MARK: - App-only viewer protocol v3

extension MimicIntegration {
    /// Host-provided thread identity binds each viewer; callers cannot name another chat.
    private func simulatorViewerRequest(_ request: MimicBridgeRequest) async throws -> BridgeValue {
        let owner = model.simulatorScreen, p = request.parameters, thread = request.threadID ?? ""
        if let helper = request.helperIdentity, helper.toolSchemaRevision != AgentWorkflow.schemaRevision,
           ["simulator_ui_attach", "simulator_ui_viewer_action", "simulator_ui_input", "simulator_ui_input_event", "simulator_ui_authorize", "simulator_ui_select_device"].contains(request.method) {
            throw failure("incompatibleToolSchema")
        }
        let keys: Set<String>
        switch request.method {
        case "simulator_ui_authorize", "simulator_ui_devices", "simulator_ui_cancel_authorize": keys = ["context"]
        case "simulator_ui_select_device": keys = ["context", "deviceID"]
        case "simulator_ui_viewer_action": keys = ["viewerID", "requestID", "revision", "action"]
        case "simulator_ui_attach": keys = ["context", "viewerID", "deviceID", "requestID"]
        case "simulator_ui_detach", "simulator_ui_video", "simulator_ui_video_stop", "simulator_ui_masks", "simulator_ui_input", "simulator_ui_input_cancel": keys = ["viewerID"]
        case "simulator_ui_viewer_heartbeat": keys = ["viewerID", "visible"]
        case "simulator_ui_frame": keys = ["viewerID", "refresh"]
        case "simulator_ui_video_size": keys = ["viewerID", "width", "height"]
        case "simulator_ui_input_event": keys = ["viewerID", "event"]
        case "simulator_ui_video_poll": keys = p["token"] == nil ? ["viewerID", "after"] : ["viewerID", "after", "token"]
        default: throw AppleSimulatorError.arguments
        }
        guard Set(p.keys) == keys else { throw AppleSimulatorError.arguments }
        if ["simulator_ui_authorize", "simulator_ui_devices", "simulator_ui_cancel_authorize", "simulator_ui_select_device"].contains(request.method) {
            let project = p["context"] == .null && self.project(request.threadID) == nil ? nil : try expected(p["context"] ?? .null, threadID: request.threadID)
            if request.method == "simulator_ui_authorize" { try await owner.chooseAccess(project: project, isCurrent: { [weak self] in self?.project(request.threadID) == project }) }
            if request.method == "simulator_ui_cancel_authorize" { try await owner.cancelAccess(project: project) }
            if request.method == "simulator_ui_select_device" {
                guard let device = p["deviceID"]?.string.flatMap(UUID.init(uuidString:)) else { throw AppleSimulatorError.arguments }
                try await owner.selectViewerDevice(device, project: project, isCurrent: { [weak self] in self?.project(request.threadID) == project })
            }
            let result = try await owner.configuration(project: project)
            guard self.project(request.threadID) == project else { throw BuildError.context }
            return SimulatorBridge.viewerConfiguration(result)
        }
        guard let viewer = p["viewerID"]?.string.flatMap(UUID.init(uuidString:)) else { throw AppleSimulatorError.arguments }
        switch request.method {
        case "simulator_ui_attach":
            let project = p["context"] == .null && self.project(request.threadID) == nil ? nil : try expected(p["context"] ?? .null, threadID: request.threadID)
            guard let device = p["deviceID"]?.string.flatMap(UUID.init(uuidString:)), let requestID = p["requestID"]?.string.flatMap(UUID.init(uuidString:)) else { throw AppleSimulatorError.arguments }
            return try await owner.attachViewer(viewer, thread: thread, project: project, device: device, request: requestID, isCurrent: { [weak self] in self?.project(request.threadID) == project })
        case "simulator_ui_viewer_action":
            guard let request = p["requestID"]?.string.flatMap(UUID.init(uuidString:)), let revision = p["revision"]?.integer, revision > 0 else { throw AppleSimulatorError.occupied }
            let allowsAdmission = !model.busy && !owner.records.contains(where: { $0.status.isPending })
            return try owner.viewerAction(viewer, thread: thread, request: request, action: SimulatorBridge.action(p["action"] ?? .null), revision: UInt64(revision), allowsAdmission: allowsAdmission)
        case "simulator_ui_detach": owner.detachViewer(viewer, thread: thread); return .null
        case "simulator_ui_viewer_heartbeat":
            guard case let .bool(visible) = p["visible"] else { throw AppleSimulatorError.arguments }
            return try owner.viewerHeartbeat(viewer, thread: thread, visible: visible)
        case "simulator_ui_input": return try await owner.inputAccess(viewer, thread: thread)
        case "simulator_ui_input_event": return try await owner.inputEvent(viewer, thread: thread, event: SimulatorTouchEvent(p["event"] ?? .null))
        case "simulator_ui_input_cancel": try await owner.cancelInput(viewer, thread: thread); return .null
        case "simulator_ui_video": return try await owner.videoAccess(viewer, thread: thread)
        case "simulator_ui_masks": return try await owner.viewerMasks(viewer, thread: thread)
        case "simulator_ui_video_stop": owner.stopVideo(viewer, thread: thread); return .null
        case "simulator_ui_video_size":
            guard let width = p["width"]?.integer, let height = p["height"]?.integer else { throw AppleSimulatorError.arguments }
            try owner.videoSize(viewer, thread: thread, width: width, height: height); return .null
        case "simulator_ui_video_poll":
            guard let after = p["after"]?.integer, after >= 0 else { throw AppleSimulatorError.arguments }
            if let token = p["token"], token.string == nil { throw AppleSimulatorError.arguments }
            return try owner.videoPoll(viewer, thread: thread, after: UInt64(after), token: p["token"]?.string)
        default:
            guard case let .bool(refresh) = p["refresh"] else { throw AppleSimulatorError.arguments }
            return try await owner.viewerObservation(viewer, thread: thread, refresh: refresh)
        }
    }
}
