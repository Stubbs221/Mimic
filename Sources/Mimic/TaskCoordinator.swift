//
//  TaskCoordinator.swift
//  Mimic
//
//  Created by Василий Маслов on 01.10.2026.
import AppKit
import Combine
import Foundation
import MimicCore
import UniformTypeIdentifiers

func text(_ key: String) -> String { NSLocalizedString(key, bundle: MimicResources.bundle, comment: "") }

/// A rejected click and a disabled row describe the same admission decision.
enum BranchSwitchBlocker: String, Error, CaseIterable {
    case update, shutdown, tasks, builds, simulator, git, checking, unavailable
    var message: String { text("branch.blocker." + self.rawValue) }
}

/// The single owner of queued jobs and PTY sessions; view lifetime never controls execution.
@MainActor
final class TaskCoordinator: ObservableObject {
    let work = WorkCoordinator()
    let serviceTools: ServiceToolCoordinator
    let serviceSettingsChanges = PassthroughSubject<Void, Never>()
    func verifyServiceProfile(_ snapshot: ProfileSnapshot) throws { try profileStore.verify(snapshot) }
    func serviceSettingsSelection(checkout: String, panelID: String) -> [String] { defaults.stringArray(forKey: "customPanel.target." + checkout + ":" + panelID) ?? [] }
    let systemOptions: MimicSystemOptions
    let frameDiagnostics: FrameDiagnosticsSettings
    let appearance: PanelAppearanceStore
    let codexAppearance: CodexPanelAppearanceStore
    private var appearanceContinuity: NativeAppearanceContinuity?
    @Published
    var projects: [ProjectContext] = []
    @Published var activeProfile: ProfileSnapshot?
    @Published private(set) var importingProfile = false
    @Published private(set) var profileImportFailed = false
    private var choosingProfileArchive = false
    @Published var profileProgress: [UUID: String] = [:]
    @Published var awaitingInput: Set<UUID> = []
    private var inputPromptDetectors: [UUID: TerminalInputPromptDetector] = [:]
    @Published var profilePreviews: [String: ProfilePreview] = [:]
    @Published var buildResourceStates: [String: BuildResourceState] = [:]
    @Published var resourceRecoveryAdmissions: Set<String> = []
    var resourceRecoveryRequests: [UUID: (identity: String, agent: BuildResourceRecovery?, task: Task<UUID, Error>)] = [:]
    private let profileStore: ProfileStore
    private var sanitizedLogPending: [UUID: Data] = [:]
    private var sanitizedLogDropping: Set<UUID> = []
    private var pipelineCommands: [UUID: [CommandSpec]] = [:]
    @Published
    var selectedProjectPath = "" {
        didSet { if oldValue != self.selectedProjectPath { self.resetTaskHistory(); self.simulatorPageIndex = 0; self.synchronizeSimulatorContext() } }
    }
    @Published
    var records: [TaskRecord] = []
    @Published
    var selectedTaskID: UUID?
    /// Transient UI state is independent of execution and persisted history.
    @Published
    var expandedAnalysisIDs: Set<UUID> = []
    @Published
    private(set) var analysisFocusRequest = UUID()
    private(set) var analysisEditorFocusTaskID: UUID?
    @Published
    var diagnostic = ""
    @Published
    var message = ""
    let panelNotices = PanelNoticeCenter()
    var panelNoticeSubscriptions = Set<AnyCancellable>()
    @Published
    var bootstrapOptions = BootstrapOptions.standard()
    @Published
    var unreadFailure = false
    @Published
    var launchState = LaunchPreparationState.idle
    @Published
    private(set) var requestingBootstrap = false
    @Published
    var bootstrapProgress = BootstrapProgress()
    private(set) var bootstrapProgressID: UUID?
    @Published
    private(set) var quickBootstrapActivity: QuickBootstrapActivity?
    @Published private(set) var mintRecoveryRequest: TaskRecord?
    /// The same environment is used for admission, installation and the resumed Bootstrap.
    var bootstrapEnvironment: @Sendable (ProjectContext) -> [String: String] = { EnvironmentInspector.environment(project: $0) }
    @Published
    var expandedSection: PanelSection? {
        didSet {
            if self.expandedSection == .tasks, oldValue != .tasks { self.resetTaskHistory() }
            if self.expandedSection == .simulators, oldValue != .simulators { self.simulatorPageIndex = 0 }
        }
    }
    @Published
    private(set) var panelPage = PanelPage.home
    @Published
    private(set) var settingsGroup: SettingsGroup? = .application
    @Published
    var settingsDiagnosticsExpanded = false
    let settingsScroll = MimicPanelScroll()
    let motionSettings = MimicMotionSettings()
    private(set) var navigationSource = MimicMotionSource.automatic
    let panelScroll = MimicPanelScroll()
    lazy var ciRepair = CIRepairCoordinator(root: self.builds.artifactRoot)
    let branchSwitch: BranchSwitchCoordinator
    let toolsPreferences: ToolsPreferencesModel
    @Published private(set) var macroPreview: MacroPreviewModel?
    @Published private var macroPilotLibrary: MacroPreviewModel.Library?
    private var macroPilotsByCheckout: [String: MacroPreviewModel] = [:]
    private var macroPilotOwnerID: String?
    private static let macroPilotPreference = "macroPilot.profileID"
    @Published var selectedProjectTool: ProjectTool?
    @Published var toolAdmissions: Set<String> = []
    @Published private(set) var cleanupAdmission: TaskRecord?
    @Published private(set) var cleanupAdmissionResult: TaskRecord?
    @Published private(set) var cleanupProgress: [UUID: CleanupProgress] = [:]
    let panelLayout: PanelLayoutController
    var scrollSource: MimicMotionSource { panelScroll.source }
    @Published
    var branchSearch = ""
    let simulatorPanel = SimulatorPanelState()
    var simulatorSearch: String {
        get { simulatorPanel.search }
        set { simulatorPanel.search = newValue }
    }
    var simulatorFilter: SimulatorFilter {
        get { simulatorPanel.filter }
        set { simulatorPanel.filter = newValue }
    }
    private(set) var simulatorPageIndex: Int {
        get { simulatorPanel.pageIndex }
        set { simulatorPanel.pageIndex = newValue }
    }
    @Published private(set) var simulatorAdmissions: [UUID: SimulatorPanelOperation] = [:]
    @Published private(set) var simulatorOpening: [UUID: UUID] = [:]
    @Published private(set) var simulatorFailures: [UUID: SimulatorPanelFailure] = [:]
    @Published
    var taskSearch = "" {
        didSet { if oldValue != self.taskSearch { self.resetTaskHistory() } }
    }
    @Published
    var taskFilter = TaskHistoryFilter.all {
        didSet { if oldValue != self.taskFilter { self.resetTaskHistory() } }
    }
    /// One shared window for local tasks and builds; never persisted with execution history.
    @Published private(set) var taskHistoryLimit = 2
    var panelScrollRequest: UUID { panelScroll.request }
    var panelScrollTarget: String { panelScroll.target }
    @Published
    private(set) var terminalFocusRequest = UUID()
    private(set) var terminalFocusTaskID: UUID?
    @Published
    private(set) var switchingBranch = false
    @Published
    var localBranches: [LocalBranch] = []
    @Published
    var loadingBranches = false
    @Published private(set) var loadingOriginBranches = false
    @Published private(set) var originBranchesUnavailable = false
    @Published
    var branchError = ""
    @Published
    private(set) var hasGitOperation = false
    @Published
    var readiness: [MimicAction: [String]] = [:]
    @Published
    var checking = false
    @Published
    var gitSummary: GitSummary?
    var simulators: [SimulatorDevice] {
        get { simulatorPanel.presentation.devices }
        set { simulatorPanel.apply(devices: newValue, usage: simulatorUsage, developer: simulatorDeveloper) }
    }
    var loadingSimulators: Bool {
        get { simulatorPanel.loading }
        set { if simulatorPanel.loading != newValue { simulatorPanel.loading = newValue } }
    }
    var simulatorError: String {
        get { simulatorPanel.error }
        set {
            simulatorPanel.error = newValue
            self.panelCondition("simulator.catalogue", "panel.notice.simulatorCatalogue", newValue, project: self.project)
        }
    }
    private(set) var simulatorDeveloper: String {
        get { simulatorPanel.presentation.developer }
        set { simulatorPanel.apply(devices: simulators, usage: simulatorUsage, developer: newValue) }
    }
    private(set) var simulatorUsage: SimulatorUsage {
        get { simulatorPanel.presentation.usage }
        set { simulatorPanel.apply(devices: simulators, usage: newValue, developer: simulatorDeveloper) }
    }
    @Published
    private(set) var selectedSimulatorIDs: [String: String] = [:]
    @Published
    var generatorKind: GeneratorKind = .ui {
        didSet {
            guard oldValue != generatorKind else { return }
            generatorDraftNames[oldValue] = generatorName
            generatorName = generatorDraftNames[generatorKind] ?? ""
            invalidateGeneration()
        }
    }
    private var generatorDraftNames: [GeneratorKind: String] = [:]
    @Published
    var generatorName = "" { didSet { if oldValue != self.generatorName { self.invalidateGeneration() } } }
    @Published
    var generationPlan: GenerationPlan?
    @Published
    var generationError = ""
    @Published
    var planningGeneration = false
    private var generationRevision = UUID()
    private var generationPreviewID: UUID?
    private var previewProjectPath: String?
    private var readinessRevision = UUID()
    private var projectRevision = UUID()
    private var simulatorRevision = UUID()
    private var simulatorContextProject: ProjectContext?
    private var simulatorRefreshTask: Task<Void, Never>?
    private var simulatorRefreshRequested = false
    private var simulatorBuildDestination: (project: ProjectContext, developer: String?, deviceID: UUID)?
    private var simulatorOpenRequests: [UUID: SimulatorPanelOperation] = [:]
    private var simulatorUIRequests: [UUID: SimulatorPanelOperation] = [:]
    private var simulatorDismissedFailures: Set<UUID> = []
    private let simulatorServices: SimulatorPanelServices
    private let inspectBootstrapAdmission: @Sendable (ProjectContext, BootstrapOptions) async -> BootstrapAdmissionResult
    private let inspectProject: @Sendable (ProjectContext) async -> (ProjectContext?, [String], GitSummary?)
    private let launchPreparation: LaunchPreparation
    private let taskHostURL: URL
    let profileRemote: ProfileRemoteCoordinator
    let builds: BuildCoordinator
    let simulatorScreen: SimulatorCoordinator
    var macroSimulatorDevice: UUID?
    var agentChangeSnapshots: [UUID: GitActivitySnapshot] = [:]
    var preparationInputs: [UUID: String] = [:]
    var preparationToolchains: [UUID: String] = [:]
    private(set) var agentMetadataPending: Set<UUID> = []
    var identifyPreparationToolchain: (String) async -> String? = { developer in await Task.detached { PreparationToolchain.identify(developer: developer) }.value }
    var preparationReceipts: [String: PreparationReceipt] = [:]
    var preparationChecks: [PreparationCheckScope: Task<PreparationCheckEvidence?, Never>] = [:]
    var preparationToolchainChecks: [String: Task<String?, Never>] = [:]
    private let history: HistoryStore
    private let historyPersistence: TaskHistoryPersistence
    private var historyLaunchWaiter: Task<Void, Never>?
    private var historyExitWaiter: Task<Void, Never>?
    private var exitDelivered = false
    private let defaults: UserDefaults
    let branchService: any GitBranchService
    private let usageStore: any SimulatorUsageStore
    private let checkoutGate = CheckoutMutationGate()
    private var branchRevision = UUID()
    private var branchListRevision = UUID()
    private var branchListTask: Task<Void, Never>?
    private var branchHistoryRecovery: Task<Void, Never>?
    let ciSettings: CISettingsModel
    let jenkinsSettings: JenkinsSettings
    let ciLaunchPreferences: CILaunchPreferences
    lazy var ciLaunch = makeCILaunch()
    lazy var ciActionLaunch = Dictionary(uniqueKeysWithValues: [RemoteCIKind.uiTests, .qualityGates, .beta].map { ($0, makeCILaunch(for: $0)) })

    private func makeCILaunch(for kind: RemoteCIKind? = nil) -> CILaunchModel {
        CILaunchModel(preferences: self.ciLaunchPreferences, settings: self.jenkinsSettings, gitlabSettings: self.ciSettings, coordinator: self.profileRemote, snapshot: { [weak self] in self?.activeProfile },
        submitProfile: { [weak self] snapshot, action, parameters, requestID, contract, project in
            guard let self else { throw ProfileError.revision }
            return try await self.submitRemoteProfile(snapshot: snapshot, action: action, parameters: parameters, requestID: requestID, reviewed: contract, expected: project)
        }, client: self.jenkinsSettings.authenticatedClient, gitlab: self.ciSettings.authenticatedClient,
        project: { [weak self] in self?.project }, validate: { [weak self] project in
            guard let self, self.project == project, !self.switchingBranch, !self.admissionsClosed else { throw CIError.invalidConfiguration }
            let checked = try await Task.detached { try EnvironmentInspector.project(path: project.path, developerDirectory: project.developerDirectory, appleTarget: project.appleTarget) }.value
            guard checked == project, self.project == project else { throw CIError.invalidConfiguration }
        }, standaloneKind: kind)
    }

    private func resetCILaunchContext() {
        self.ciLaunch.contextChanged()
        for launch in self.ciActionLaunch.values { launch.contextChanged() }
    }
    let remoteTests: RemoteTestCoordinator
    @Published var integration: MimicIntegration?
    let ciFallback: CIState
    let ciMonitor: CIActivityMonitor
    var ci: CIState { self.ciMonitor.desktopState ?? self.ciFallback }
    @Published private(set) var ciInspection: CICompactSummary?
    var ciPresentedState: CIState { self.ciInspection.flatMap { self.ciMonitor.state(for: $0) } ?? self.ci }
    @Published private(set) var panelVisible = false
    let analysis: AnalysisCoordinator
    let aiSettings: AISettingsModel
    let appIconSettings: AppIconSettings
    let aiUsage: AIUsageCoordinator
    private let diagnostics = DiagnosticMemory()
    private var session: PTYSession?
    private var log: BoundedLog?
    private var buffers: [UUID: Data] = [:]
    private var truncatedBuffers: Set<UUID> = []
    private var simulatorLaunchDevelopers: [UUID: String] = [:]
    private var terminalSubscribers: [UUID: (UUID, Data) -> Void] = [:]
    private var bootstrapTerminals: [UUID: BootstrapTerminalSession] = [:]
    /// Independent views and encrypted channels receive the same ordered bytes.
    var terminalOutput: ((UUID, Data) -> Void)? {
        guard !self.terminalSubscribers.isEmpty else { return nil }
        return { [weak self] id, bytes in
            guard let self else { return }
            for subscriber in Array(self.terminalSubscribers.values) { subscriber(id, bytes) }
        }
    }
    var showSetup: (() -> Void)?
    var showInterfaceMap: (() -> Void)?
    var releasePanelFocus: (() -> Void)?
    var showPanel: (() -> Void)?
    var showQuickActivity: (() -> Void)?
    var setMacroActivityVisible: ((MacroPreviewModel, String, ProjectContext?, Bool) -> Void)?
    var showAgentMacroReview: ((MacroPreviewModel, MacroAgentLaunchReview) -> Void)?
    var stateChanged: (() -> Void)?
    var afterStopped: (() -> Void)?
    private var stoppingForExit = false
    /// Reserved only after the shared lifecycle checks pass; it never cancels existing work.
    @Published private(set) var updateOwner: UUID?
    /// Process lifetime only: panels discard lifecycle notices after a restart.
    let instanceID = UUID()
    var lifecycleMetadata: BridgeValue { .object(["instanceID": .string(instanceID.uuidString), "updateReserved": .bool(updateReserved)]) }
    var updateReserved: Bool { self.updateOwner != nil }
    var admissionsClosed: Bool { self.stoppingForExit || self.updateReserved }
    @Published var updater: MimicUpdater?
    var setupBusy = false
    let supportDirectory: URL
    private let macroPilotRunsDirectory: URL?

    func reserveUpdate(owner: UUID) -> Bool {
        guard !self.updateReserved, self.developmentUpdateBlockers.isEmpty else { return false }
        self.updateOwner = owner
        return true
    }
    func releaseUpdate(owner: UUID) { if self.updateOwner == owner { self.updateOwner = nil } }
    private var subscriptions = Set<AnyCancellable>()
    private var stateChangeQueued = false
    private(set) var presentationRevision: UInt64 = 0

    static var defaultSupportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Mimic")
    }

    init(directory: URL? = nil, simulatorServices: SimulatorPanelServices = SimulatorPanelServices(), helperURL: URL? = nil, buildCoordinator: BuildCoordinator? = nil, buildHistory: BuildCoordinator.HistorySnapshot? = nil, simulatorCoordinator: SimulatorCoordinator? = nil, xcodeApplications: any XcodeApplicationService = SystemXcodeApplications(), branchService: any GitBranchService = LocalGitBranchService(), usageStore: (any SimulatorUsageStore)? = nil, defaults: UserDefaults = .standard, ciClient: (any GitLabService)? = nil, ciSettings: CISettingsModel? = nil, jenkinsSettings: JenkinsSettings? = nil, analysis: AnalysisCoordinator? = nil, usageCoordinator: AIUsageCoordinator? = nil, inspectBootstrapAdmission: @escaping @Sendable (ProjectContext, BootstrapOptions) async -> BootstrapAdmissionResult = { await BootstrapAdmissionResult.inspect(project: $0, options: $1) }, macroPilotRunsDirectory: URL? = nil, inspectProject: @escaping @Sendable (ProjectContext) async -> (ProjectContext?, [String], GitSummary?) = { current in
        await Task.detached { () -> (ProjectContext?, [String], GitSummary?) in
            guard let updated = try? EnvironmentInspector.project(path: current.path, developerDirectory: current.developerDirectory, appleTarget: current.appleTarget) else { return (nil, [], nil) }
            let status = EnvironmentInspector.capture("/usr/bin/git", ["-C", updated.path, "status", "--porcelain=v1", "-z"], trim: false)
            return (updated, EnvironmentInspector.diagnostic(project: updated), status.0 == 0 ? GitSummary(porcelain: status.1) : nil)
        }.value
    }) {
        self.macroPilotRunsDirectory = macroPilotRunsDirectory ?? (directory == nil ? MacroPreviewModel.localRunsDirectory() : nil)
        let directory = directory ?? Self.defaultSupportDirectory
        let profileStore = ProfileStore(directory: directory.appendingPathComponent("Profiles"))
        let importedProfile = try? profileStore.active()
        self.simulatorServices = simulatorServices
        self.inspectBootstrapAdmission = inspectBootstrapAdmission
        self.inspectProject = inspectProject
        self.launchPreparation = LaunchPreparation(applications: xcodeApplications)
        self.defaults = defaults; self.branchService = branchService
        self.systemOptions = MimicSystemOptions(defaults: defaults)
        self.frameDiagnostics = FrameDiagnosticsSettings(defaults: defaults)
        self.appearance = PanelAppearanceStore(defaults: defaults)
        self.panelLayout = PanelLayoutController(defaults: defaults, compatibility: importedProfile?.profile.compatibility)
        self.toolsPreferences = ToolsPreferencesModel(defaults: defaults)
        self.branchSwitch = BranchSwitchCoordinator(defaults: defaults)
        self.appIconSettings = AppIconSettings(defaults: defaults)
        self.usageStore = usageStore ?? DefaultsSimulatorUsageStore(defaults: defaults)
        self.selectedSimulatorIDs = defaults.dictionary(forKey: "selectedSimulatorIDs") as? [String: String] ?? [:]
        let settings = ciSettings ?? CISettingsModel(store: DefaultsCIConfigurationStore(defaults: defaults), client: ciClient)
        self.ciSettings = settings
        self.ciFallback = CIState(client: ciClient ?? settings.client, trackingStore: DefaultsCITrackingStore(defaults: defaults)) { try settings.token(for: $0) }
        self.ciMonitor = CIActivityMonitor { _ in
            CIState(client: ciClient ?? settings.authenticatedClient, trackingStore: DefaultsCITrackingStore(defaults: defaults)) { try settings.token(for: $0) }
        }
        self.taskHostURL = helperURL ?? Self.resolveHelper()
        let helper = self.taskHostURL
        let aiSettings = AISettingsModel(defaults: defaults, helper: helper)
        self.aiSettings = aiSettings
        let locations = AIUsageLocations(), scanner = AIUsageActivityScanner()
        self.aiUsage = usageCoordinator ?? AIUsageCoordinator(defaults: defaults, fallback: aiSettings.settings.provider, adapters: [
            CodexUsageAdapter(executable: {
                AIProviderAdapters.resolve(provider: .codex, configuredPath: aiSettings.settings.codexPath)
            }, home: locations.codex),
            ClaudeUsageAdapter(credentials: NativeClaudeUsageCredentials(locations: locations)),
            OpenCodeUsageAdapter()
        ], scanUsage: { await scanner.scanUsage() })
        self.analysis = analysis ?? AnalysisCoordinator(makeRunner: { AIProcessRunner(helper: helper) }, makeProbeRunner: { AIProcessRunner(helper: helper, timeLimit: 8) })
        self.serviceTools = ServiceToolCoordinator(defaults: defaults, directory: directory.appendingPathComponent("ServiceTools"))
        self.history = HistoryStore(directory: directory, compatibility: importedProfile?.profile.compatibility)
        self.historyPersistence = TaskHistoryPersistence(store: self.history)
        self.supportDirectory = directory
        self.codexAppearance = CodexPanelAppearanceStore(directory: directory, previous: self.appearance.selection)
        self.appearance.connect(to: self.codexAppearance)
        self.appearanceContinuity = NativeAppearanceContinuity(store: self.appearance, shared: self.codexAppearance)
        if let data = defaults.data(forKey: "agentPreparationReceipts"), let receipts = try? JSONDecoder().decode([String: PreparationReceipt].self, from: data) { preparationReceipts = receipts }
        self.profileStore = profileStore
        self.activeProfile = importedProfile
        self.builds = buildCoordinator ?? BuildCoordinator(directory: directory, helper: helper, defaults: defaults, history: buildHistory)
        self.simulatorScreen = simulatorCoordinator ?? SimulatorCoordinator(directory: directory)
        let jenkinsSettings = jenkinsSettings ?? JenkinsSettings(defaults: defaults)
        self.jenkinsSettings = jenkinsSettings
        self.ciLaunchPreferences = CILaunchPreferences(defaults: defaults)
        self.profileRemote = ProfileRemoteCoordinator(directory: directory, jenkins: jenkinsSettings.authenticatedClient, gitlab: settings.authenticatedClient, jenkinsToken: { try jenkinsSettings.token(for: $0) }, gitlabToken: { try settings.token(for: $0) }, compatibility: importedProfile?.profile.compatibility)
        self.remoteTests = RemoteTestCoordinator(directory: directory, jenkins: jenkinsSettings.authenticatedClient, gitlab: settings.authenticatedClient, jenkinsToken: { try jenkinsSettings.token(for: $0) }, gitlabToken: { try settings.token(for: $0) })
        self.simulatorUsage = self.usageStore.load()
        do { self.records = try self.history.load() } catch { self.message = text("history.error") + ": " + error.localizedDescription }
        if let data = defaults.data(forKey: "projects"), let saved = try? JSONDecoder().decode([ProjectContext].self, from: data) { self.projects = saved }
        self.selectedProjectPath = defaults.string(forKey: "selectedProject") ?? self.projects.first?.path ?? ""
        self.builds.checkPreparation = { [weak self] project, parameters, activityID in
            guard let self else { throw BuildError.unavailable }
            if try await self.refreshBuildResources(project: project, platform: parameters.platform ?? .ios, activityID: activityID).blocking { throw BuildError.resourcesRequired }
            if await self.preparationState(project: project, platform: parameters.platform ?? .ios)["blocking"] == .bool(true) { throw BuildError.preparationRequired }
        }
        self.launchPreparation.onStateChange = { [weak self] state in self?.launchState = state }
        settings.onConnectionChange = { [weak self] in
            guard let self else { return }
            self.resetCILaunchContext()
            let previous = self.ci.context
            self.updateCIContext()
            self.profileRemote.stop(); self.profileRemote.resume()
            self.ciMonitor.credentialsChanged()
            if self.ciMonitor.desktopState == nil, self.ci.context == previous { self.ci.credentialsChanged() }
        }
        objectWillChange.sink { [weak self] in self?.scheduleStateChange() }.store(in: &self.subscriptions)
        if !self.projects.isEmpty { self.refresh() }
        self.updateCIContext()
        // CI surfaces observe their own state. Only replacing the desktop context changes the panel tree.
        self.ciMonitor.$desktopState.removeDuplicates(by: { $0 === $1 }).dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &self.subscriptions)
        self.ciMonitor.objectWillChange.sink { [weak self] in
            FramePerformanceTrace.event("CI state changed"); self?.scheduleStateChange()
        }.store(in: &self.subscriptions)
        self.analysis.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &self.subscriptions)
        self.aiSettings.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &self.subscriptions)
        self.work.contexts.objectWillChange.sink { [weak self] in self?.scheduleStateChange() }.store(in: &self.subscriptions)
        self.aiUsage.objectWillChange.sink { [weak self] in self?.scheduleStateChange() }.store(in: &self.subscriptions)
        self.analysis.onInferenceStarted = { [weak self] provider, date in self?.aiUsage.record(AIUsageActivity(provider: provider, date: date)) }
        self.aiSettings.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.aiUsage.setFallback(self.aiSettings.settings.provider)
            }
        }.store(in: &self.subscriptions)
        self.analysis.onIdle = { [weak self] in
            guard let self else { return }
            self.analysis.retain(ids: Set(self.records.map(\.id)))
            self.analysis.retainBootstrap(ids: self.diagnostics.ids); self.finishExitIfReady()
        }
        jenkinsSettings.onChange = { [weak self] in
            guard let self else { return }
            self.resetCILaunchContext()
            self.updateProfileCIFeed()
            self.profileRemote.stop(); self.profileRemote.resume()
        }
        self.profileRemote.$runs.sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.updateProfileCIFeed()
                self.macroPilotsByCheckout.values.first?.refreshHistoryLinks()
                self.macroPreview?.refreshHistoryLinks()
            }
        }.store(in: &self.subscriptions)
        self.profileRemote.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &self.subscriptions)
        self.applyProfileServices()
        self.profileRemote.resume()
        self.remoteTests.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &self.subscriptions)
        self.jenkinsSettings.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &self.subscriptions)
        settings.credentialSession.$failures.sink { [weak self] _ in self?.scheduleStateChange() }.store(in: &self.subscriptions)
        jenkinsSettings.credentialSession.$failures.sink { [weak self] _ in self?.scheduleStateChange() }.store(in: &self.subscriptions)
        self.analysis.mayAdmit = { [weak self] in self?.admissionsClosed == false }
        self.aiSettings.mayAdmit = { [weak self] in self?.admissionsClosed == false }
        self.builds.currentProject = { [weak self] in self?.project }
        self.builds.currentProfile = { [weak self] in self?.activeProfile }
        self.builds.acceptsProject = { [weak self] in self?.projects.contains($0) == true }
        self.builds.acceptsMacroBuild = { [weak self] id, project in
            self?.macroPilotsByCheckout.values.contains { $0.awaitsIOSBuild(id, project: project) } == true
        }
        self.builds.mayAdmit = { [weak self] in self.map { !$0.admissionsClosed && !$0.switchingBranch && !$0.hasGitOperation } ?? false }
        self.builds.queuePositionForActivity = { [weak self] id in
            guard let self else { return nil }
            let all = self.records.filter { $0.status == .queued }.map { ($0.id, $0.createdAt) }
                + self.builds.records.filter { $0.status == .queued }.map { ($0.id, $0.createdAt) }
                + self.simulatorScreen.records.filter { $0.status == .queued }.map { ($0.id, $0.createdAt) }
            return all.sorted { $0.1 < $1.1 }.firstIndex { $0.0 == id }.map { $0 + 1 }
        }
        self.builds.otherLocalBlocker = { [weak self] project in
            guard let self else { return nil }
            return self.records.first { $0.project.path == project.path && [.queued, .running].contains($0.status) }?.id
                ?? self.simulatorScreen.records.first { $0.project.path == project.path && ($0.status.isPending || $0.holdsQueue) }?.id
        }
        self.builds.schedule = { [weak self] in self?.startNext(); self?.finishExitIfReady() }
        self.builds.showResult = { [weak self] in self?.showBuildResult($0) }
        self.panelLayout.onExpansionChanged = { [weak self] block in
            guard let self else { return }
            if block == .simulators, self.panelPage == .home { self.refreshSimulators() }
            else { self.simulatorBuildDestination = nil }
        }
        self.builds.showSimulator = { [weak self] record in self?.showSimulatorAfterBuild(record) }
        self.builds.confirmsXcodeIdle = { [weak self] record in
            guard let self, let developer = record.selectedDeveloperDirectory else { return false }
            return await self.builds.xcode.confirmsIdle(developer: developer, workspace: record.project.workspace)
        }
        self.builds.inspectXcodeState = { [weak self] record in
            guard let self, let developer = record.selectedDeveloperDirectory else { return .init(.unavailable, message: "The activity has no pinned Xcode") }
            return await self.builds.xcode.inspectIdle(developer: developer, workspace: record.project.workspace,
                                                     checksDebugger: record.parameters.intent == .run)
        }
        self.builds.resolveUnknownWhenIdle()
        self.ciRepair.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &self.subscriptions)
        self.builds.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &self.subscriptions)
        self.builds.xcode.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &self.subscriptions)
        self.simulatorScreen.currentProject = { [weak self] in self?.project }
        self.simulatorScreen.currentProfile = { [weak self] in self?.activeProfile }
        self.simulatorScreen.acceptsProject = { [weak self] in self?.projects.contains($0) == true }
        self.simulatorScreen.mayAdmit = { [weak self] in
            self.map { !$0.admissionsClosed && !$0.switchingBranch && !$0.hasGitOperation && $0.macroSimulatorDevice == nil } ?? false
        }
        self.simulatorScreen.mayStartInput = { [weak self] in
            guard let self else { return false }
            return !self.busy && !self.admissionsClosed && !self.switchingBranch && !self.hasGitOperation && !self.builds.hasPending && !self.records.contains { $0.status == .queued }
        }
        self.simulatorScreen.schedule = { [weak self] in self?.startNext(); self?.finishExitIfReady() }
        self.simulatorScreen.recentIDs = { [weak self] developer in (self?.simulatorUsage.dates[developer] ?? [:]).sorted { $0.value > $1.value }.prefix(5).map(\.key) }
        self.simulatorScreen.didUseDevice = { [weak self] in self?.recordSimulatorUsage($0, developer: $1) }
        self.simulatorScreen.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &self.subscriptions)
        self.aiSettings.onIdle = { [weak self] in self?.finishExitIfReady() }
        self.branchSwitch.openManualChat = { NSWorkspace.shared.open($0) }
        self.branchSwitch.reservePausedRebaseCancellation = { [weak self] operation in
            guard let self else { throw BranchSwitchBlocker.shutdown }
            try self.requireBranchSwitchAdmission(for: operation.source, requiresSnapshot: false)
            guard self.checkoutGate.beginSwitch(records: self.records, preparing: self.preparing) else { throw BranchSwitchBlocker.tasks }
        }
        self.branchSwitch.onChange = { [weak self] in self?.branchSwitchChanged() }
        self.branchSwitchChanged()
        self.historyPersistence.onError = { [weak self] error in self?.message = text("history.error") + ": " + error.localizedDescription }
        self.$projects.combineLatest(self.$selectedProjectPath).map { projects, path in projects.first { $0.path == path } }.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.preloadBuildCatalogue() }
        }.store(in: &self.subscriptions)
        self.observePanelNotices()
        self.persist()
        self.preloadBuildCatalogue()
    }

    var project: ProjectContext? { self.projects.first { $0.path == self.selectedProjectPath } }
    /// Only changes to the selected checkout warm discovery; unchanged polling does no work.
    private func preloadBuildCatalogue() {
        guard let project, let target = project.appleTarget,
              FileManager.default.fileExists(atPath: project.path + "/" + target.path) else { return }
        self.builds.preloadCatalogue(project: project)
    }
    /// Refreshes only Git identity for MCP polling, without probing tools or starting project commands.
    func refreshMCPContext() async {
        guard let current = self.project, !self.switchingBranch, !self.hasGitOperation else { return }
        guard let checked = try? await Task.detached(operation: { try EnvironmentInspector.project(path: current.path, developerDirectory: current.developerDirectory, appleTarget: current.appleTarget) }).value,
              self.project == current, !self.switchingBranch, checked != current,
              let index = self.projects.firstIndex(where: { $0.path == current.path }) else { return }
        self.projects[index] = checked; self.profilePreviews = [:]; self.saveProjects(); self.updateCIContext()
    }

    var activeID: UUID? { self.records.first { $0.status == .running }?.id }
    var preparing: Bool { self.launchState.holdsQueue }
    var busy: Bool { !self.agentMetadataPending.isEmpty || self.activeID != nil || self.preparing || self.builds.busy || self.simulatorScreen.busy }
    var hasUnflushedHistory: Bool { self.historyPersistence.hasUnflushedChanges || self.builds.hasUnflushedHistory }
    /// Development replacement waits for admissions, queued work and simulator ownership; it never cancels them.
    var canQuitForDevelopmentUpdate: Bool { self.developmentUpdateBlockers.isEmpty }
    /// Only fixed lifecycle labels are exposed to the development installer, never task contents.
    var developmentUpdateBlockers: [String] {
        var blockers: [String] = []
        if self.stoppingForExit { blockers.append("shutdown") }
        if self.busy || self.pendingCount > 0 || self.session != nil { blockers.append("tasks") }
        if self.importingProfile { blockers.append("profile") }
        if self.setupBusy || self.ciSettings.checking || self.jenkinsSettings.checking { blockers.append("setup") }
        if self.requestingBootstrap || self.checkoutGate.admissions != 0 { blockers.append("admission") }
        // An external checkout's merge/rebase marker is not work owned by Mimic.
        if self.switchingBranch { blockers.append("git") }
        if self.macroPreview?.isExecuting == true || self.macroPilotsByCheckout.values.contains(where: \.isExecuting) {
            blockers.append("macro")
        }
        if self.builds.hasPending || self.builds.admittingCount != 0 { blockers.append("builds") }
        if self.simulatorScreen.hasPending || !self.simulatorScreen.canExit { blockers.append("simulator") }
        if self.analysis.isActive || self.aiSettings.checking != nil { blockers.append("ai") }
        // Submitted CI jobs live on the server; restart restores their observers without another POST.
        if self.ciLaunch.submitting || self.ciActionLaunch.values.contains(where: \.submitting) { blockers.append("ci") }
        if self.serviceTools.pendingCount > 0 { blockers.append("serviceRequests") }
        return blockers
    }
    var branchSwitchBlocker: BranchSwitchBlocker? {
        guard let project = self.project else { return .unavailable }
        return self.branchSwitchBlocker(for: project, requiresSnapshot: true)
    }
    var canSwitchBranch: Bool { self.branchSwitchBlocker == nil }
    /// A global reservation must expose its recovery controls even when the
    /// desktop has selected another checkout since that operation was admitted.
    var branchStatusOperation: BranchSwitchOperation? {
        self.branchSwitch.active ?? self.project.flatMap { self.branchSwitch.latest(path: $0.path) }
    }
    /// Admission reasons come from live owners; a rejected click cannot leave
    /// a stale warning after that owner has finished or released the queue.
    var branchSelectionError: String? {
        guard !self.branchError.isEmpty, !BranchSwitchBlocker.allCases.contains(where: { $0.message == self.branchError }) else { return nil }
        return self.branchError
    }

    /// Queue ownership is global; desktop inspection must never gate a different chat checkout.
    private func branchSwitchBlocker(for project: ProjectContext, requiresSnapshot: Bool) -> BranchSwitchBlocker? {
        if self.updateReserved { return .update }
        if self.stoppingForExit { return .shutdown }
        if self.switchingBranch || self.branchSwitch.hasPending || self.branchSwitch.isExecuting || self.checkoutGate.isSwitching { return .git }
        if !self.builds.queueHistoryReady { return .checking }
        if self.builds.hasPending || self.builds.admittingCount != 0 { return .builds }
        if self.simulatorScreen.hasPendingOperations { return .simulator }
        if !self.checkoutGate.canSwitch(records: self.records, preparing: self.preparing) { return .tasks }
        if requiresSnapshot {
            guard self.project == project else { return .unavailable }
            // Environment diagnostics can outlive a fresh Git snapshot from the
            // picker. Only the absence of that snapshot prevents admission.
            if self.gitSummary == nil { return self.checking || self.loadingBranches ? .checking : .unavailable }
            if self.hasGitOperation { return .git }
        }
        return nil
    }

    var orderedSimulators: [SimulatorDevice] {
        self.simulatorPresentation.ordered
    }

    /// Explicit preview entry point, also used at startup to surface an interrupted run without starting it.
    func openMacroPreview(restoringOnly: Bool = false, defaults: UserDefaults? = UserDefaults(suiteName: "local.vmaslov.Mimic.MacroPreview")) {
        let directory = supportDirectory.appendingPathComponent(MacroPreviewModel.directoryName, isDirectory: true)
        guard !admissionsClosed, macroPreview == nil,
              !restoringOnly || MacroPreviewModel.hasCheckpoint(in: directory),
              let preview = try? MacroPreviewModel(directory: directory, defaults: defaults, bootstrapDriver: self.macroBootstrapDriver()) else { return }
        observeMacroPreview(preview)
        macroPreview = preview
    }

    var macroPilotEnabled: Bool {
        guard hasCompatibleProfile, let profile = activeProfile else { return false }
        return macroPilotLibrary != nil && macroPilotOwnerID == profile.id
            && defaults.string(forKey: Self.macroPilotPreference) == profile.id
    }

    var hasActiveMacroPilotRun: Bool {
        macroPilotsByCheckout.values.contains { $0.isExecuting || $0.state.run?.phase.active == true }
    }

    /// Surface live runs from their original checkout even after the selected launcher changes.
    func macroIslandActivity(current: MacroPreviewModel?) -> [MacroIslandActivity] {
        let owners = macroPilotsByCheckout.values
        let live = owners.compactMap { preview -> MacroIslandActivity? in
            guard let run = preview.state.run, run.phase.active else { return nil }
            let history = preview.state.history.first { $0.id == run.id }
            return MacroIslandActivity(preview: preview, run: run, history: history)
        }.sorted { ($0.startedAt ?? 0, $0.id.uuidString) > ($1.startedAt ?? 0, $1.id.uuidString) }
        if !live.isEmpty { return live }
        let latest = owners.compactMap { owner -> MacroIslandActivity? in
            guard let run = owner.state.run else { return nil }
            return MacroIslandActivity(preview: owner, run: run, history: owner.state.history.first { $0.id == run.id })
        }.max { ($0.startedAt ?? 0, $0.id.uuidString) < ($1.startedAt ?? 0, $1.id.uuidString) }
        if let latest { return [latest] }
        // On app startup, surface saved reports; ordinary old outcomes stay in history.
        if let owner = current ?? owners.first,
           let report = owner.state.history.lazy.compactMap({ history -> MacroIslandActivity? in
               guard !history.phase.active else { return nil }
               return MacroIslandActivity(preview: owner, run: nil, history: history)
           }).first(where: { $0.report != nil }) {
            return [report]
        }
        return []
    }

    private func macroPilotAvailable(for checkout: ProjectContext) -> Bool {
        macroPilotEnabled && activeProfile?.profile.requiredFiles.allSatisfy { file in
            (try? ProfileValidation.checkoutPath(file, root: checkout.path))
                .map(FileManager.default.fileExists(atPath:)) == true
        } == true
    }

    /// Read the real profile catalogue and the checkout's existing run without opening its tile.
    func agentMacroCatalogue(for checkout: ProjectContext) -> MacroPreviewModel.AgentCatalogue? {
        macroPilotLibrary?.agentCatalogue(checkoutPath: checkout.path, preview: macroPilotsByCheckout[checkout.path],
                                        recoveryOnly: !macroPilotAvailable(for: checkout))
    }

    var macroCatalogueMarker: String {
        macroPilotEnabled ? macroPilotLibrary?.catalogueMarker.uuidString ?? "unavailable" : "unavailable"
    }

    func agentMacroRun(_ runID: UUID, macroID: String, checkout: ProjectContext) -> MacroPreviewModel.HistoryItem? {
        macroPilotLibrary?.historyItem(runID: runID, macroID: macroID, checkoutPath: checkout.path)
    }

    func macroPilotPreview(for checkout: ProjectContext?) -> MacroPreviewModel? {
        guard let checkout, let library = macroPilotLibrary, let owner = macroPilotOwnerID,
              projects.contains(where: { $0.path == checkout.path }) else { return nil }
        let enabled = macroPilotAvailable(for: checkout)
        let preview: MacroPreviewModel
        if let existing = macroPilotsByCheckout[checkout.path] {
            preview = existing
        } else {
            let directory = macroPilotDirectory(owner)
            let state = MacroPreviewModel.checkoutStateDirectory(in: directory, checkoutPath: checkout.path)
            guard enabled || MacroPreviewModel.hasCheckpoint(in: state) || MacroPreviewModel.hasCheckpoint(in: directory) else { return nil }
            let runsDirectory = macroPilotRunsDirectory?.appendingPathComponent(owner, isDirectory: true)
            guard let created = try? MacroPreviewModel(library: library, runsDirectory: runsDirectory, checkoutPath: checkout.path,
                                                        bootstrapDriver: macroBootstrapDriver(profileID: owner)) else { return nil }
            created.allowsLaunch = { [weak self, weak created] source in
                guard let self, let created, self.macroPilotEnabled, !created.state.recoveryOnly else { return false }
                return self.macroPilotPreview(for: source ?? self.project) === created
            }
            observeMacroPreview(created, checkoutPath: checkout.path)
            macroPilotsByCheckout[checkout.path] = created
            preview = created
        }
        if !enabled {
            guard preview.state.run?.phase.active == true || preview.state.recoveryOnly else { return nil }
            preview.setRecoveryOnly(true)
            return preview
        }
        preview.setRecoveryOnly(false)
        guard let profile = activeProfile?.profile else { return nil }
        let job = profile.interface?.binding(.uiTests).flatMap { binding in
            profile.actions.first { $0.id == binding.actionID }?.remote?.job
        }
        preview.updateJenkinsJob(job)
        preview.updateIOSBuildPreset(profile.macroIOSBuild)
        return preview
    }

    /// The local opt-in follows one verified profile ID, including after a profile revision is reimported.
    func restoreMacroPilot() {
        guard !admissionsClosed, let owner = defaults.string(forKey: Self.macroPilotPreference),
              owner.range(of: #"^[A-Za-z][A-Za-z0-9._-]{0,79}$"#, options: .regularExpression) != nil else { return }
        let profile = activeProfile.flatMap { $0.id == owner && hasCompatibleProfile ? $0 : nil }
        if macroPilotOwnerID == owner {
            if let profile { macroPilotLibrary?.updateProfile(profile) }
            for checkout in projects { _ = macroPilotPreview(for: checkout) }
            return
        }
        if let profile, let library = makeMacroPilotLibrary(profile) {
            installMacroPilotLibrary(library, profileID: owner)
        } else if profile == nil, FileManager.default.fileExists(atPath: macroPilotDirectory(owner).path),
                  let library = try? MacroPreviewModel.Library(directory: macroPilotDirectory(owner), defaults: defaults, pilotProfileID: owner) {
            // On restart the selected profile can differ from the owner of a saved pause.
            installMacroPilotLibrary(library, profileID: owner)
        }
    }

    @discardableResult func setMacroPilotEnabled(_ enabled: Bool) -> Bool {
        guard !admissionsClosed, !hasActiveMacroPilotRun, hasCompatibleProfile,
              let profile = activeProfile else { return false }
        if enabled {
            if macroPilotEnabled { return true }
            guard let library = makeMacroPilotLibrary(profile) else { return false }
            defaults.set(profile.id, forKey: Self.macroPilotPreference)
            installMacroPilotLibrary(library, profileID: profile.id)
        } else {
            guard macroPilotEnabled else { return false }
            defaults.removeObject(forKey: Self.macroPilotPreference)
            macroPilotOwnerID = nil
            macroPilotLibrary = nil
            macroPilotsByCheckout.removeAll()
        }
        return true
    }

    private func makeMacroPilotLibrary(_ profile: ProfileSnapshot) -> MacroPreviewModel.Library? {
        guard (try? profileStore.verify(profile)) != nil else { return nil }
        guard let library = try? MacroPreviewModel.Library(directory: macroPilotDirectory(profile.id), defaults: defaults, pilotProfileID: profile.id) else { return nil }
        library.updateProfile(profile)
        return library
    }

    private func macroPilotDirectory(_ owner: String) -> URL {
        supportDirectory.appendingPathComponent("MacroPilot", isDirectory: true).appendingPathComponent(owner, isDirectory: true)
    }

    private func installMacroPilotLibrary(_ library: MacroPreviewModel.Library, profileID: String) {
        macroPilotsByCheckout.removeAll()
        macroPilotOwnerID = profileID
        macroPilotLibrary = library
        // Restore paused reservations for known checkouts even if their panels are closed.
        for checkout in projects { _ = macroPilotPreview(for: checkout) }
    }

    private func observeMacroPreview(_ preview: MacroPreviewModel, checkoutPath: String? = nil) {
        preview.allowsExecution = { [weak self] in self?.admissionsClosed == false }
        preview.setAlwaysOnWindow = { [weak self, weak preview] id, source, visible in
            guard let self, let preview else { return }
            self.setMacroActivityVisible?(preview, id, source ?? self.project, visible)
        }
        preview.showBuild = { [weak self] id in
            guard let self, self.builds.activity(id)?.source == "Макросы" else { return }
            self.showBuildResult(id)
        }
        preview.cachedTestOptions = { [weak self] testPlan in
            guard let self, let source = checkoutPath.flatMap({ path in self.projects.first { $0.path == path } }) ?? self.project,
                  let profile = self.activeProfile,
                  let preset = profile.profile.macroIOSBuild else { return [] }
            return self.builds.records.last { record in
                record.project.path == source.path && record.project.commit == source.commit
                    && record.profileRevision == profile.revision && record.status == .succeeded
                    && record.parameters.scheme == preset.scheme && record.parameters.configuration == preset.configuration
                    && record.parameters.testPlan == testPlan && record.testCatalogue != nil
            }?.testCatalogue?.tests ?? []
        }
        preview.showDiagnosticsOutput = { [weak self] id, artifact in
            guard let self else { return }
            if let artifact {
                let output = MacroReleaseDiagnostics.output(in: self.history.directory, attemptID: id)
                if let file = artifact.file(in: output) { NSWorkspace.shared.open(file) }
            } else if self.records.contains(where: { $0.id == id && $0.profileExecution?.releaseDiagnostics != nil }) {
                self.showHistory(id: id)
            }
        }
        preview.copyMacroReport = { [weak self] id in
            guard let self, let file = MacroReleaseDiagnostics.Artifact.report.file(in: self.savedMacroOutput(id)),
                  let handle = try? FileHandle(forReadingFrom: file) else { return false }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: 256 * 1024 + 1), data.count <= 256 * 1024,
                  let report = String(data: data, encoding: .utf8) else { return false }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            return pasteboard.setString(report, forType: .string)
        }
        preview.objectWillChange.sink { [weak self] in self?.scheduleStateChange() }.store(in: &subscriptions)
    }

    private func macroBootstrapDriver(profileID: String? = nil) -> MacroPreviewModel.BootstrapDriver {
        .init(capture: { [weak self] requested, entry, answers, selectedBranch in
            guard let self, !self.admissionsClosed else { throw MacroBootstrapFailure.admission }
            guard let source = requested ?? self.project, self.projects.contains(source) else { throw MacroBootstrapFailure.checkout }
            if let profileID {
                guard self.activeProfile?.id == profileID, self.macroPilotPreview(for: source) != nil else { throw MacroBootstrapFailure.checkout }
            }
            guard let snapshot = self.activeProfile else { throw MacroBootstrapFailure.unavailable }
            try self.profileStore.verify(snapshot)
            if entry.isProfileTemplate, entry.templateProfileRevision != snapshot.revision {
                throw MacroLauncherError.conflict
            }
            return try Self.macroLaunchPlan(source: source, snapshot: snapshot, steps: entry.nodes, answers: answers, selectedBranch: selectedBranch,
                                            jenkinsURL: self.jenkinsSettings.connection?.baseURL.absoluteString, pilot: profileID != nil)
        }, wait: { [weak self] attempt, runID, admit in
            guard let self else { throw MacroBootstrapFailure.admission }
            try await self.waitForMacroBootstrap(attempt, runID: runID, admit: admit)
        }, cancel: { [weak self] taskID in
            self?.cancel(id: taskID)
        }, ownsActiveCheckout: { [weak self] checkout in
            let path = checkout.resolvingSymlinksInPath().path
            guard let self else { return false }
            return records.contains { $0.project.path == path && [.queued, .running].contains($0.status) }
                || builds.records.contains { $0.project.path == path && $0.status.isPending }
        }, submitJenkins: { [weak self] source, execution, request, fixture in
            guard let self, let action = execution.action else { throw CIError.invalidConfiguration }
            let result = try await self.submitRemoteProfile(snapshot: execution.snapshot, action: action, parameters: execution.parameters,
                                                            requestID: request, expected: source) {
                try await fixture.verifyRemoteForJenkins()
                try Task.checkCancellation()
            }
            return try Self.macroJenkinsURL(result)
        }, reconcileJenkins: { [weak self] request in
            try Self.macroJenkinsURL(self?.profileRemote.runs.first { $0.requestID == request })
        }, build: .init(prepare: { [weak self] source, isolated, profile in
            guard let self, self.projects.contains(where: {
                $0.path == source.path && $0.branch == source.branch && $0.commit == source.commit
                    && $0.developerDirectory == source.developerDirectory
            }) else { throw BuildError.context }
            try self.profileStore.verify(profile)
            return try await self.builds.prepareMacroIOSBuild(source: source, isolated: isolated, profile: profile)
        }, wait: { [weak self] attempt, profile, admit in
            guard let self else { throw BuildError.context }
            return try await self.waitForMacroIOSBuild(attempt, profile: profile, admit: admit)
        }, recoverResource: { [weak self] recovery, build, profile, runID, admit in
            guard let self else { throw BuildError.context }
            return try await self.recoverMacroBuildResource(recovery, build: build, profile: profile, runID: runID, admit: admit)
        }, cancel: { [weak self] id in
            self?.builds.cancel(id)
        }, prepareForSimulator: { [weak self] source, isolated, profile, simulator in
            guard let self, self.projects.contains(source) else { throw BuildError.context }
            try self.profileStore.verify(profile)
            return try await self.builds.prepareMacroIOSBuild(source: source, isolated: isolated, profile: profile, simulator: simulator)
        }), waitForAction: { [weak self] attempt, runID, admit in
            guard let self else { throw ProfileError.action }
            return try await self.waitForMacroProfileAction(attempt, runID: runID, admit: admit)
        }, runSavedStep: { [weak self] context, admit, persist in
            guard let self else { throw BuildError.context }
            return try await self.runSavedMacroStep(context, admit: admit, persist: persist)
        })
    }

    /// Use the same profile preflight for launch and preview. Preview defers validation of answers entered at launch.
    private nonisolated static func macroLaunchPlan(source: ProjectContext, snapshot: ProfileSnapshot, steps: [MacroPreviewModel.Node],
                                                    answers: [String: String]?, selectedBranch: String? = nil,
                                                    jenkinsURL: String?, pilot: Bool) throws -> MacroPreviewModel.BootstrapPlan {
        let execution: ProfileExecution?
        if steps.contains(where: { $0.step == .bootstrap }) {
            guard let bootstrap = try? snapshot.execution(role: .bootstrap, values: BootstrapOptions.standard(platform: .ios).profileValues),
                  bootstrap.action?.remote == nil, bootstrap.action?.presentation == .preparation else { throw MacroBootstrapFailure.unavailable }
            execution = bootstrap
        } else { execution = nil }
        var plan = MacroPreviewModel.BootstrapPlan(source: source, execution: execution, selectedBranch: selectedBranch)
        guard pilot else { return plan }
        try MacroPreviewModel.validateSavedSteps(steps, profile: snapshot.profile)
        if steps.contains(where: { $0.step.usesSavedSettings }) { plan.stepProfile = snapshot }
        let allowedActions = snapshot.profile.macroActions
        var actions: [String: ProfileExecution] = [:]
        for node in steps where node.step == .profileAction {
            guard let action = allowedActions.first(where: { $0.id == node.actionID }),
                  let parameters = try? ProfileValidation.parameters(node.actionParameters ?? [:], action: action) else {
                throw MacroBootstrapFailure.invalidProfileAction
            }
            actions[node.id.uuidString] = ProfileExecution(snapshot: snapshot, actionID: action.id, parameters: parameters)
        }
        if !actions.isEmpty { plan.actions = actions }
        if steps.contains(where: { $0.step == .buildIOS }) {
            guard snapshot.profile.macroIOSBuild != nil, snapshot.profile.appleTarget != nil else { throw BuildError.configuration }
            plan.iosBuildProfile = snapshot
        }
        let jenkins = steps.filter { $0.step == .jenkins }
        if steps.contains(where: { $0.step == .push }), plan.branch == "develop" {
            throw MacroPreviewFixture.Failure.protectedBranch
        }
        if !jenkins.isEmpty || steps.contains(where: { $0.step == .push }) {
            plan.remote = try MacroPreviewFixture.profileRemote(source: source, services: snapshot.profile.services,
                environment: answers == nil ? ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") } : nil)
        }
        if !jenkins.isEmpty {
            guard let jenkinsURL, snapshot.profile.services?.jenkinsURL == jenkinsURL else { throw CIError.invalidConfiguration }
            var launches: [String: ProfileExecution] = [:]
            for node in jenkins {
                if answers == nil, node.askAtLaunch {
                    guard let binding = snapshot.profile.interface?.binding(.uiTests),
                          snapshot.profile.actions.first(where: { $0.id == binding.actionID })?.remote != nil
                    else { throw CIError.invalidConfiguration }
                    continue
                }
                let value = answers?[node.id.uuidString] ?? node.value
                let execution = try snapshot.execution(role: .uiTests, values: [.branch: plan.branch, .plan: value])
                guard execution.action?.remote != nil else { throw CIError.invalidConfiguration }
                launches[node.id.uuidString] = execution
            }
            plan.jenkins = launches
        }
        return plan
    }

    /// Disk and Git reads run off the main actor and never construct a preview model or an isolated checkout.
    func inspectMacroLaunch(source: ProjectContext, snapshot: ProfileSnapshot, steps: [MacroPreviewModel.Node]) async -> MacroPreviewFixture.SourcePreview {
        let store = profileStore
        let jenkinsURL = jenkinsSettings.connection?.baseURL.absoluteString
        let check = Task.detached {
            var result = MacroPreviewFixture.previewSource(source, rebaseBases: MacroPreviewModel.requiredBases(steps))
            guard !Task.isCancelled else { return result }
            do { try store.verify(snapshot) }
            catch {
                result.blockers.append("profileChanged")
                return result
            }
            do {
                let plan = try Self.macroLaunchPlan(source: source, snapshot: snapshot, steps: steps, answers: nil, jenkinsURL: jenkinsURL, pilot: true)
                if steps.contains(where: { [.buildForTesting, .selectedTests, .openSimulator].contains($0.step) }) {
                    result.unchecked.append("savedIOSConfiguration")
                }
                if steps.contains(where: { $0.step.observesCI }) {
                    result.unchecked.append("ciResult")
                }
                if plan.actions?.values.contains(where: { $0.action?.isReviewedMacroCheck == true }) == true {
                    guard steps.count == 1 else { throw MacroBootstrapFailure.invalidProfileAction }
                    if plan.actions?.values.contains(where: { $0.action?.macroReviewChecks == true }) == true {
                        _ = try MacroReleaseDiagnostics.inspectReview(source, base: ProfileMacroTemplate.defaultRebaseBase)
                    } else {
                        _ = try MacroReleaseDiagnostics.inspect(source)
                    }
                }
            } catch {
                let code: String
                switch error {
                case let error as MacroSettingsError: code = "macroSettings." + error.rawValue
                case MacroBootstrapFailure.unavailable: code = "bootstrapUnavailable"
                case MacroBootstrapFailure.invalidProfileAction: code = "profileActionUnavailable"
                case MacroReleaseDiagnostics.Failure.scriptMissing: code = "releaseDiagnosticsScriptMissing"
                case MacroReleaseDiagnostics.Failure.tagMissing: code = "releaseDiagnosticsBaseTagMissing"
                case MacroReleaseDiagnostics.Failure.nebulaMissing: code = "releaseDiagnosticsNebulaMissing"
                case MacroReleaseDiagnostics.Failure.reviewBaseMissing: code = "reviewBaseMissing"
                case MacroReleaseDiagnostics.Failure.reviewNoAncestor: code = "reviewNoMergeBase"
                case MacroReleaseDiagnostics.Failure.reviewScriptMissing: code = "reviewChecksScriptMissing"
                case MacroReleaseDiagnostics.Failure.reviewDirtyCheckout: code = "dirtyCheckout"
                case BuildError.configuration: code = "iosBuildUnavailable"
                case MacroPreviewFixture.Failure.protectedBranch: code = "protectedBranch"
                case MacroPreviewFixture.Failure.invalidRemote: code = "invalidPublishingRemote"
                case CIError.invalidConfiguration, ProfileError.interface, ProfileError.action: code = "jenkinsUnavailable"
                case ProfileError.parameter: code = "invalidJenkinsParameters"
                default: code = "macroConfigurationUnavailable"
                }
                result.blockers.append(code)
            }
            return result
        }
        var result = await withTaskCancellationHandler { await check.value } onCancel: { check.cancel() }
        if steps.contains(where: { $0.step == .jenkins }), jenkinsURL != jenkinsSettings.connection?.baseURL.absoluteString {
            result.blockers.append("jenkinsConfigurationChanged")
        }
        return result
    }

    private static func macroJenkinsURL(_ run: ProfileRemoteRun?) throws -> URL {
        guard let run else { throw MacroBootstrapFailure.unknownJenkins }
        if let url = run.buildURL ?? run.queueURL { return url }
        if run.status == "submissionFailed" { throw MacroBootstrapFailure.rejectedJenkins }
        throw MacroBootstrapFailure.unknownJenkins
    }

    private func waitForMacroBootstrap(_ attempt: MacroPreviewModel.BootstrapAttempt, runID: UUID, admit: Bool) async throws {
        try Task.checkCancellation()
        if admit {
            let admitted = await withCheckedContinuation { continuation in
                self.requestProfile(execution: attempt.execution, expected: attempt.project, recordID: attempt.taskID,
                                    navigate: false, macroRunID: runID) { continuation.resume(returning: $0) }
            }
            guard admitted != nil else { throw MacroBootstrapFailure.admission }
        }
        while true {
            try Task.checkCancellation()
            guard let record = self.records.first(where: { $0.id == attempt.taskID }),
                  record.action == .bootstrap, record.project == attempt.project, record.profileExecution == attempt.execution else {
                throw MacroBootstrapFailure.unknownResult
            }
            switch record.status {
            case .queued, .running:
                try await Task.sleep(for: .milliseconds(150))
            case .succeeded:
                try await self.historyPersistence.flush()
                return
            default:
                throw MacroBootstrapFailure.failed(record.status)
            }
        }
    }

    /// Reconcile the native task by its saved identity. Only a new, explicit attempt goes through admission.
    private func waitForMacroProfileAction(_ attempt: MacroPreviewModel.BootstrapAttempt, runID: UUID, admit: Bool) async throws -> MacroPreviewModel.ProfileActionResult {
        typealias Result = MacroPreviewModel.ProfileActionResult
        let diagnostics = attempt.execution.releaseDiagnostics
        let diagnosticsOutput = diagnostics.map { _ in
            MacroReleaseDiagnostics.output(in: history.directory, attemptID: attempt.taskID)
        }
        func artifacts(in output: URL) -> [MacroReleaseDiagnostics.Artifact] {
            MacroReleaseDiagnostics.Artifact.allCases.filter { $0.file(in: output) != nil }
        }
        func result(_ status: Result.Status, _ message: String, outcome: MacroReleaseDiagnostics.ReviewOutcome? = nil,
                    agentReviewFailed: Bool? = nil) -> Result {
            .init(id: attempt.taskID, status: status, message: message, diagnosticsArtifacts: diagnosticsOutput.map { output in
                artifacts(in: output)
            }, reviewOutcome: outcome ?? (status == .failed && diagnostics?.isReviewCheck == true ? .failed : nil),
            agentReviewFailed: agentReviewFailed)
        }
        try Task.checkCancellation()
        if admit, !records.contains(where: { $0.id == attempt.taskID }) {
            let admitted = await withCheckedContinuation { continuation in
                requestProfile(execution: attempt.execution, expected: attempt.project, recordID: attempt.taskID,
                               reveal: false, navigate: false, macroRunID: runID) { continuation.resume(returning: $0) }
            }
            if admitted == nil, !records.contains(where: { $0.id == attempt.taskID }) {
                return result(.failed, "Действие не запустилось. Проверьте требования профиля и состояние очереди.")
            }
        }
        while true {
            try Task.checkCancellation()
            guard let record = records.first(where: { $0.id == attempt.taskID }), record.project == attempt.project,
                  record.profileExecution == attempt.execution else {
                return result(.unknown, "Mimic не смог подтвердить результат действия.")
            }
            if record.status == .queued || record.status == .running || agentMetadataPending.contains(record.id) {
                if let diagnostics, let diagnosticsOutput, record.status == .running {
                    let stage = await Task.detached { diagnostics.currentStep(in: diagnosticsOutput) }.value
                    for preview in macroPilotsByCheckout.values { preview.updateDiagnosticsStage(attemptID: attempt.taskID, stage: stage) }
                }
                try await Task.sleep(for: .milliseconds(diagnosticsOutput == nil ? 150 : 700))
                continue
            }
            try await historyPersistence.flush()
            try Task.checkCancellation()
            if diagnosticsOutput != nil, record.status == .failed, let error = record.error { return result(.failed, error) }
            if record.status == .succeeded {
                if let base = diagnostics?.reviewBase, let diagnosticsOutput {
                    guard let summary = diagnostics?.reviewSummary(in: diagnosticsOutput) else {
                        return result(.failed, MacroBranchAgentReview.Failure.unavailableChecks.localizedDescription)
                    }
                    let local = "Локальные проверки · SwiftFormat — \(summary.formatFiles), Babylon — \(summary.localizationFindings)"
                    guard attempt.execution.action?.macroAgentReview == true else {
                        return result(.succeeded, "\(summary.outcome.title) · SwiftFormat — \(summary.formatFiles), Babylon — \(summary.localizationFindings)",
                                      outcome: summary.outcome)
                    }
                    defer {
                        if Task.isCancelled {
                            let available = artifacts(in: diagnosticsOutput)
                            for preview in macroPilotsByCheckout.values {
                                preview.attachCancelledDiagnostics(attemptID: attempt.taskID, artifacts: available)
                            }
                        }
                    }
                    do {
                        if MacroReleaseDiagnostics.Artifact.agentReview.file(in: diagnosticsOutput) == nil {
                            guard admit else { throw MacroBranchAgentReview.Failure.interrupted }
                            try await runMacroAgentReview(attempt, base: base, checks: summary, output: diagnosticsOutput)
                        }
                        return result(.succeeded, "\(local) · ИИ-ревью готово", outcome: summary.outcome, agentReviewFailed: false)
                    } catch {
                        try Task.checkCancellation()
                        let reason = (error as? AIError).map { text($0.localizationKey) } ?? error.localizedDescription
                        return result(.failed, "\(local) · ИИ-ревью: \(reason)", outcome: summary.outcome, agentReviewFailed: true)
                    }
                }
                return result(.succeeded, "Действие выполнено.")
            }
            if record.status == .failed, diagnostics?.isReviewCheck == true {
                return result(.failed, "Ошибка проверки. Подробности в отчёте или логе.")
            }
            if let signal = record.signal, signal > 0 { return result(.failed, "Действие остановлено сигналом \(signal).") }
            if let code = record.exitCode, code > 0 { return result(.failed, "Действие завершилось с кодом \(code).") }
            if record.status == .cancelled || record.status == .failed && record.startedAt == nil {
                return result(.failed, "Действие остановлено. Проверьте требования профиля и историю задач.")
            }
            return result(.unknown, "Mimic не смог подтвердить результат действия.")
        }
    }

    // MARK: - Background macro review

    /// Runs both Codex passes against the same captured range and publishes the final report atomically.
    private func runMacroAgentReview(_ attempt: MacroPreviewModel.BootstrapAttempt, base: MacroReleaseDiagnostics.ReviewBase,
                                     checks: MacroReleaseDiagnostics.ReviewSummary, output: URL) async throws {
        try await runMacroAgentReview(project: attempt.project, base: base, checks: checks, output: output) { title in
            for preview in macroPilotsByCheckout.values {
                preview.updateDiagnosticsStage(attemptID: attempt.taskID, stage: title)
            }
        }
    }

    func runMacroAgentReview(project: ProjectContext, base: MacroReleaseDiagnostics.ReviewBase,
                             checks: MacroReleaseDiagnostics.ReviewSummary, output: URL,
                             performedChecks: Set<MacroPreviewModel.Step> = [.swiftFormat, .localizationCheck],
                             stage: (String) -> Void = { _ in }) async throws {
        stage("Подготовка контекста ревью")
        let preparation = Task.detached { try MacroBranchAgentReview(project: project, base: base) }
        let review = try await withTaskCancellationHandler { try await preparation.value } onCancel: { preparation.cancel() }
        try Task.checkCancellation()
        let settings = aiSettings.settings
        var plan: String?
        if review.needsPlanning {
            stage("Codex · поиск контекста")
            plan = try await analysis.runInBackground(review.planningInput(), provider: .codex, settings: settings)
        }
        stage("Подготовка связанного кода")
        let planningResult = plan
        let context = Task.detached {
            try review.reviewInput(plan: planningResult, checks: checks, performedChecks: performedChecks)
        }
        let prepared = try await withTaskCancellationHandler { try await context.value } onCancel: { context.cancel() }
        try Task.checkCancellation()
        stage("Codex · ревью изменений")
        let response = try await analysis.runInBackground(prepared.input, provider: .codex, settings: settings)
        try Task.checkCancellation()
        stage("Сохранение ИИ-ревью")
        guard let destination = MacroReleaseDiagnostics.Artifact.agentReview.destination(in: output) else {
            throw MacroBranchAgentReview.Failure.cannotSave
        }
        do { try Data(review.report(response, coverage: prepared.coverage).utf8).write(to: destination, options: .atomic) }
        catch { throw MacroBranchAgentReview.Failure.cannotSave }
    }

    func savedMacroOutput(_ attemptID: UUID) -> URL {
        MacroReleaseDiagnostics.output(in: history.directory, attemptID: attemptID)
    }

    /// Watch or submit the exact attempt through the native build ledger. An absent restored record never means success.
    private func waitForMacroIOSBuild(_ attempt: MacroPreviewModel.BuildAttempt, profile: ProfileSnapshot, admit: Bool) async throws -> MacroPreviewModel.BuildStepResult {
        try Task.checkCancellation()
        if admit, builds.activity(attempt.id) == nil {
            do {
                guard activeProfile == profile, attempt.parameters.isMacroIOSBuild(from: profile.profile),
                      attempt.project.appleTarget == profile.profile.appleTarget else { throw BuildError.context }
                try profileStore.verify(profile)
                _ = try await builds.submit(id: attempt.id, project: attempt.project, parameters: attempt.parameters,
                                           source: "Макросы", sourceRequirement: .matching(attempt.sourceRevision),
                                           preserveProducts: attempt.preserveProducts == true)
            } catch {
                try Task.checkCancellation()
                if builds.activity(attempt.id) == nil {
                    let code = (error as? BuildError)?.rawValue ?? "unavailable"
                    return .init(id: attempt.id, status: .failed, exitCode: nil, issue: macroBuildPreflightIssue(code, attempt: attempt))
                }
            }
        }
        while true {
            try Task.checkCancellation()
            guard let record = builds.activity(attempt.id), record.project == attempt.project, record.parameters == attempt.parameters,
                  record.profileID == profile.id, record.profileRevision == profile.revision,
                  record.sourceProvenance?.admitted == attempt.sourceRevision else {
                return .init(id: attempt.id, status: .unknown, exitCode: nil, message: "Результат попытки сборки не подтверждён.")
            }
            if !record.status.isPending {
                let issue: MacroPreviewModel.BuildIssue?
                if record.status == .failed {
                    if record.processOutcome == "outcomeUnobserved" {
                        return .init(id: attempt.id, status: .unknown, exitCode: nil, message: "Mimic потерял связь с процессом сборки. Проверьте её результат.")
                    }
                    if record.processOutcome == "notStarted" || record.exitCode == nil && (record.signal ?? 0) == 0 {
                        issue = macroBuildPreflightIssue(record.errorCode ?? "unavailable", attempt: attempt)
                    } else {
                        issue = .compilerExit(record.exitCode, signal: record.signal)
                    }
                } else { issue = nil }
                let exitCode = issue?.outcome == .notStarted ? nil : record.exitCode.flatMap { $0 >= 0 ? $0 : nil }
                return .init(id: attempt.id, status: record.status, exitCode: exitCode,
                             message: issue == nil ? record.errorCode.map { text("build.error." + $0) } : nil, issue: issue)
            }
            try await Task.sleep(for: .milliseconds(150))
        }
    }

    /// Reconcile the saved task in its isolated checkout. Reopening Mimic cannot submit it again.
    private func recoverMacroBuildResource(_ recovery: MacroPreviewModel.ResourceRecoveryAttempt, build: MacroPreviewModel.BuildAttempt,
                                  profile: ProfileSnapshot, runID: UUID, admit: Bool) async throws -> MacroPreviewModel.ResourceRecoveryResult {
        typealias Result = MacroPreviewModel.ResourceRecoveryResult
        guard let requirement = recovery.requirement(in: profile) else { throw BuildError.context }
        let project = build.project
        let name = MacroPreviewModel.BuildIssue.resourceName(requirement.title)
        let execution = ProfileExecution(snapshot: profile, actionID: requirement.recoveryActionID, parameters: requirement.recoveryParameters)
        func result(_ status: Result.Status, _ message: String) -> Result {
            .init(id: recovery.id, resourceID: recovery.resourceID, name: name, status: status, message: message)
        }
        func inspect() async -> BuildResourceCheck? {
            await Task.detached { BuildResourceInspector.inspect([requirement], project: project, platform: .ios) }.value.checks.first
        }
        func verifiedResult(_ check: BuildResourceCheck?) -> Result {
            let version = check?.expectedVersion.map { " Требуется версия \($0)." } ?? ""
            switch check?.status {
            case .ready:
                let verifiedVersion = check?.expectedVersion.map { " Подтверждена версия \($0)." } ?? ""
                return result(.restored, "\(name) доступна в копии макроса." + verifiedVersion)
            case .stale: return result(.failed, "В копии макроса установлена другая версия \(name)." + version)
            case .missing: return result(.failed, "В копии макроса отсутствуют файлы \(name)." + version)
            case .modified: return result(.failed, "В ресурсах \(name) есть локальные изменения.")
            default: return result(.failed, "Mimic не смог подтвердить версию \(name) в копии макроса." + version)
            }
        }

        try Task.checkCancellation()
        guard activeProfile == profile, (try? profileStore.verify(profile)) != nil else {
            return result(admit ? .failed : .unknown, "Восстановите доступ к доверенной ревизии профиля макроса.")
        }
        if admit, !records.contains(where: { $0.id == recovery.id }) {
            let revision = try? await Task.detached {
                try SourceRevisionReader.capture(path: project.path, exclusions: profile.profile.sourceExclusions ?? [])
            }.value
            try Task.checkCancellation()
            guard revision == build.sourceRevision else {
                return result(.failed, "Исходники в копии макроса изменились. Запустите новый прогон.")
            }
            let check = await inspect()
            try Task.checkCancellation()
            guard activeProfile == profile else { return result(.failed, "Доверенный профиль макроса изменился.") }
            guard check?.canRecover == true else { return verifiedResult(check) }
            let admitted = await withCheckedContinuation { continuation in
                requestProfile(execution: execution, expected: project, recordID: recovery.id, reveal: false,
                               navigate: false, macroRunID: runID) { continuation.resume(returning: $0) }
            }
            if admitted == nil, !records.contains(where: { $0.id == recovery.id }) {
                return result(.failed, "Mimic не смог запустить восстановление \(name) в сохранённой копии.")
            }
        }
        while true {
            try Task.checkCancellation()
            guard let record = records.first(where: { $0.id == recovery.id }),
                  record.project == project, record.profileExecution == execution else {
                return result(.unknown, "Результат восстановления \(name) не подтверждён.")
            }
            if record.status == .queued || record.status == .running || agentMetadataPending.contains(record.id) {
                try await Task.sleep(for: .milliseconds(150))
                continue
            }
            try await historyPersistence.flush()
            try Task.checkCancellation()
            if record.status == .succeeded || record.status == .failed && record.exitCode == 0 && (record.signal ?? 0) == 0 {
                let verification = verifiedResult(await inspect())
                if record.status == .failed, verification.status == .restored {
                    return result(.failed, "Первая проверка \(name) после восстановления завершилась ошибкой. Сверьте ресурсы ещё раз.")
                }
                return verification
            }
            if let code = record.exitCode, code > 0 {
                return result(.failed, "Восстановление \(name) завершилось с кодом \(code).")
            }
            if record.status == .interrupted {
                return result(.unknown, "Mimic потерял связь с восстановлением \(name).")
            }
            return result(.failed, "Восстановление \(name) не завершилось успешно.")
        }
    }

    private func macroBuildPreflightIssue(_ code: String, attempt: MacroPreviewModel.BuildAttempt) -> MacroPreviewModel.BuildIssue {
        let resource = code == BuildError.resourcesRequired.rawValue
            ? cachedBuildResources(project: attempt.project, platform: .ios).blocker : nil
        return .beforeStart(code, resource: resource)
    }

    /// Menu-bar and auxiliary windows still refresh, without invalidating the retained panel documents.
    private func scheduleStateChange() {
        presentationRevision &+= 1
        guard !stateChangeQueued else { return }
        stateChangeQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.stateChangeQueued = false; self.stateChanged?()
        }
    }
    var bootedSimulators: [SimulatorDevice] { self.orderedSimulators.filter(\.isBooted) }
    var selectedSimulator: SimulatorDevice? {
        let booted = self.bootedSimulators
        let selected = self.selectedSimulatorIDs[self.simulatorDeveloper]
        return booted.first { $0.id.uuidString == selected } ?? booted.first
    }

    /// Selecting a device changes presentation only; it never starts or shuts down a device.
    func selectSimulator(_ device: SimulatorDevice) {
        guard !self.simulatorDeveloper.isEmpty, self.simulators.contains(where: { $0.id == device.id && $0.isBooted }) else { return }
        self.simulatorBuildDestination = nil
        self.rememberSimulator(device.id, developer: self.simulatorDeveloper)
    }

    private func rememberSimulator(_ id: UUID, developer: String) {
        let selected = id.uuidString
        guard !developer.isEmpty, self.selectedSimulatorIDs[developer] != selected else { return }
        self.selectedSimulatorIDs[developer] = selected
        self.defaults.set(self.selectedSimulatorIDs, forKey: "selectedSimulatorIDs")
    }
    var bootstrapStage: String? { self.bootstrapProgress.stage.map { text("stage." + $0.rawValue) } }
    var bootstrapRecord: TaskRecord? {
        if let id = launchState.taskID, let record = records.first(where: { $0.id == id && $0.action == .bootstrap }) { return record }
        if let live = records.first(where: { $0.action == .bootstrap && ($0.status == .running || $0.status == .queued) }) { return live }
        return self.records.last { $0.action == .bootstrap && $0.project.path == self.selectedProjectPath }
    }

    /// Active tasks retain their original options; new launches use the script defaults.
    var bootstrapDisplayedOptions: BootstrapOptions {
        if self.requestingBootstrap, let activity = self.quickBootstrapActivity { return activity.request.options }
        if let record = self.bootstrapRecord, record.status == .queued || record.status == .running { return record.options }
        return self.bootstrapOptions
    }

    var bootstrapDisplayedProject: ProjectContext? {
        if self.requestingBootstrap, let activity = self.quickBootstrapActivity { return activity.request.project }
        if let record = self.bootstrapRecord, record.status == .queued || record.status == .running { return record.project }
        return self.project
    }

    var bootstrapLocked: Bool { self.mintRecoveryRequest != nil || self.requestingBootstrap || (self.bootstrapRecord.map { $0.status == .running || $0.status == .queued } ?? false) }
    var bootstrapIsBlocked: Bool {
        if case .blockedByXcode = self.launchState { return true }
        return false
    }

    var canOpenXcode: Bool {
        self.activeRecord?.requiresXcodeQuit != true && self.launchState.taskID.flatMap { id in self.records.first { $0.id == id } }?.requiresXcodeQuit != true
    }

    func selectBootstrapPlatform(_ platform: BootstrapPlatform) {
        guard !self.bootstrapLocked, !self.switchingBranch else { return }
        self.bootstrapOptions = BootstrapOptions.standard(platform: platform)
    }

    func retryBootstrap(id: UUID) { self.launchPreparation.retry(id: id) }
    func activateBlockingXcode() { self.launchPreparation.activateXcode() }
    var pendingCount: Int { self.records.filter { $0.status == .queued }.count }
    var selectedRecord: TaskRecord? { self.records.first { $0.id == self.selectedTaskID } }
    var helper: URL { self.taskHostURL }
    private static func resolveHelper() -> URL {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/TaskHost")
        if FileManager.default.isExecutableFile(atPath: bundled.path) { return bundled }
        return URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("TaskHost")
    }

    var adapter: URL { URL(fileURLWithPath: "/nonexistent/mimic-profile-adapter") }
    var summary: ActivitySummary { ActivitySummary(records: self.records, path: self.selectedProjectPath) }
    var activeRecord: TaskRecord? { self.records.first { $0.status == .running } }

    // MARK: - Panel pages and inline navigation

    /// Retains the home document and its disclosure state; navigation never owns running work.
    func openSettings(group: SettingsGroup? = nil, source: MimicMotionSource = .current) {
        self.navigationSource = source
        self.simulatorBuildDestination = nil
        self.releasePanelFocus?()
        self.terminalFocusTaskID = nil; self.analysisEditorFocusTaskID = nil
        self.cancelPanelScroll(); self.settingsScroll.cancel()
        AIUsageTrendPopoverController.dismissAll()
        self.panelPage = .settings
        if settingsGroup == nil { settingsGroup = .application }
        if let group {
            self.settingsGroup = group
            self.settingsScroll.begin(target: "settings.top", source: source)
        }
    }

    func toggleSettings(source: MimicMotionSource = .current) {
        if self.panelPage == .settings { self.returnHome(source: source) }
        else { self.openSettings(source: source) }
    }

    /// Back restores the retained scroll position without issuing a new reveal request.
    func returnHome(source: MimicMotionSource = .current) {
        self.navigationSource = source
        self.releasePanelFocus?()
        self.terminalFocusTaskID = nil; self.analysisEditorFocusTaskID = nil
        self.cancelPanelScroll(); self.settingsScroll.cancel()
        self.panelPage = .home
    }

    func toggleSettingsGroup(_ group: SettingsGroup, source: MimicMotionSource = .current) {
        self.openSettings(group: group, source: source)
    }

    /// Opening and collapsing areas never invalidate drafts or cancel work.
    func toggleSection(_ section: PanelSection, source: MimicMotionSource = .current) {
        self.navigationSource = source; self.releasePanelFocus?()
        if self.panelPage == .home, self.expandedSection == section {
            self.expandedSection = nil; self.terminalFocusTaskID = nil; self.analysisEditorFocusTaskID = nil
        } else { self.revealSection(section, source: source) }
    }

    func revealSection(_ section: PanelSection, source: MimicMotionSource = .current) {
        self.navigationSource = source; self.releasePanelFocus?()
        self.terminalFocusTaskID = nil; self.analysisEditorFocusTaskID = nil
        if self.panelPage != .home { self.returnHome(source: source) }
        self.expandedSection = section
        self.scrollPanel(to: section.scrollID, source: source)
    }

    /// Inspect an exact remote run without changing checkout admission or local Git state.
    func showCI(_ summary: CICompactSummary) {
        guard let state = self.ciMonitor.state(for: summary) else { return }
        self.ciPresentedState.setVisible(false)
        self.ciInspection = summary
        self.panelLayout.expanded = .ci
        self.revealSection(.ci)
        self.showPanel?()
        state.setVisible(true); state.setFeedPresented(true)
        if let id = summary.pipelineID { state.revealPipeline(id) }
    }

    func clearCIInspection() {
        self.ciPresentedState.setVisible(false); self.ciInspection = nil
        self.ci.setVisible(self.panelVisible)
    }

    func scrollPanel(to target: String, source: MimicMotionSource = .current) {
        self.panelScroll.begin(target: target, source: source)
    }

    /// Manual scrolling invalidates queued reveals and their last target.
    @discardableResult func cancelPanelScroll() -> Bool { self.panelScroll.cancel() }

    func openTool(_ action: MimicAction, source: MimicMotionSource = .current) {
        self.navigationSource = source
        if action.isCleanup, let tool = ProjectTool(rawValue: action.rawValue) {
            self.openProjectTool(tool, source: source)
            return
        }
        if action == .bootstrap {
            self.panelLayout.expanded = .bootstrap
            if self.panelPage != .home { self.returnHome(source: source) }
            self.releasePanelFocus?()
            self.expandedSection = nil; self.terminalFocusTaskID = nil; self.analysisEditorFocusTaskID = nil
            self.scrollPanel(to: "section.bootstrap", source: source)
        } else { self.revealSection(.tool(action), source: source) }
    }

    var filteredTaskRecords: [TaskRecord] {
        self.records.reversed().filter { record in
            let matchesState = self.taskFilter == .all || (self.taskFilter == .active && (record.status == .running || record.status == .queued)) || (self.taskFilter == .failed && (record.status == .failed || record.status == .interrupted))
            let content = [taskResultTitle(record), text(record.action.titleKey), record.project.path, record.project.branch,
                           record.generation?.name ?? "", record.simulator?.name ?? ""].joined(separator: " ")
            return matchesState && (self.taskSearch.isEmpty || content.localizedCaseInsensitiveContains(self.taskSearch))
        }
    }

    func toggleHistory(source: MimicMotionSource = .current) {
        if self.panelPage == .home, self.expandedSection == .tasks { self.toggleSection(.tasks, source: source) }
        else { self.showHistory(source: source) }
    }

    /// All entry points select the original task in the same panel. Terminal focus is explicit.
    func showHistory(id: UUID? = nil, focusTerminal: Bool = false, source: MimicMotionSource = .current) {
        self.navigationSource = source
        var selected = id ?? self.selectedTaskID
        if let candidate = selected, !self.filteredTaskRecords.contains(where: { $0.id == candidate }) {
            if id != nil { self.taskSearch = ""; self.taskFilter = .all }
            else { selected = nil }
        }
        self.builds.selectedID = nil
        self.revealSection(.tasks, source: source)
        if let id { self.revealHistoryEntry(id) }
        else if !self.visibleTaskHistory.contains(where: { $0.id == selected }) {
            selected = nil
        }
        self.selectedTaskID = selected
        if let selected {
            if focusTerminal, let record = self.selectedRecord, record.status != .queued,
               self.terminalAvailable(for: record),
               record.action == .bootstrap || (record.status != .failed && record.status != .interrupted && (!record.metadataOnly || record.status == .running)) {
                self.terminalFocusTaskID = selected; self.terminalFocusRequest = UUID()
                self.scrollPanel(to: "terminal." + selected.uuidString, source: source)
            } else { self.scrollPanel(to: "task." + selected.uuidString, source: source) }
        }
        self.unreadFailure = false; self.showPanel?()
    }

    func toggleTask(_ id: UUID, source: MimicMotionSource = .current) {
        self.navigationSource = source; self.releasePanelFocus?()
        self.terminalFocusTaskID = nil; self.analysisEditorFocusTaskID = nil
        self.builds.selectedID = nil
        self.selectedTaskID = self.selectedTaskID == id ? nil : id
        if self.selectedTaskID != nil { self.scrollPanel(to: "task." + id.uuidString, source: source) }
    }

    func showBuildResult(_ id: UUID) {
        guard builds.revealHistoryRecord(id) else { return }
        selectedTaskID = nil; taskSearch = ""; taskFilter = .all
        revealSection(.tasks); revealHistoryEntry(id); builds.selectedID = id
        scrollPanel(to: "build." + id.uuidString); showPanel?(); builds.markResultViewed(id)
    }
    func toggleBuild(_ id: UUID) {
        selectedTaskID = nil; releasePanelFocus?(); builds.selectedID = builds.selectedID == id ? nil : id
        if builds.selectedID != nil { scrollPanel(to: "build." + id.uuidString); builds.markResultViewed(id) }
    }
    var filteredBuildRecords: [BuildActivity] {
        builds.records.reversed().filter { record in
            let state = taskFilter == .all || taskFilter == .active && record.status.isPending || taskFilter == .failed && [.failed, .interrupted, .unknown].contains(record.status)
            return state && (taskSearch.isEmpty || (buildTitle(record) + record.project.path + record.project.branch + record.parameters.scheme).localizedCaseInsensitiveContains(taskSearch))
        }
    }

    // MARK: - Combined history window

    var taskHistory: [TaskHistoryEntry] {
        (self.filteredTaskRecords.map(TaskHistoryEntry.local) + self.filteredBuildRecords.map(TaskHistoryEntry.build))
            .sorted { $0.date > $1.date }
    }
    var visibleTaskHistory: [TaskHistoryEntry] { Array(self.taskHistory.prefix(self.taskHistoryLimit)) }
    var hasMoreTaskHistory: Bool { self.taskHistory.count > self.taskHistoryLimit }

    func showMoreTaskHistory() {
        guard self.hasMoreTaskHistory else { return }
        self.taskHistoryLimit += 3
    }

    private func resetTaskHistory() {
        self.taskHistoryLimit = 2
        let visible = Set(self.visibleTaskHistory.map(\.id))
        if let id = self.selectedTaskID, !visible.contains(id) {
            self.selectedTaskID = nil; self.terminalFocusTaskID = nil; self.analysisEditorFocusTaskID = nil
            self.releasePanelFocus?(); self.cancelPanelScroll()
        }
        if let id = self.builds.selectedID, !visible.contains(id) { self.builds.selectedID = nil; self.cancelPanelScroll() }
    }

    /// Explicit navigation exposes whole pages before the scroll driver seeks the original row.
    private func revealHistoryEntry(_ id: UUID) {
        guard let index = self.taskHistory.firstIndex(where: { $0.id == id }), index >= self.taskHistoryLimit else { return }
        self.taskHistoryLimit = 2 + ((index - 2) / 3 + 1) * 3
    }

    // MARK: - Project discovery

    var canSelectProject: Bool { !self.admissionsClosed && !self.switchingBranch && !self.builds.hasPending && !self.simulatorScreen.hasPending }

    func chooseProject() {
        guard self.canSelectProject else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = false
        if panel.runModal() == .OK, let path = panel.url?.path { self.addProject(path: path) }
    }

    func addProject(path: String) {
        guard self.canSelectProject else { return }
        let target = self.activeProfile?.profile.appleTarget
        Task {
            let found = await Task.detached { try? EnvironmentInspector.project(path: path, appleTarget: target) }.value
            guard let found, !self.builds.hasPending && !self.simulatorScreen.hasPending, !self.switchingBranch else { self.message = text("project.invalid"); return }
            if !self.projects.contains(where: { $0.path == found.path }) { self.projects.append(found) }
            self.selectedProjectPath = found.path; self.saveProjects(); self.refresh()
            self.updateCIContext()
        }
    }

    func selectProject(_ project: ProjectContext) {
        guard self.canSelectProject else { return }
        self.branchListTask?.cancel()
        self.loadingOriginBranches = false; self.originBranchesUnavailable = false
        self.selectedProjectPath = project.path; self.branchRevision = UUID(); self.branchListRevision = UUID(); self.loadingBranches = false; self.branchError = ""; self.localBranches = []
        self.saveProjects(); self.updateCIContext(); self.refresh()
    }

    // MARK: - Local branches and panel lifecycle

    func panelVisibilityChanged(_ visible: Bool) {
        self.panelVisible = visible
        self.ciPresentedState.setVisible(visible)
        if visible { self.refreshGit() }
        else {
            self.simulatorBuildDestination = nil
            self.cancelPanelScroll(); self.settingsScroll.cancel(); self.terminalFocusTaskID = nil; self.analysisEditorFocusTaskID = nil
        }
    }

    func refreshGit() {
        guard let current = self.project, !self.switchingBranch else { return }
        let revision = UUID(); self.branchRevision = revision
        Task {
            do {
                let snapshot = try await self.branchService.inspect(current)
                guard self.branchRevision == revision, self.selectedProjectPath == current.path, !self.switchingBranch else { return }
                self.applyGit(snapshot)
            } catch {
                guard self.branchRevision == revision, self.selectedProjectPath == current.path else { return }
                self.gitSummary = nil; self.branchError = self.branchErrorText(error)
            }
        }
    }

    func loadBranches() {
        guard let current = self.project, !self.loadingBranches, !self.switchingBranch else { return }
        self.branchListTask?.cancel()
        self.loadingBranches = true; self.branchError = ""
        self.refreshBranchQueueHistory()
        self.loadingOriginBranches = false; self.originBranchesUnavailable = false
        let revision = UUID(); self.branchListRevision = revision
        self.branchListTask = Task { [weak self, branchService] in
            defer {
                if let self, self.branchListRevision == revision {
                    self.loadingBranches = false; self.loadingOriginBranches = false; self.branchListTask = nil
                }
            }
            let cached: [LocalBranch]
            do {
                async let inspection = branchService.inspect(current)
                cached = try await branchService.branches(current)
                let snapshot = try await inspection
                guard let self, self.branchListRevision == revision, self.selectedProjectPath == current.path, !self.switchingBranch else { return }
                self.applyGit(snapshot); self.localBranches = cached.filter { !$0.isRemote }
                self.loadingOriginBranches = true; self.loadingBranches = false
            } catch {
                if let self, self.branchListRevision == revision, self.selectedProjectPath == current.path {
                    self.branchError = self.branchErrorText(error)
                }
                return
            }

            // Origin may be slow or offline. Local choices remain actionable during this read.
            do {
                let advertised = try await branchService.originBranches(current)
                guard let self, self.branchListRevision == revision, self.selectedProjectPath == current.path else { return }
                self.localBranches = LocalBranch.merging(cached, with: advertised)
            } catch {
                guard let self, self.branchListRevision == revision, self.selectedProjectPath == current.path, !Task.isCancelled else { return }
                self.localBranches = LocalBranch.merging(cached, with: cached.filter(\.isRemote))
                self.originBranchesUnavailable = true
            }
        }
    }

    /// Close the picker at admission; the header owns progress, completion and recovery.
    @discardableResult
    func switchBranch(_ name: String) -> Bool {
        guard let current = self.project else { self.branchError = BranchSwitchBlocker.unavailable.message; return false }
        do {
            if current.branch != name { _ = try self.startBranchSwitch(name, project: current, requestID: UUID()) }
            self.branchError = ""
            if self.expandedSection == .branches { self.expandedSection = nil }
            return true
        } catch { self.branchError = self.branchErrorText(error); return false }
    }

    func openBranchConflictChat(_ id: UUID) async throws {
        let op = try self.branchSwitch.operation(id)
        if op.phase == .rebaseConflict { try self.requireBranchSwitchAdmission(for: op.source, requiresSnapshot: false) }
        try await self.branchSwitch.openChat(id)
    }

    private func refreshBranchQueueHistory() {
        guard !builds.queueHistoryReady, !admissionsClosed, branchHistoryRecovery == nil else { return }
        branchHistoryRecovery = Task { [weak self, builds] in
            defer { self?.branchHistoryRecovery = nil }
            do { try await builds.recoverQueueHistory() }
            catch is CancellationError { }
            catch { self?.branchError = text("history.error") }
        }
    }

    private func requireBranchSwitchAdmission(for project: ProjectContext, requiresSnapshot: Bool) throws {
        guard let blocker = self.branchSwitchBlocker(for: project, requiresSnapshot: requiresSnapshot) else { return }
        if blocker == .checking { self.refreshBranchQueueHistory() }
        throw blocker
    }

    /// Native and panel entrypoints reserve the existing checkout gate before starting any Git step.
    @discardableResult
    func startBranchSwitch(_ name: String, project: ProjectContext, requestID: UUID, threadID: String? = nil) throws -> BranchSwitchOperation {
        if let old = try? self.branchSwitch.operation(requestID) {
            guard old.source == project, old.selectionID == name, old.sourceThreadID == threadID else { throw BranchSwitchError.context }
            return old
        }
        try self.requireBranchSwitchAdmission(for: project, requiresSnapshot: threadID == nil)
        guard self.checkoutGate.beginSwitch(records: self.records, preparing: self.preparing) else { throw BranchSwitchBlocker.tasks }
        do { return try self.branchSwitch.start(id: requestID, project: project, target: name, threadID: threadID) }
        catch { self.checkoutGate.finishSwitch(); throw error }
    }

    /// Release has its own human confirmation but uses the same admission gate and queue as ordinary switching.
    @discardableResult func releaseBranchWorktree(_ id: UUID, token: UUID, confirmed: Bool) throws -> BranchSwitchOperation {
        let op = try self.branchSwitch.operation(id)
        guard confirmed, op.worktreeRelease?.token == token else { throw BranchSwitchError.releaseConfirmation }
        if op.worktreeRelease?.released == true || self.branchSwitch.releasingOperationID == id { return op }
        try self.requireBranchSwitchAdmission(for: op.source, requiresSnapshot: false)
        if let path = op.worktreeRelease?.path, self.ciRepair.sessions.contains(where: {
            $0.worktree == path && (!["pushed", "noChanges", "analyzed", "cancelled"].contains($0.stage) || self.ciRepair.busy.contains($0.id))
        }) { throw BranchSwitchBlocker.tasks }
        guard self.checkoutGate.beginSwitch(records: self.records, preparing: self.preparing) else { throw BranchSwitchBlocker.tasks }
        do { return try self.branchSwitch.releaseWorktree(id, token: token, confirmed: confirmed) }
        catch { self.checkoutGate.finishSwitch(); throw error }
    }

    func archiveBranchWorktree(_ id: UUID) async throws {
        let op = try self.branchSwitch.operation(id)
        if op.worktreeRelease?.archived == true { return }
        try self.requireBranchSwitchAdmission(for: op.source, requiresSnapshot: false)
        guard self.checkoutGate.beginSwitch(records: self.records, preparing: self.preparing) else { throw BranchSwitchBlocker.tasks }
        do { try await self.branchSwitch.archiveWorktree(id) }
        catch { self.checkoutGate.finishSwitch(); throw error }
        self.checkoutGate.finishSwitch()
    }

    private func branchSwitchChanged() {
        let pending = self.branchSwitch.hasPending || self.branchSwitch.isExecuting
        if pending, !self.switchingBranch {
            if !self.checkoutGate.isSwitching { _ = self.checkoutGate.beginSwitch(records: self.records, preparing: self.preparing) }
            self.switchingBranch = true
            self.branchRevision = UUID(); self.projectRevision = UUID(); self.readinessRevision = UUID()
            self.invalidateGeneration()
        }
        if !self.branchSwitch.isArchiving, !self.branchSwitch.isManagingPausedRebase,
           let op = self.branchSwitch.operations.last, op.didSwitch, op.phase != .needsReview, (pending || self.switchingBranch), let sha = op.resultSHA,
           let index = self.projects.firstIndex(where: { $0.path == op.source.path }) {
            self.projects[index].branch = op.target; self.projects[index].commit = sha; self.saveProjects()
        }
        self.objectWillChange.send()
        if !pending, self.switchingBranch {
            self.switchingBranch = false; self.checkoutGate.finishSwitch()
            if self.stoppingForExit { self.finishExitIfReady() }
            else { self.refresh(); self.startNext() }
        }
    }

    private func branchErrorText(_ error: any Error) -> String {
        switch error {
        case let blocker as BranchSwitchBlocker: blocker.message
        case let error as BranchSwitchError: text("branch.error." + String(describing: error))
        case BranchError.dirty: text("branch.dirty")
        case BranchError.operation: text("branch.operation")
        case BranchError.missing: text("branch.missing")
        case BranchError.timeout: text("branch.timeout")
        case let BranchError.command(output): output
        default: text("branch.error")
        }
    }

    private func applyGit(_ snapshot: GitCheckoutState) {
        guard let index = self.projects.firstIndex(where: { $0.path == snapshot.project.path }) else { return }
        let changed = !QueuePolicy.matches(self.projects[index], request: snapshot.project)
        if changed {
            self.projectRevision = UUID(); self.readinessRevision = UUID(); self.checking = false
            self.invalidateGeneration()
        }
        self.projects[index] = snapshot.project; self.gitSummary = snapshot.summary; self.hasGitOperation = snapshot.hasOperation
        self.saveProjects(); self.updateCIContext()
        if changed, !self.switchingBranch { self.checkReadiness() }
    }

    private func updateCIContext() {
        self.synchronizeSimulatorContext()
        self.ciSettings.selectCheckout(self.selectedProjectPath)
        self.ciMonitor.setDesktop(self.project.flatMap { project in self.ciSettings.connection.map { CIContext(project: project, connection: $0) } })
        self.ciPresentedState.setVisible(self.panelVisible)
    }

    func refresh() {
        guard let current = project, !self.switchingBranch, !self.builds.hasPending && !self.simulatorScreen.hasPending else { return }
        let revision = UUID(); projectRevision = revision
        self.diagnostic = text("diagnostic.loading"); self.checking = true; self.readiness = [:]; self.gitSummary = nil; self.invalidateGeneration()
        // Device discovery depends on checkout/Xcode, not the Git revision of the full diagnostic.
        self.refreshSimulators()
        Task {
            let result = await self.inspectProject(current)
            guard self.projectRevision == revision else { return }
            // Polling may have refreshed this checkout's identity while diagnostics were suspended.
            // This request still owns `checking`, but its old result cannot replace the fresh context.
            guard self.project == current else {
                self.checking = false; self.diagnostic = text("checkout.changed"); self.refreshGit(); return
            }
            if let updated = result.0, let index = projects.firstIndex(where: { $0.path == current.path }) {
                self.projects[index] = updated; self.diagnostic = result.1.joined(separator: "\n"); self.gitSummary = result.2; self.saveProjects()
            } else { self.diagnostic = text("project.invalid") }
            self.checking = false; self.checkReadiness(); self.preloadBuildCatalogue()
            self.refreshGit()
        }
    }

    func chooseXcode() {
        guard let current = project, !self.switchingBranch else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.canChooseFiles = true; panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url {
            let developer = url.appendingPathComponent("Contents/Developer").path
            guard FileManager.default.fileExists(atPath: developer + "/usr/bin/xcodebuild"), let index = projects.firstIndex(where: { $0.path == current.path }) else { self.message = text("xcode.invalid"); return }
            self.projects[index].developerDirectory = developer; self.saveProjects(); self.refresh()
        }
    }

    func resetXcode() {
        guard !self.builds.hasPending && !self.simulatorScreen.hasPending, !self.switchingBranch else { return }
        if let index = projects.firstIndex(where: { $0.path == selectedProjectPath }) { self.projects[index].developerDirectory = nil; self.saveProjects(); self.refresh() }
    }

    func saveProjects() {
        if let data = try? JSONEncoder().encode(projects) { self.defaults.set(data, forKey: "projects") }
        self.defaults.set(self.selectedProjectPath, forKey: "selectedProject")
    }

    // MARK: - Tool readiness and Generation preview

    var hasCompatibleProfile: Bool { self.activeProfile?.profile.schemaVersion == 2 && self.activeProfile?.profile.interface != nil }

    func profileExecution(_ action: MimicAction, options: BootstrapOptions? = nil, generation: GenerationRequest? = nil, preview: Bool = false) throws -> ProfileExecution {
        guard let snapshot = self.activeProfile, hasCompatibleProfile else { throw ProfileError.interface }
        let role: ProfileToolRole
        switch action {
        case .bootstrap: role = .bootstrap
        case .localization: role = .localization
        case .proto: role = .protocols
        case .format: role = .format
        case .fullCleanup: role = .fullCleanup
        case .derivedDataCleanup: role = .derivedDataCleanup
        case .generation:
            switch generation?.kind ?? generatorKind { case .ui: role = .generateUI; case .module: role = .generateModule; case .feature: role = .generateFeature }
        default: throw ProfileError.action
        }
        let values: [ProfileFormField: String] = action == .bootstrap ? (options ?? bootstrapOptions).profileValues : action == .generation ? [.name: generation?.name ?? generatorName] : [:]
        let execution = try snapshot.execution(role: role, values: values, preview: preview)
        if let generation, !preview {
            var values = execution.parameters; values["expectedDigest"] = generation.digest
            return ProfileExecution(snapshot: snapshot, actionID: execution.actionID, parameters: values)
        }
        return execution
    }

    func checkReadiness() {
        guard let current = project else { return }
        self.readiness = [:]; self.checking = false
        // Simulator commands use the selected Xcode directly, independently of profile tool bindings.
        let simulatorMissing = EnvironmentInspector.missing(action: .simulatorBoot, options: self.bootstrapOptions, project: current, environment: EnvironmentInspector.environment(project: current))
        self.readiness[.simulatorBoot] = simulatorMissing; self.readiness[.simulatorShutdown] = simulatorMissing
        for action in [MimicAction.bootstrap, .localization, .proto, .format, .generation, .fullCleanup, .derivedDataCleanup] {
            do {
                let execution = try self.profileExecution(action, preview: action == .generation)
                let missing = execution.missingTools(project: current)
                self.readiness[action] = missing
            } catch { self.readiness[action] = hasCompatibleProfile && action == .generation ? [] : [text("profile.action.required")] }
        }
    }

    func invalidateGeneration() {
        self.profilePreviews = self.profilePreviews.filter { $0.key.contains("|") }
        self.generationPreviewID = nil
        self.generationRevision = UUID(); self.generationPlan = nil; self.generationError = ""; self.planningGeneration = false; self.previewProjectPath = nil
    }

    func previewGeneration() {
        guard GenerationRequest.validName(generatorName), !planningGeneration else { return }
        do {
            let execution = try profileExecution(.generation, preview: true)
            let previewID = UUID(); self.generationPreviewID = previewID
            self.planningGeneration = true; self.generationPlan = nil; self.generationError = ""
            self.requestProfile(execution: execution, recordID: previewID, reveal: false, navigate: false) { record in
                guard self.generationPreviewID == previewID else { return }
                if record == nil { self.planningGeneration = false; self.generationError = self.message }
            }
        } catch { self.generationError = text("profile.action.required") }
    }

    func generateFromPreview() {
        guard let plan = generationPlan, plan.canGenerate, previewProjectPath == selectedProjectPath else { return }
        let request = GenerationRequest(kind: generatorKind, name: generatorName, digest: plan.digest)
        self.launchTool(.generation, generation: request)
    }

    // MARK: - Simulator presentation and discovery

    var simulatorPresentation: SimulatorPresentation {
        self.simulatorPanel.presentation
    }
    var simulatorCatalogPage: SimulatorCatalogPage {
        SimulatorCatalogPage(devices: self.simulatorPresentation.catalog(filter: self.simulatorFilter, search: self.simulatorSearch), index: self.simulatorPageIndex)
    }
    func moveSimulatorPage(by offset: Int) {
        let page = self.simulatorCatalogPage
        self.simulatorPageIndex = min(max(0, page.index + offset), page.count - 1)
    }
    var simulatorStale: Bool { !self.simulatorError.isEmpty }

    /// The reveal and any refresh already in progress share one catalogue result.
    private func showSimulatorAfterBuild(_ record: BuildActivity) {
        guard self.project == record.project else { return }
        self.synchronizeSimulatorContext()
        self.simulatorBuildDestination = UUID(uuidString: record.parameters.destinationID).map {
            (record.project, record.selectedDeveloperDirectory ?? record.project.developerDirectory, $0)
        }
        self.revealSection(.simulators)
        self.showPanel?()
        if self.panelLayout.expanded == .simulators { self.refreshSimulators() }
        else { self.panelLayout.expanded = .simulators }
    }

    private func finishSimulatorBuildReveal() {
        guard let destination = self.simulatorBuildDestination else { return }
        self.simulatorBuildDestination = nil
        guard self.project == destination.project, self.panelVisible, self.panelPage == .home,
              self.expandedSection == .simulators, self.panelLayout.expanded == .simulators,
              destination.developer == nil || destination.developer == self.simulatorDeveloper,
              let device = self.simulators.first(where: { $0.id == destination.deviceID && $0.isBooted }) else { return }
        self.selectSimulator(device)
    }

    /// Context changes invalidate data and automatic opens, without starting a parallel system query.
    private func synchronizeSimulatorContext() {
        let next = self.project
        guard self.simulatorContextProject?.path != next?.path || self.simulatorContextProject?.developerDirectory != next?.developerDirectory else { return }
        self.simulatorBuildDestination = nil
        self.simulatorContextProject = next; self.simulatorRevision = UUID()
        self.simulators = []; self.simulatorDeveloper = ""; self.simulatorError = ""
        self.simulatorPanel.physicalError = ""
        self.simulatorFailures = [:]; self.simulatorOpening = [:]
        self.simulatorRefreshRequested = self.simulatorRefreshTask != nil
    }

    func refreshSimulators(afterOperation: Bool = false) {
        self.synchronizeSimulatorContext()
        guard let current = self.project else { return }
        guard self.simulatorRefreshTask == nil else {
            if afterOperation { self.simulatorRefreshRequested = true }
            return
        }
        let revision = self.simulatorRevision
        self.loadingSimulators = true
        self.simulatorRefreshTask = Task { [weak self, simulatorServices] in
            let interval = FramePerformanceTrace.begin("Simulator catalogue")
            defer { FramePerformanceTrace.end("Simulator catalogue", interval) }
            let result: Result<SimulatorCatalogSnapshot, any Error>
            do { result = .success(try await simulatorServices.catalog(current)) }
            catch { result = .failure(error) }
            guard let self else { return }
            self.synchronizeSimulatorContext()
            if self.simulatorRevision == revision {
                switch result {
                case let .success(snapshot):
                    if self.simulatorDeveloper != snapshot.developer {
                        self.simulatorRevision = UUID(); self.simulatorFailures = [:]
                    }
                    // A CoreDevice failure retains disabled physical cards while simctl stays usable.
                    let retained = snapshot.physicalError.isEmpty || self.simulatorDeveloper != snapshot.developer ? [] : self.simulators.filter { $0.physical != nil }
                    self.simulatorPanel.apply(devices: snapshot.devices + retained, usage: self.simulatorUsage, developer: snapshot.developer)
                    self.simulatorPanel.physicalError = snapshot.physicalError
                    self.panelCondition("devices.catalogue", "panel.notice.devices", snapshot.physicalError, project: self.project)
                    self.simulatorError = ""
                    self.finishSimulatorBuildReveal()
                case .failure:
                    self.simulatorBuildDestination = nil
                    self.simulatorError = text("simulators.error")
                }
            }
            self.loadingSimulators = false; self.simulatorRefreshTask = nil
            if self.simulatorRefreshRequested {
                self.simulatorRefreshRequested = false
                self.refreshSimulators()
            }
        }
    }

    func forgetSimulator(_ device: SimulatorDevice) {
        self.simulatorUsage.forget(device.id, developer: self.simulatorDeveloper)
        self.usageStore.save(self.simulatorUsage)
    }

    func simulatorPendingRecord(_ device: SimulatorDevice) -> TaskRecord? {
        self.records.last { record in
            record.simulator?.id == device.id && record.project.path == self.project?.path &&
            record.selectedDeveloperDirectory == self.simulatorDeveloper && (record.status == .queued || record.status == .running)
        }
    }
    func simulatorBusy(_ device: SimulatorDevice) -> Bool {
        self.simulatorAdmissions[device.id].map { $0.project == self.project && $0.developer == self.simulatorDeveloper } == true ||
        self.simulatorOpening[device.id] != nil || self.simulatorPendingRecord(device) != nil
    }
    func simulatorFailure(_ device: SimulatorDevice) -> SimulatorPanelFailure? {
        if let failure = self.simulatorFailures[device.id] { return failure }
        guard let record = self.records.last(where: {
            $0.simulator?.id == device.id && $0.project.path == self.project?.path && $0.selectedDeveloperDirectory == self.simulatorDeveloper
        }), record.status == .failed, !self.simulatorDismissedFailures.contains(record.id) else { return nil }
        // A fresh catalogue can confirm recovery outside Mimic, without replaying the failed task.
        if record.action == .simulatorBoot && device.isBooted || record.action == .simulatorShutdown && device.state == "Shutdown" { return nil }
        return SimulatorPanelFailure(message: record.error ?? text("simulators.operation.error"), taskID: record.id, action: record.action)
    }
    func canActivateSimulator(_ device: SimulatorDevice) -> Bool {
        guard !self.admissionsClosed, !self.switchingBranch, !self.simulatorStale, !self.simulatorDeveloper.isEmpty,
              !self.simulatorBusy(device), self.simulators.contains(device) else { return false }
        if let physical = device.physical {
            return self.simulatorPanel.physicalError.isEmpty && device.isActive && PhysicalDeviceCatalog.viewingURL(physical.screenViewingURL?.absoluteString, deviceID: device.id) != nil
        }
        return device.isBooted || (device.state == "Shutdown" && self.readiness[.simulatorBoot] == [])
    }
    func activateSimulator(_ device: SimulatorDevice) {
        guard self.canActivateSimulator(device) else { return }
        if device.physical != nil || device.isBooted { self.openSimulator(device) }
        else { self.requestSimulator(.simulatorBoot, device: device) }
    }

    /// Repeat the failed intent from its device card, including a failed shutdown.
    func retrySimulatorFailure(_ device: SimulatorDevice) {
        guard let failure = self.simulatorFailure(device) else { return }
        if let action = failure.action { self.requestSimulator(action, device: device) }
        else { self.activateSimulator(device) }
    }

    /// Reserve before admission suspends so double clicks cannot enqueue the same device twice.
    func requestSimulator(_ action: MimicAction, device: SimulatorDevice) {
        guard action == .simulatorBoot || action == .simulatorShutdown,
              device.physical == nil,
              self.canActivateSimulator(device), let project = self.project,
              action == .simulatorBoot ? device.state == "Shutdown" : device.isBooted else { return }
        let operation = SimulatorPanelOperation(id: UUID(), device: device, action: action, project: project,
                                                developer: self.simulatorDeveloper, revision: self.simulatorRevision)
        self.simulatorFailures[device.id] = nil; self.simulatorAdmissions[device.id] = operation
        self.simulatorUIRequests[operation.id] = operation
        self.dismissSimulatorFailure(device)
        if action == .simulatorBoot { self.simulatorOpenRequests[operation.id] = operation }
        self.request(action, simulator: device, expected: project, recordID: operation.id, reveal: false, navigate: false) { [weak self] record in
            guard let self else { return }
            self.simulatorUIRequests[operation.id] = nil
            if self.simulatorAdmissions[device.id]?.id == operation.id { self.simulatorAdmissions[device.id] = nil }
            if record == nil {
                self.simulatorOpenRequests[operation.id] = nil
                if self.simulatorRevision == operation.revision {
                    self.simulatorFailures[device.id] = SimulatorPanelFailure(message: self.message.isEmpty ? text("simulators.operation.error") : self.message, taskID: nil, action: action)
                }
            }
        }
    }

    func openSimulator(_ device: SimulatorDevice) {
        guard device.physical == nil || self.canActivateSimulator(device),
              let current = self.project, !self.simulatorDeveloper.isEmpty, self.simulatorOpening[device.id] == nil else { return }
        let developer = self.simulatorDeveloper, revision = self.simulatorRevision, opening = UUID()
        self.simulatorOpening[device.id] = opening; self.simulatorFailures[device.id] = nil
        self.dismissSimulatorFailure(device)
        Task { [weak self, simulatorServices] in
            defer { if self?.simulatorOpening[device.id] == opening { self?.simulatorOpening[device.id] = nil } }
            guard let self, self.project == current, self.simulatorRevision == revision else { return }
            do {
                try await simulatorServices.open(device, developer)
                guard self.project == current, self.simulatorRevision == revision else { return }
                self.recordSimulatorUsage(device.id, developer: developer)
            } catch {
                if self.project == current, self.simulatorRevision == revision {
                    self.simulatorFailures[device.id] = SimulatorPanelFailure(message: text(device.physical == nil ? "simulators.open.error" : "devices.open.error") + " " + error.localizedDescription, taskID: nil, action: nil)
                    self.panelNotices.insert(.init("simulator.open", project: current, messageKey: "panel.notice.simulatorOpen"))
                }
            }
        }
    }

    func copyDeviceUDID(_ device: SimulatorDevice) {
        guard self.simulators.contains(where: { $0.id == device.id }), let physical = device.physical else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(physical.udid, forType: .string)
    }

    /// Only this request's successful completion can open a window in the unchanged context.
    func completeSimulatorOperation(_ record: TaskRecord, developer: String?) {
        let intent = self.simulatorOpenRequests.removeValue(forKey: record.id)
        guard record.action == .simulatorBoot, record.status == .succeeded,
              let device = record.simulator, let developer else { return }
        self.recordSimulatorUsage(device.id, developer: developer)
        guard let intent, intent.project == self.project, intent.revision == self.simulatorRevision,
              intent.developer == developer, !self.admissionsClosed else { return }
        self.openSimulator(device)
    }

    private func dismissSimulatorFailure(_ device: SimulatorDevice) {
        if let id = self.simulatorFailure(device)?.taskID { self.simulatorDismissedFailures.insert(id) }
    }

    private func recordSimulatorUsage(_ id: UUID, developer: String) {
        self.simulatorUsage.record(id, developer: developer); self.usageStore.save(self.simulatorUsage)
        self.rememberSimulator(id, developer: developer)
    }

    // MARK: - Task lifecycle

    /// Cleanup targets may be shared by every checkout. Prefer a running task when an older queue already contains several cleanups.
    var activeCleanup: TaskRecord? {
        let pending = self.records.filter { ($0.status == .running || $0.status == .queued) && $0.cleanupTool != nil }
        return pending.first { $0.status == .running } ?? pending.min { $0.createdAt < $1.createdAt } ?? self.cleanupAdmission
    }

    var canRequestQuickBootstrap: Bool {
        self.hasCompatibleProfile && self.canRequestQuickTask && !self.bootstrapLocked
    }

    var canRequestQuickCleanup: Bool {
        self.canRequestQuickTask && self.activeCleanup == nil
    }

    private var canRequestQuickTask: Bool {
        self.hasCompatibleProfile && self.project != nil && !self.admissionsClosed && !self.switchingBranch && self.checkoutGate.admissions == 0 && self.pendingCount < 100
    }

    func requestQuickCleanup(_ action: MimicAction) {
        guard action.isCleanup, self.canRequestQuickCleanup else { return }
        self.request(action, options: .standard(platform: .ios), quick: true)
    }

    /// Menu and main-card launches use the same unmodified Bootstrap CLI defaults.
    func requestQuickBootstrap(platform: BootstrapPlatform) {
        guard self.canRequestQuickBootstrap else { return }
        self.request(.bootstrap, options: .standard(platform: platform), quick: true, navigate: false)
    }

    func request(_ action: MimicAction, options: BootstrapOptions? = nil, generation: GenerationRequest? = nil, simulator: SimulatorDevice? = nil, quick: Bool = false, expected: ProjectContext? = nil, recordID: UUID = UUID(), reveal: Bool = true, navigate: Bool = true, completion: ((TaskRecord?) -> Void)? = nil) {
        if action != .simulatorBoot && action != .simulatorShutdown {
            do {
                let captured = options ?? self.bootstrapOptions
                guard action != .bootstrap || (!self.bootstrapLocked && captured.isValid) else { completion?(nil); return }
                let execution = try self.profileExecution(action, options: captured, generation: generation)
                self.requestProfile(execution: execution, expected: expected, recordID: recordID, quick: quick, reveal: reveal, navigate: navigate, completion: completion)
            } catch { self.message = text("profile.action.required"); completion?(nil) }
            return
        }
        guard action == .simulatorBoot || action == .simulatorShutdown || action.isCleanup else { completion?(nil); self.message = text("profile.action.required"); return }
        guard let current = project, !self.admissionsClosed, !self.switchingBranch else { completion?(nil); return }
        guard self.pendingCount < 100 else { self.message = text("queue.full"); completion?(nil); return }
        guard expected == nil || expected == current else { completion?(nil); return }
        let options = options ?? (action == .bootstrap ? .standard(platform: self.bootstrapOptions.platform) : self.bootstrapOptions)
        guard action != .bootstrap || (!self.bootstrapLocked && options.isValid) else { completion?(nil); return }
        guard self.checkoutGate.admitTask() else { completion?(nil); return }
        self.objectWillChange.send()
        if action == .bootstrap { self.requestingBootstrap = true }
        let navigationSource = MimicMotionSource.current
        var request = TaskRecord(id: recordID, action: action, project: current, options: options, generation: generation, simulator: simulator)
        if action == .bootstrap { self.quickBootstrapActivity = QuickBootstrapActivity(request: request) }
        Task {
            var admitted: TaskRecord?
            defer {
                completion?(admitted)
                if action == .bootstrap { self.requestingBootstrap = false }
                self.checkoutGate.finishAdmission(); self.objectWillChange.send()
                if self.stoppingForExit { self.finishExitIfReady() }
            }
            let checked: ProjectContext
            if action == .bootstrap {
                let admission = await self.inspectBootstrapAdmission(current, options)
                guard !self.admissionsClosed, self.quickBootstrapActivity?.request.status != .cancelled else { return }
                switch admission {
                case let .ready(project):
                    guard project.path == current.path, project.developerDirectory == current.developerDirectory else { self.rejectRequest("checkout.changed", quick: quick); return }
                    checked = project
                case let .failed(error): self.rejectRequest(error, quick: quick); return
                }
            } else {
                guard let project = try? await self.simulatorServices.inspect(current) else {
                    self.rejectRequest("project.invalid", quick: quick); return
                }
                checked = project
            }
            guard !self.admissionsClosed else { return }
            guard expected == nil || (checked == expected && self.project == current) else { self.rejectRequest("checkout.changed", quick: quick); return }
            guard self.pendingCount < 100 else { self.rejectRequest("queue.full", quick: quick); return }
            // Refresh Git metadata before queueing; retain the original request ID and options.
            if action == .bootstrap {
                request.project = checked
                self.quickBootstrapActivity?.request = request
                if let index = self.projects.firstIndex(where: { $0.path == current.path }), self.projects[index] == current {
                    self.projects[index] = checked
                    self.saveProjects(); self.updateCIContext()
                }
            }
            request.project = checked
            request.selectedDeveloperDirectory = checked.developerDirectory ?? EnvironmentInspector.capture("/usr/bin/xcode-select", ["-p"]).1
            if let operation = self.simulatorUIRequests[recordID] {
                guard operation.revision == self.simulatorRevision, operation.project == self.project,
                      operation.developer == request.selectedDeveloperDirectory else { self.message = text("simulators.changed"); return }
            }
            let record = request
            self.records.append(record); if navigate { self.selectedTaskID = record.id }; self.persist()
            do { try await self.historyPersistence.flush() }
            catch { self.records.removeAll { $0.id == record.id }; self.message = text("history.error"); return }
            admitted = self.records.first { $0.id == record.id }
            if reveal && navigate, action == .bootstrap { self.openTool(.bootstrap, source: navigationSource) }
            else if reveal && navigate { self.showHistory(id: record.id, source: navigationSource) }
            self.startNext()
        }
    }

    /// Admission can be cancelled before a queue record exists; late results cannot launch it.
    func cancelQuickBootstrap(id: UUID) {
        if self.records.contains(where: { $0.id == id }) { self.cancel(id: id); return }
        guard self.quickBootstrapActivity?.request.id == id else { return }
        self.quickBootstrapActivity?.request.status = .cancelled
        self.quickBootstrapActivity?.request.finishedAt = Date()
    }

    private func rejectRequest(_ error: String, quick: Bool) {
        let message = error.hasPrefix("missing: ") ? text("tools.missing") + String(error.dropFirst(9)) : text(error)
        if self.requestingBootstrap { self.quickBootstrapActivity?.error = message; self.unreadFailure = true }
        else { self.message = message }
    }

    func repeatTask(_ record: TaskRecord) {
        if let execution = record.profileExecution {
            if execution.action?.presentation == .generator {
                self.generatorKind = record.generation?.kind ?? .ui; self.generatorName = record.generation?.name ?? ""
                self.invalidateGeneration(); self.openTool(.generation); self.generationError = text("generator.review.again"); return
            }
            self.requestProfile(execution: execution, expected: record.project); return
        }
        guard !self.switchingBranch, record.project.path == self.project?.path else { return }
        if record.action == .generation {
            self.invalidateGeneration(); self.openTool(.generation)
            self.generatorKind = record.generation?.kind ?? .ui; self.generatorName = record.generation?.name ?? ""
            self.generationError = text("generator.review.again"); self.showPanel?(); return
        }
        self.request(record.action, options: record.options, generation: record.generation, simulator: record.simulator)
    }

    private var hasQueuedLocalActivity: Bool {
        records.contains { $0.status == .queued } || builds.next != nil || simulatorScreen.records.contains { $0.status == .queued }
    }

    private func startNext() {
        guard historyLaunchWaiter == nil, !self.admissionsClosed else { return }
        if hasQueuedLocalActivity && (historyPersistence.hasUnflushedChanges || !builds.queueHistoryReady) {
            historyLaunchWaiter = Task { [weak self] in
                let historyError = text("history.error")
                var reportedUnavailableHistory = false
                do {
                    while let self, self.hasQueuedLocalActivity, !self.admissionsClosed,
                          self.historyPersistence.hasUnflushedChanges || !self.builds.queueHistoryReady {
                        try Task.checkCancellation()
                        do {
                            try await self.historyPersistence.flush()
                            try await self.builds.recoverQueueHistory()
                        } catch {
                            try Task.checkCancellation()
                            self.message = historyError
                            reportedUnavailableHistory = true
                            try await Task.sleep(for: .seconds(1))
                            if !self.admissionsClosed && self.historyPersistence.hasUnflushedChanges { self.persist() }
                        }
                    }
                    try Task.checkCancellation()
                    if reportedUnavailableHistory, self?.builds.queueHistoryReady == true,
                       self?.historyPersistence.hasUnflushedChanges == false, self?.message == historyError {
                        self?.message = ""
                    }
                    self?.historyLaunchWaiter = nil
                    self?.startNext()
                } catch {
                    self?.historyLaunchWaiter = nil
                }
            }
            return
        }
        guard !self.busy, !self.switchingBranch else { return }
        guard let choice = QueuePolicy.nextActivity(in: records, builds: builds.schedulableRecords, simulators: simulatorScreen.records) else { return }
        if case let .simulator(id) = choice, let record = simulatorScreen.records.first(where: { $0.id == id }) { simulatorScreen.start(record); return }
        if case let .build(id) = choice, let build = builds.records.first(where: { $0.id == id }) { builds.start(build); return }
        guard case let .legacy(id) = choice, let next = records.first(where: { $0.id == id }) else { return }
        let adapterPath = self.adapter.path
        let profileStore = self.profileStore
        let bootstrapEnvironment = self.bootstrapEnvironment
        let diagnosticsOutput = next.profileExecution?.releaseDiagnostics.map { _ in
            MacroReleaseDiagnostics.output(in: self.history.directory, attemptID: next.id)
        }
        self.launchPreparation.start(record: next, inspect: { next in
            await self.prepareAgentMetadata(next)
            return await Task.detached { () -> CommandPreparation in
                do {
                    var actual = try EnvironmentInspector.project(path: next.project.path, developerDirectory: next.project.developerDirectory, appleTarget: next.project.appleTarget)
                    guard QueuePolicy.matches(actual, request: next.project) else { return .failed("checkout.changed") }
                    actual.developerDirectory = next.selectedDeveloperDirectory ?? actual.developerDirectory
                    var env = next.action == .bootstrap ? bootstrapEnvironment(actual) : EnvironmentInspector.environment(project: actual)
                    if let execution = next.profileExecution {
                        try profileStore.verify(execution.snapshot)
                        try ProfileGeneratorValidation.revalidate(execution, project: actual)
                        if let requirement = next.buildResourceRequirement {
                            let resources = BuildResourceInspector.inspect([requirement], project: actual, platform: requirement.platform)
                            guard let check = resources.blocker, check.canRecover,
                                  next.resourceRecovery == nil || next.resourceRecovery?.expectedVersion == check.expectedVersion else {
                                return .failed("build.resources.changed")
                            }
                        }
                        if next.installingMint == true {
                            return try .ready(BootstrapMintInstallation.command(execution: execution, project: actual, environment: env))
                        }
                        if let diagnosticsOutput {
                            return try .ready(execution.commands(project: actual, environment: env, diagnosticsOutput: diagnosticsOutput)[0])
                        }
                        return try .ready(execution.commands(project: actual, environment: env)[0])
                    }
                    let missing = EnvironmentInspector.missing(action: next.action, options: next.options, project: actual, environment: env)
                    if !missing.isEmpty { return .failed("missing: " + missing.joined(separator: ", ")) }
                    if let device = next.simulator {
                        let developer = actual.developerDirectory ?? EnvironmentInspector.capture("/usr/bin/xcode-select", ["-p"]).1
                        guard !developer.isEmpty else { return .failed("simulators.error") }
                        env["DEVELOPER_DIR"] = developer
                        let result = EnvironmentInspector.capture("/usr/bin/xcrun", ["simctl", "list", "devices", "available", "--json"], environment: env)
                        guard result.0 == 0, let catalog = try? SimulatorCatalog.parse(Data(result.1.utf8)),
                              let actualDevice = catalog.first(where: { $0.id == device.id }),
                              next.action == .simulatorBoot ? actualDevice.state == "Shutdown" : actualDevice.isBooted else { return .failed("simulators.changed") }
                    }
                    return try .ready(CommandSpec.make(action: next.action, project: actual, options: next.options, environment: env, generation: next.generation, simulator: next.simulator, adapter: adapterPath))
                } catch MimicError.missingTools(let tools) { return .failed("missing: " + tools.joined(separator: ", ")) }
                catch let error as MacroReleaseDiagnostics.Failure { return .failed(error.localizedDescription) }
                catch { return .failed("project.invalid") }
            }.value
        }, launch: { [weak self] command in
            guard let self, self.records.contains(where: { $0.id == next.id && $0.status == .queued }), !self.admissionsClosed else { return }
            if let execution = next.profileExecution, next.installingMint != true, diagnosticsOutput == nil {
                do { self.pipelineCommands[next.id] = Array(try execution.commands(project: next.executionProject, environment: next.action == .bootstrap ? self.bootstrapEnvironment(next.executionProject) : nil).dropFirst()) }
                catch { self.cancel(id: next.id); return }
            }
            self.launch(id: next.id, command: command)
        }, failure: { [weak self] error in
            guard let self, let index = self.records.firstIndex(where: { $0.id == next.id && $0.status == .queued }), !self.admissionsClosed else { return }
            self.records[index].status = .failed
            self.records[index].error = error.hasPrefix("missing:") ? text("tools.missing") + String(error.dropFirst(8)) : text(error)
            self.records[index].finishedAt = Date(); self.unreadFailure = true
            self.captureBootstrapDiagnostic(id: next.id, output: Data())
            self.simulatorOpenRequests[next.id] = nil
            if next.simulator != nil { self.refreshSimulators(afterOperation: true) }
            self.persist(); self.startNext()
        })
    }

    private func launch(id: UUID, command: CommandSpec) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        let firstStep = self.records[index].startedAt == nil
        self.records[index].status = .running
        if firstStep { self.records[index].startedAt = Date() }; self.persist()
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.historyPersistence.flush()
                guard !self.admissionsClosed, self.records.contains(where: { $0.id == id && $0.status == .running }) else { return }
                self.launchPersisted(id: id, command: command, firstStep: firstStep)
            } catch { self.cancel(id: id); self.message = text("history.error") }
        }
    }

    private func launchPersisted(id: UUID, command: CommandSpec, firstStep: Bool) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        let record = self.records[index]
        if firstStep, record.profileExecution?.releaseDiagnostics != nil {
            let output = MacroReleaseDiagnostics.output(in: history.directory, attemptID: id)
            do {
                let parent = output.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            } catch {
                records[index].error = MacroReleaseDiagnostics.Failure.outputUnavailable.localizedDescription
                finished(id: id, event: nil)
                return
            }
        }
        if firstStep, record.resourceRecovery?.owner != nil,
           (activeProfile != record.profileExecution?.snapshot || !projects.contains(record.project) || switchingBranch) {
            records[index].error = text("build.resources.changed")
            finished(id: id, event: nil)
            return
        }
        let cleanupSteps = record.cleanupTool.map { _ in record.profileExecution?.action?.steps ?? [] }
        let measuresCleanup = cleanupSteps.map { steps in
            steps.isEmpty || (steps.count == 1 && steps.first?.cleanup != nil)
        } ?? false
        if let cleanupSteps, !measuresCleanup {
            self.cleanupProgress[id] = CleanupProgress(unit: .steps, completed: record.completedProfileSteps ?? 0, total: cleanupSteps.count)
        }
        if self.records[index].simulator != nil { self.simulatorLaunchDevelopers[id] = command.environment["DEVELOPER_DIR"] }
        if firstStep, self.records[index].action == .bootstrap {
            self.bootstrapProgress = BootstrapProgress(options: self.records[index].options, matchers: self.records[index].profileExecution?.action?.progress ?? []); self.bootstrapProgressID = id
        }
        if firstStep {
            self.buffers[id] = Data()
            if self.records[index].action == .bootstrap { _ = self.bootstrapTerminal(for: self.records[index]) }
        }
        if firstStep, !self.records[index].metadataOnly {
            do {
                let path = self.history.directory.appendingPathComponent(id.uuidString + ".log")
                self.log = try BoundedLog(url: path); self.records[index].logPath = path.path
            } catch { self.message = text("log.error") + ": " + error.localizedDescription }
        }
        let runner = PTYSession(); session = runner
        runner.onOutput = { [weak self] bytes in
            guard let self else { return }
            if measuresCleanup {
                let tail = String(decoding: (self.buffers[id] ?? Data()).suffix(128) + bytes, as: UTF8.self)
                if let progress = CleanupProgress.latest(in: tail), self.cleanupProgress[id] != progress {
                    self.cleanupProgress[id] = progress
                }
            }
            if self.records.first(where: { $0.id == id })?.action == .bootstrap {
                self.bootstrapProgress.consume(bytes)
                if self.quickBootstrapActivity?.request.id == id { self.quickBootstrapActivity?.progress = self.bootstrapProgress }
            }
            if let matchers = self.records.first(where: { $0.id == id })?.profileExecution?.action?.progress {
                let tail = String(decoding: (self.buffers[id] ?? Data()).suffix(4096) + bytes, as: UTF8.self)
                if self.records.first(where: { $0.id == id })?.action == .bootstrap {
                    self.profileProgress[id] = self.bootstrapProgress.currentStep.map { text("bootstrap.step." + $0.rawValue) }
                } else if let matcher = matchers.compactMap({ matcher in tail.range(of: matcher.contains, options: .backwards).map { (matcher, $0.lowerBound) } }).max(by: { $0.1 < $1.1 }) {
                    self.profileProgress[id] = matcher.0.title
                }
            }
            if self.inputPromptDetectors[id, default: TerminalInputPromptDetector()].consume(bytes) { self.awaitingInput.insert(id) }
            else { self.awaitingInput.remove(id) }
            var buffered = self.buffers[id] ?? Data(); buffered.append(bytes)
            if buffered.count > 512 * 1024 { buffered = Data(buffered.suffix(512 * 1024)); self.truncatedBuffers.insert(id) }
            self.buffers[id] = buffered; self.terminalOutput?(id, bytes)
            do {
                if self.records.first(where: { $0.id == id }).map({ $0.profileExecution != nil && !$0.metadataOnly }) == true {
                    var incoming = bytes
                    // Keep discarding an oversized line until its boundary; its tail may still contain a credential.
                    if self.sanitizedLogDropping.contains(id) {
                        guard let newline = incoming.firstIndex(of: 10) else { return }
                        incoming = Data(incoming.suffix(from: incoming.index(after: newline)))
                        self.sanitizedLogDropping.remove(id)
                    }
                    var pending = self.sanitizedLogPending[id, default: Data()]; pending.append(incoming)
                    if let newline = pending.lastIndex(of: 10) {
                        let complete = pending.prefix(through: newline)
                        try self.log?.append(Data(DiagnosticText.clean(String(decoding: complete, as: UTF8.self)).utf8))
                        pending = Data(pending.suffix(from: pending.index(after: newline)))
                    }
                    if pending.count > 64 * 1024 {
                        pending = Data(); self.sanitizedLogDropping.insert(id); self.truncatedBuffers.insert(id)
                    }
                    self.sanitizedLogPending[id] = pending
                } else { try self.log?.append(bytes) }
            } catch { self.log?.close(); self.log = nil; self.message = text("log.error") }
        }
        runner.onCompletion = { [weak self] event in self?.finished(id: id, event: event) }
        do { try runner.start(helper: self.helper, command: command) }
        catch { self.records[index].error = error.localizedDescription; self.finished(id: id, event: nil) }
    }

    private func finished(id: UUID, event: HostEvent?) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        if self.records[index].installingMint == true {
            let installed = EnvironmentInspector.executable("mint", environment: self.bootstrapEnvironment(self.records[index].executionProject)) != nil
            if event?.cancelled != true, event?.code == 0, event?.signal == 0, event?.launchError == 0, installed, !self.admissionsClosed {
                // Keep the same queue position and pinned profile/options. Full admission runs again
                // before Bootstrap, including checkout validation and the normal Xcode quit flow.
                self.records[index].installingMint = false; self.records[index].status = .queued
                self.awaitingInput.remove(id); self.session = nil
                self.inputPromptDetectors[id] = nil
                self.bootstrapProgress = BootstrapProgress(options: self.records[index].options, matchers: self.records[index].profileExecution?.action?.progress ?? [])
                self.checkReadiness(); self.persist(); self.startNext(); return
            }
            self.records[index].error = text("bootstrap.mint.failed")
            if event?.cancelled != true, event?.code == 0, event?.signal == 0, event?.launchError == 0 {
                self.finished(id: id, event: nil); return
            }
        }
        if event?.cancelled != true, event?.code == 0, event?.signal == 0, event?.launchError == 0, records[index].profileExecution != nil, records[index].installingMint != true { records[index].completedProfileSteps = (records[index].completedProfileSteps ?? 0) + 1 }
        if event?.cancelled != true, event?.code == 0, event?.signal == 0, event?.launchError == 0,
           var remaining = self.pipelineCommands[id], !remaining.isEmpty, !self.admissionsClosed {
            let next = remaining.removeFirst(); self.pipelineCommands[id] = remaining
            self.session = nil; self.launch(id: id, command: next); return
        }
        self.pipelineCommands.removeValue(forKey: id)
        self.awaitingInput.remove(id)
        self.inputPromptDetectors[id] = nil
        self.records[index].finishedAt = Date(); self.records[index].exitCode = event?.code; self.records[index].signal = event?.signal
        if event?.cancelled == true { self.records[index].status = .cancelled }
        else if event?.code == 0, event?.signal == 0, event?.launchError == 0 { self.records[index].status = .succeeded }
        else { self.records[index].status = .failed; self.unreadFailure = true }
        if let code = event?.launchError, code != 0 { self.records[index].error = text("process.launch.error") + " \(code)" }
        if let diagnostics = self.records[index].profileExecution?.releaseDiagnostics {
            let output = MacroReleaseDiagnostics.output(in: history.directory, attemptID: id)
            if self.records[index].status == .succeeded {
                let incomplete = diagnostics.incompleteSteps(in: output)
                if MacroReleaseDiagnostics.Artifact.report.file(in: output) == nil
                    || (diagnostics.isReviewCheck && diagnostics.reviewSummary(in: output) == nil) {
                    self.records[index].error = MacroReleaseDiagnostics.Failure.outputUnavailable.localizedDescription
                } else if !incomplete.isEmpty {
                    self.records[index].error = "Диагностика завершена частично. Проверьте этапы: " + incomplete.joined(separator: ", ") + "."
                }
                if self.records[index].error != nil { self.records[index].status = .failed; self.unreadFailure = true }
            }
            let artifacts = MacroReleaseDiagnostics.Artifact.allCases.filter { $0.file(in: output) != nil }
            for preview in macroPilotsByCheckout.values { preview.attachCancelledDiagnostics(attemptID: id, artifacts: artifacts) }
        }
        if let pending = self.sanitizedLogPending.removeValue(forKey: id) { try? self.log?.append(Data(DiagnosticText.clean(String(decoding: pending, as: UTF8.self)).utf8)) }
        self.sanitizedLogDropping.remove(id)
        if let execution = self.records[index].profileExecution, let panel = execution.snapshot.profile.panel(forAction: execution.actionID) {
            // Output from an interrupted or failed adapter cannot confirm saved settings.
            self.records[index].panelResult = self.records[index].status == .succeeded ? ProfilePanelResult.parse(self.buffers[id] ?? Data(), panel: panel) : nil
            if self.records[index].panelResult == nil, self.records[index].status == .succeeded { self.records[index].status = .failed }
            self.serviceSettingsChanges.send()
        }
        self.records[index].truncated = (self.log?.truncated ?? false) || self.truncatedBuffers.contains(id)
        self.log?.close(); self.log = nil; self.session = nil
        if self.records[index].action == .bootstrap { self.bootstrapProgress.finish(succeeded: self.records[index].status == .succeeded) }
        let completedRecord = self.records[index]
        self.cleanupProgress[id] = nil
        agentMetadataPending.insert(id)
        Task {
            await self.finishAgentMetadata(completedRecord)
            self.agentMetadataPending.remove(id)
            if self.stoppingForExit { self.finishExitIfReady() } else { self.startNext() }
        }
        self.captureBootstrapDiagnostic(id: id, output: self.buffers[id] ?? Data())
        let keep = Set(records.suffix(8).map(\.id)); self.buffers = self.buffers.filter { keep.contains($0.key) }; self.truncatedBuffers.formIntersection(keep)
        if let execution = self.records[index].profileExecution, execution.preview, self.records[index].status == .succeeded {
            do {
                let plan = try JSONDecoder().decode(GenerationPlan.self, from: self.buffers[id] ?? Data())
                try ProfileGeneratorValidation.validate(plan, project: self.records[index].project)
                if self.activeProfile == execution.snapshot {
                    self.profilePreviews[ProfilePreview.cacheKey(project: self.records[index].project, execution: execution)] = ProfilePreview(plan: plan, project: self.records[index].project, execution: execution)
                    if self.project == self.records[index].project {
                    self.profilePreviews[execution.actionID] = ProfilePreview(plan: plan, project: self.records[index].project, execution: execution)
                    if self.generationPreviewID == id, execution.binding?.role.generator == self.generatorKind,
                       execution.binding?.parameter(.name).flatMap({ execution.parameters[$0] }) == self.generatorName {
                        self.generationPlan = plan; self.previewProjectPath = self.selectedProjectPath
                    }
                    }
                }
            } catch { self.records[index].status = .failed; self.records[index].error = text("profile.preview.invalid") }
        }
        if self.records[index].profileExecution?.preview == true, self.generationPreviewID == id {
            self.planningGeneration = false
            if self.records[index].status != .succeeded { self.generationError = self.records[index].error ?? text("profile.preview.invalid") }
        }
        // Completed secrets-capable output is not kept in replay history.
        if self.records[index].metadataOnly { self.buffers.removeValue(forKey: id); self.truncatedBuffers.remove(id) }
        else if self.records[index].profileExecution != nil, let buffered = self.buffers[id] {
            self.buffers[id] = Data(DiagnosticText.clean(String(decoding: buffered, as: UTF8.self)).utf8)
        }
        let isSimulator = self.records[index].simulator != nil
        self.completeSimulatorOperation(self.records[index], developer: self.simulatorLaunchDevelopers[id])
        self.simulatorLaunchDevelopers.removeValue(forKey: id)
        self.persist()
        if isSimulator { self.refreshSimulators(afterOperation: true) }
        if self.stoppingForExit { self.finishExitIfReady() } else { self.startNext() }
    }

    func cancel(id: UUID, reschedule: Bool = true) {
        self.simulatorOpenRequests[id] = nil
        guard let index = records.firstIndex(where: { $0.id == id }) else {
            if self.cleanupAdmission?.id == id { self.cleanupAdmission?.status = .cancelled }
            return
        }
        if self.records[index].status == .running {
            if let session { session.cancel() }
            else { self.records[index].status = .cancelled; self.records[index].finishedAt = Date(); self.persist(); if reschedule { self.startNext() } }
        }
        else if self.records[index].status == .queued {
            self.records[index].status = .cancelled; self.records[index].finishedAt = Date()
            self.launchPreparation.cancel(id: id); self.persist(); if reschedule { self.startNext() }
        }
    }

    func stopAndExit() {
        self.historyLaunchWaiter?.cancel()
        self.branchHistoryRecovery?.cancel()
        self.aiUsage.stop()
        self.profileRemote.stop()
        self.ciMonitor.stop(); self.ciFallback.setVisible(false); self.ciSettings.invalidate()
        self.simulatorScreen.stop()
        self.builds.stop()
        self.stoppingForExit = true; self.launchPreparation.cancelAll()
        self.clearDiagnosticsForExit(); self.aiSettings.stop()
        for index in self.records.indices where self.records[index].status == .queued || self.records[index].status == .running && self.session == nil {
            records[index].status = .cancelled; records[index].finishedAt = Date()
        }
        self.persist()
        self.session?.cancel(); self.finishExitIfReady()
    }

    // MARK: - Ephemeral error analysis

    /// Captures the failed fragment before sensitive terminal replay is discarded.
    func captureBootstrapDiagnostic(id: UUID, output: Data) {
        guard let record = self.records.first(where: { $0.id == id }) else { return }
        self.diagnostics.capture(record: record, output: output, wasTruncated: self.truncatedBuffers.contains(id))
        self.analysis.retainBootstrap(ids: self.diagnostics.ids)
    }

    func diagnosticUnavailable(id: UUID) -> Bool {
        self.records.first { $0.id == id }?.metadataOnly == true && self.diagnostics.fragment(id: id) == nil
    }

    /// Viewing diagnostics does not create an AI session or invoke a provider.
    func diagnosticSnapshot(for record: TaskRecord) -> DiagnosticSnapshot {
        if let snapshot = self.analysis.sessions[record.id]?.snapshot as? DiagnosticSnapshot { return snapshot }
        let output = record.metadataOnly ? self.diagnostics.fragment(id: record.id) : String(decoding: self.replay(id: record.id), as: UTF8.self)
        let unavailable = output?.isEmpty != false
        return DiagnosticSnapshot(record: record, output: unavailable ? record.error ?? "" : output ?? "", wasTruncated: self.diagnostics.isTruncated(id: record.id) || self.truncatedBuffers.contains(record.id), outputUnavailable: unavailable)
    }

    /// Freezes original task identity and reveals the same editor from every entry point.
    func prepareAnalysis(_ record: TaskRecord, inline: Bool = false) {
        guard record.status == .failed || record.status == .interrupted else { return }
        self.analysis.prepare(snapshot: self.diagnosticSnapshot(for: record), provider: self.aiSettings.settings.provider)
        self.expandedAnalysisIDs.insert(record.id)
        if inline { return }
        self.showHistory(id: record.id)
        self.analysisEditorFocusTaskID = record.id
        self.analysisFocusRequest = UUID()
        self.scrollPanel(to: "analysis." + record.id.uuidString)
    }

    /// Clipboard text is exactly the preview/submitted prompt, not a separate handoff draft.
    @discardableResult
    func copyAnalysisRequest(id: UUID, pasteboard: NSPasteboard = .general) -> Bool {
        guard let prompt = self.analysis.sessions[id]?.prompt else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(prompt, forType: .string)
    }

    func commandDisplay(for record: TaskRecord) -> String? {
        if let execution = record.profileExecution { return try? execution.commands(project: record.executionProject).map(\.display).joined(separator: "\n") }
        return try? CommandSpec.make(action: record.action, project: record.project, options: record.options, environment: [:], generation: record.generation, simulator: record.simulator, adapter: self.adapter.path).display
    }

    func clearDiagnosticsForExit() {
        for terminal in self.bootstrapTerminals.values { terminal.stop() }
        self.bootstrapTerminals.removeAll()
        self.diagnostics.clear(); self.truncatedBuffers.removeAll(); self.analysis.clearForExit(); self.expandedAnalysisIDs.removeAll()
    }

    private func finishExitIfReady() {
        guard !self.exitDelivered, self.stoppingForExit, self.agentMetadataPending.isEmpty, self.builds.active == nil, self.simulatorScreen.canExit, !self.requestingBootstrap, self.session == nil, !self.switchingBranch, !self.analysis.isActive, self.aiSettings.checking == nil else { return }
        guard historyExitWaiter == nil else { return }
        historyExitWaiter = Task { [weak self] in
            do {
                guard let self else { return }
                try await self.historyPersistence.flush()
                try await self.builds.flushHistory()
                self.historyExitWaiter = nil
                if self.hasUnflushedHistory { self.finishExitIfReady(); return }
                self.exitDelivered = true; self.afterStopped?()
                return
            } catch { self?.message = text("history.error") }
            try? await Task.sleep(for: .seconds(1))
            guard let self else { return }
            self.historyExitWaiter = nil
            guard !Task.isCancelled else { return }
            if self.historyPersistence.hasUnflushedChanges { self.persist() }
            self.finishExitIfReady()
        }
    }

    // MARK: - Terminal and history

    /// A subscription is disposable; removing it cannot affect another view or the PTY.
    func attachTerminal(owner: UUID, output: @escaping (UUID, Data) -> Void) {
        self.terminalSubscribers[owner] = output
    }

    func detachTerminal(owner: UUID) { self.terminalSubscribers.removeValue(forKey: owner) }

    /// Bootstrap presentation is memory-only and survives live replay-buffer cleanup.
    func bootstrapTerminal(for record: TaskRecord) -> BootstrapTerminalSession {
        if let terminal = self.bootstrapTerminals[record.id] { return terminal }
        let terminal = BootstrapTerminalSession(model: self, record: record)
        self.bootstrapTerminals[record.id] = terminal
        let keep = Set(self.records.filter { $0.action == .bootstrap }.suffix(8).map(\.id)).union([record.id])
        for id in Array(self.bootstrapTerminals.keys) where !keep.contains(id) && !self.records.contains(where: { $0.id == id && ($0.status == .queued || $0.status == .running) }) {
            self.bootstrapTerminals.removeValue(forKey: id)?.stop()
        }
        return terminal
    }

    func terminalSnapshot(id: UUID) -> Data {
        self.bootstrapTerminals[id]?.snapshot ?? self.replay(id: id)
    }

    /// History only offers a terminal for an active task or a retained nonempty replay.
    func terminalAvailable(for record: TaskRecord) -> Bool {
        if record.status == .running || record.status == .queued { return true }
        if let session = self.bootstrapTerminals[record.id] { return !session.snapshot.isEmpty }
        if let buffered = self.buffers[record.id] { return !buffered.isEmpty }
        guard let path = record.logPath,
              let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attributes[.size] as? NSNumber else { return false }
        return size.intValue > 0
    }

    /// Echoed input must not become a durable log or a diagnostic fragment.
    /// False reports an atomic admission refusal, so private transports must not acknowledge success.
    @discardableResult
    func input(id: UUID, data: Data) -> Bool {
        guard id == activeID, !data.isEmpty, let index = records.firstIndex(where: { $0.id == id }) else { return false }
        if records[index].hasPrivateInput != true {
            records[index].hasPrivateInput = true; log?.close(); log = nil
            if let path = records[index].logPath { try? FileManager.default.removeItem(atPath: path) }
            records[index].logPath = nil; sanitizedLogPending[id] = nil; sanitizedLogDropping.remove(id); persist(coalescing: true)
        }
        self.bootstrapTerminals[id]?.discardReplayAfterPrivateInput()
        guard self.session?.send(data) == true else { self.message = text("terminal.input.rejected"); return false }
        self.awaitingInput.remove(id)
        self.inputPromptDetectors[id] = nil
        return true
    }
    func resize(id: UUID, columns: Int, rows: Int) { if id == self.activeID { self.session?.resize(columns: columns, rows: rows) } }
    func replay(id: UUID) -> Data {
        if let data = buffers[id] { return data }
        if let path = records.first(where: { $0.id == id })?.logPath, let handle = FileHandle(forReadingAtPath: path) {
            defer { try? handle.close() }
            if let end = try? handle.seekToEnd() {
                if end > 512 * 1024 { self.truncatedBuffers.insert(id) }
                try? handle.seek(toOffset: end > 512 * 1024 ? end - 512 * 1024 : 0)
            }
            return (try? handle.readToEnd()) ?? Data()
        }
        return Data()
    }

    func copyCommand(record: TaskRecord) {
        if let command = self.commandDisplay(for: record) {
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(command, forType: .string)
        }
    }

    func storePreparationReceipts() { defaults.set(try? JSONEncoder().encode(preparationReceipts), forKey: "agentPreparationReceipts") }
    func persistAgentHistory() { persist() }

    func flushHistoryForUpdate() async throws {
        if self.historyPersistence.hasUnflushedChanges { self.persist() }
        try await self.historyPersistence.flush()
        try await self.builds.flushHistory()
    }

    private func persist(coalescing: Bool = false) {
        if let id = self.quickBootstrapActivity?.request.id, let record = self.records.first(where: { $0.id == id }) { self.quickBootstrapActivity?.request = record; if self.bootstrapProgressID == id { self.quickBootstrapActivity?.progress = self.bootstrapProgress } }
        let live = self.records.filter { $0.status == .queued || $0.status == .running }
        let completed = self.records.filter { $0.status != .queued && $0.status != .running }.suffix(max(0, 100 - live.count))
        let retained = (Array(completed) + live).sorted { $0.createdAt < $1.createdAt }
        if self.records != retained { self.records = retained }
        let ids = Set(self.records.map(\.id))
        self.expandedAnalysisIDs.formIntersection(ids)
        self.diagnostics.retain(ids: ids); self.truncatedBuffers.formIntersection(ids); self.analysis.retain(ids: ids)
        self.historyPersistence.save(self.records, coalescing: coalescing)
    }

    #if DEBUG
    /// Injects catalogue data for isolated previews; boot commands remain disabled.
    func installSimulatorPreview(_ devices: [SimulatorDevice], developer: String = "/fixture/Xcode/Contents/Developer") {
        self.simulatorRevision = UUID()
        self.simulatorContextProject = self.project
        self.simulatorDeveloper = developer
        self.simulators = devices
        self.loadingSimulators = false
        self.simulatorError = ""
        self.readiness[.simulatorBoot] = ["fixture"]
    }

    /// Read-only manual acceptance fixture, isolated from the user's checkout and settings.
    func installInlinePanelPreview() {
        self.installTaskResultPreview()
        self.readiness = [.generation: [], .localization: [], .proto: ["protoc"], .format: [], .simulatorBoot: ["preview"]]
        self.generatorName = "ProfileHeader"
        let data = Data(#"{"files":[{"path":"Frameworks/Component/Sources/ProfileHeaderConfiguration.swift","exists":false}],"digest":"fixture"}"#.utf8)
        self.generationPlan = try? JSONDecoder().decode(GenerationPlan.self, from: data)
        self.installSimulatorPreview([
            SimulatorDevice(id: UUID(), name: "iPhone 17 Pro", runtime: "iOS 26.5", state: "Booted"),
            SimulatorDevice(id: UUID(), name: "iPad Air 11-inch", runtime: "iOS 26.5", state: "Booted"),
            SimulatorDevice(id: UUID(), name: "iPad Pro 13-inch Development", runtime: "iOS 26.5", state: "Shutdown")
        ])
        var success = TaskRecord(action: .format, project: self.projects[0]); success.status = .succeeded
        success.startedAt = Date().addingTimeInterval(-10); success.finishedAt = Date(); success.exitCode = 0
        self.records.append(success)
        self.buffers[success.id] = Data("Fixture terminal output\r\nNo project command was executed.\r\n".utf8)
    }

    /// A result-only fixture; the configured CLI cannot send data and no project process runs.
    func installTaskResultPreview() {
        let project = ProjectContext(path: "/private/tmp/Mimic-Result-Fixture", branch: "feature/bootstrap-diagnostics", commit: "fixture-sha")
        self.projects = [project]; self.selectedProjectPath = project.path
        var record = TaskRecord(action: .bootstrap, project: project, options: .standard())
        record.status = .failed; record.exitCode = 1
        record.startedAt = Date().addingTimeInterval(-12); record.finishedAt = Date()
        self.records = [record]; self.selectedTaskID = record.id
        self.captureBootstrapDiagnostic(id: record.id, output: Data(Array(repeating: "fastlane/fastfiles/emcee:223: invalid multibyte char (US-ASCII)", count: 8).joined(separator: "\n").utf8))
        self.aiSettings.settings.codexPath = "/nonexistent/Mimic-preview-Codex"
        self.aiSettings.settings.claudePath = "/nonexistent/Mimic-preview-Claude"
    }

    /// Motion scenarios mutate fixture presentation only; task admission and PTYs are never invoked.
    func installMotionPreview(_ scenario: String) {
        switch scenario {
        case "disclosure": if self.panelPage == .settings { self.revealSection(.tasks, source: .pointer) } else { self.openSettings(source: .pointer) }
        case "device":
            if let selected = self.selectedSimulator, let next = self.bootedSimulators.first(where: { $0.id != selected.id }) { self.selectSimulator(next) }
        case "status", "result":
            if self.quickBootstrapActivity == nil { self.installBootstrapPreview() }
            guard let id = self.quickBootstrapActivity?.request.id, let index = self.records.firstIndex(where: { $0.id == id }) else { return }
            if scenario == "result" {
                self.records[index].status = self.records[index].status == .failed ? .succeeded : .failed
                self.records[index].finishedAt = Date(); self.records[index].exitCode = self.records[index].status == .succeeded ? 0 : 1
                self.records[index].error = self.records[index].status == .failed ? "Fixture: dependency registry configuration failed; no project command was executed." : nil
            } else {
                self.records[index].status = self.records[index].status == .running ? .queued : .running
                self.records[index].startedAt = self.records[index].status == .running ? Date() : nil
                self.records[index].finishedAt = nil; self.records[index].error = nil
                self.records.removeAll { $0.action == .format }
                self.bootstrapProgressID = id
                self.bootstrapProgress = BootstrapProgress(options: self.records.first(where: { $0.id == id })!.options)
                let markers = try! JSONDecoder().decode([ProgressMatcher].self, from: Data(#"[{"title":"Fixture","contains":"fixture-brew","step":"brew","event":"complete"},{"title":"Fixture","contains":"fixture-mint","step":"mint","event":"start"}]"#.utf8))
                self.bootstrapProgress = BootstrapProgress(options: self.records.first(where: { $0.id == id })!.options, matchers: markers)
                self.bootstrapProgress.consume(Data("fixture-brew\nfixture-mint\n".utf8))
            }
            self.stateChanged?()
        default: break
        }
    }

    /// A disposable UI fixture: no process, Bootstrap, Xcode request or checkout mutation.
    func installBootstrapPreview(configuration: Bool = false) {
        let project = ProjectContext(path: "/private/tmp/Mimic-UI-Fixture")
        self.projects = [project]; self.selectedProjectPath = project.path
        var barrier = TaskRecord(action: .format, project: project); barrier.status = .running
        let record = TaskRecord(action: .bootstrap, project: project, options: .standard())
        self.records = configuration ? [barrier] : [barrier, record]
        self.quickBootstrapActivity = configuration ? nil : QuickBootstrapActivity(request: record)
    }
    #endif

}


// MARK: - Profile admission and setup

extension TaskCoordinator {
    func importProfile(checkout: String? = nil) {
        guard !admissionsClosed, !importingProfile, !choosingProfileArchive else { return }
        choosingProfileArchive = true
        defer { choosingProfileArchive = false }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.init(filenameExtension: "mimicprofile") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        startProfileImport(url, checkout: checkout ?? selectedProjectPath)
    }

    /// Publishes the same import state for native settings and the private panel poll.
    @discardableResult
    func startProfileImport(_ url: URL, checkout: String) -> Task<Void, Never>? {
        guard !admissionsClosed, !importingProfile else { return nil }
        profileImportFailed = false
        importingProfile = true
        scheduleStateChange()
        let store = profileStore
        return Task {
            defer {
                importingProfile = false
                scheduleStateChange()
            }
            do {
                let snapshot = try await Task.detached { try store.importArchive(url, requireInterface: true) }.value
                activeProfile = snapshot
                restoreMacroPilot()
                invalidateGeneration()
                applyProfileServices()
                resetCILaunchContext()
                checkReadiness()
                if let index = projects.firstIndex(where: { $0.path == checkout }), let target = snapshot.profile.appleTarget {
                    projects[index].appleTarget = target
                    saveProjects()
                    refresh()
                }
            } catch {
                profileImportFailed = true
                message = text("profile.import.error") + ": " + String(describing: error)
            }
        }
    }

    func chooseAppleTarget() {
        guard let current = self.project, !self.busy, self.pendingCount == 0 else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.canChooseFiles = true
        panel.allowedContentTypes = [.init(filenameExtension: "xcworkspace") ?? .data, .init(filenameExtension: "xcodeproj") ?? .data]
        panel.directoryURL = URL(fileURLWithPath: current.path)
        guard panel.runModal() == .OK, let url = panel.url, url.path.hasPrefix(current.path + "/") else { return }
        var configurationProject: String?
        if url.pathExtension == "xcworkspace" {
            panel.allowedContentTypes = [.init(filenameExtension: "xcodeproj") ?? .data]
            panel.message = text("profile.configuration.project")
            guard panel.runModal() == .OK, let project = panel.url, project.path.hasPrefix(current.path + "/") else { return }
            configurationProject = String(project.path.dropFirst(current.path.count + 1))
        }
        guard let index = self.projects.firstIndex(where: { $0.path == current.path }) else { return }
        self.projects[index].appleTarget = AppleTarget(path: String(url.path.dropFirst(current.path.count + 1)), configurationProject: configurationProject)
        self.saveProjects(); self.refresh()
    }

    func requestProfile(execution: ProfileExecution, expected: ProjectContext? = nil, recordID: UUID = UUID(), quick: Bool = false, reveal: Bool = true, navigate: Bool = true, installingMint: Bool = false, macroRunID: UUID? = nil, resourceRecovery: (details: BuildResourceRecovery, isContextCurrent: (() -> Bool)?)? = nil, completion: ((TaskRecord?) -> Void)? = nil) {
        func allowsCheckout(_ current: ProjectContext) -> Bool {
            guard let macroRunID else { return expected == nil || self.projects.contains(current) }
            guard expected == current, !execution.preview, !installingMint,
                  !self.records.contains(where: { $0.id == recordID }) else { return false }
            func awaits(_ macro: MacroPreviewModel) -> Bool {
                if execution.binding?.role == .bootstrap {
                    return macro.awaitsBootstrap(recordID, runID: macroRunID, project: current, execution: execution)
                }
                return macro.awaitsResourceRecovery(recordID, runID: macroRunID, project: current, execution: execution)
                    || macro.awaitsProfileAction(recordID, runID: macroRunID, project: current, execution: execution)
            }
            return self.macroPreview.map(awaits) == true || self.macroPilotsByCheckout.values.contains(where: awaits)
        }
        guard expected != nil || execution.binding?.role != .bootstrap || !self.bootstrapLocked else { completion?(nil); return }
        let cleanup = execution.cleanupTool != nil
        if cleanup, self.activeCleanup != nil {
            self.rejectRequest("mcp.error.cleanupBusy", quick: quick)
            completion?(nil)
            return
        }
        guard let current = expected ?? self.project, let action = execution.action, action.remote == nil,
              !action.isReviewedMacroCheck || (macroRunID != nil && execution.releaseDiagnostics != nil),
              allowsCheckout(current), !self.admissionsClosed, !self.switchingBranch,
              self.pendingCount < 100, self.checkoutGate.admitTask() else { completion?(nil); return }
        self.objectWillChange.send()
        if action.presentation == .generator, !execution.preview {
            // Native forms own their reviewed draft. A cached preview from another chat or
            // a previously edited name cannot authorize a captured native request.
            if expected == nil, let kind = execution.binding?.role.generator {
                guard kind == generatorKind, execution.binding?.parameter(.name).flatMap({ execution.parameters[$0] }) == generatorName,
                      generationPlan?.canGenerate == true, generationPlan?.digest == execution.parameters["expectedDigest"],
                      previewProjectPath == selectedProjectPath else { completion?(nil); self.checkoutGate.finishAdmission(); return }
            }
            guard let reviewed = self.profilePreviews[ProfilePreview.cacheKey(project: current, execution: execution)] ?? self.profilePreviews[action.id], reviewed.project == current,
                  reviewed.execution.snapshot == execution.snapshot,
                  reviewed.execution.parameters == execution.parameters.filter({ $0.key != "expectedDigest" }),
                  reviewed.plan.digest == execution.parameters["expectedDigest"], reviewed.plan.canGenerate else { completion?(nil); self.checkoutGate.finishAdmission(); return }
        }
        let store = self.profileStore
        let bootstrap = execution.binding?.role == .bootstrap
        let navigationSource = MimicMotionSource.current
        var request = execution.record(id: recordID, project: current)
        request.resourceRecovery = resourceRecovery?.details
        request.installingMint = installingMint ? true : nil
        // Reserve before inspecting the checkout asynchronously. The queued record takes over before the reservation is released.
        if cleanup { self.cleanupAdmission = request }
        if bootstrap && reveal {
            self.requestingBootstrap = true
            self.quickBootstrapActivity = QuickBootstrapActivity(request: request)
        }
        Task {
            var admitted: TaskRecord?
            defer {
                if bootstrap && reveal { self.requestingBootstrap = false }
                if cleanup {
                    if var rejected = self.cleanupAdmission, !self.records.contains(where: { $0.id == recordID }) {
                        if rejected.status != .cancelled { rejected.status = .failed }
                        rejected.finishedAt = Date()
                        self.cleanupAdmissionResult = rejected
                    }
                    self.cleanupAdmission = nil
                }
                self.checkoutGate.finishAdmission(); self.objectWillChange.send(); completion?(admitted)
                if self.stoppingForExit { self.finishExitIfReady() }
            }
            do {
                try store.verify(execution.snapshot)
                let checked: ProjectContext
                if bootstrap {
                    let result = await self.inspectBootstrapAdmission(current, execution.bootstrapOptions)
                    guard !self.admissionsClosed, !reveal || self.quickBootstrapActivity?.request.status != .cancelled else { return }
                    switch result {
                    case .ready(let project): checked = project
                    case .failed(let error): self.rejectRequest(error, quick: quick); return
                    }
                } else {
                    checked = try await Task.detached { try EnvironmentInspector.project(path: current.path, developerDirectory: current.developerDirectory, appleTarget: current.appleTarget) }.value
                }
                guard !self.admissionsClosed, self.pendingCount < 100,
                      !cleanup || self.cleanupAdmission?.status != .cancelled else { return }
                if let resourceRecovery {
                    guard self.activeProfile == execution.snapshot, !self.switchingBranch,
                          self.resourceRecoveryRequests[recordID]?.task.isCancelled == false,
                          resourceRecovery.isContextCurrent?() != false,
                          !self.records.contains(where: { $0.id == recordID }) else { return }
                }
                guard checked.path == current.path, checked.developerDirectory == current.developerDirectory,
                      expected == nil || (checked == current && allowsCheckout(current)) else { throw MimicError.changedCheckout }
                request.project = checked
                let environment = bootstrap ? self.bootstrapEnvironment(checked) : EnvironmentInspector.environment(project: checked)
                if installingMint {
                    _ = try BootstrapMintInstallation.command(execution: execution, project: checked, environment: environment)
                } else if execution.releaseDiagnostics != nil {
                    let output = MacroReleaseDiagnostics.output(in: self.history.directory, attemptID: recordID)
                    _ = try execution.commands(project: checked, environment: environment, diagnosticsOutput: output)
                } else { _ = try execution.commands(project: checked, environment: environment) }
                request.selectedDeveloperDirectory = checked.developerDirectory ?? EnvironmentInspector.capture("/usr/bin/xcode-select", ["-p"]).1
                let record = request
                if bootstrap && reveal {
                    if installingMint { self.mintRecoveryRequest = nil }
                    self.quickBootstrapActivity?.request = record
                    if let index = self.projects.firstIndex(where: { $0 == current }) {
                        self.projects[index] = checked; self.saveProjects(); self.updateCIContext()
                    }
                }
                self.records.append(record); if reveal && navigate { self.selectedTaskID = record.id }; self.persist()
                try await self.historyPersistence.flush()
                admitted = self.records.first { $0.id == record.id }
                if reveal && navigate {
                    if bootstrap { self.openTool(.bootstrap, source: navigationSource) }
                    else { self.showHistory(id: record.id, source: navigationSource) }
                }
                self.startNext()
            } catch {
                if bootstrap && reveal && !installingMint, case MimicError.missingTools(let tools) = error, Set(tools) == ["mint"] {
                    // Preserve the reviewed launch instead of rebuilding it from mutable form defaults.
                    self.mintRecoveryRequest = request
                    self.quickBootstrapActivity = QuickBootstrapActivity(request: request)
                    if let index = self.projects.firstIndex(of: current) {
                        self.projects[index] = request.project; self.saveProjects(); self.updateCIContext()
                    }
                    return
                }
                if let index = self.records.firstIndex(where: { $0.id == recordID && $0.status == .queued }) {
                    self.records[index].status = .failed; self.records[index].finishedAt = Date(); self.records[index].error = text("history.error"); self.persist()
                }
                let message: String
                if case MimicError.missingTools(let tools) = error { message = text("tools.missing") + tools.joined(separator: ", ") }
                else { message = (error as? MimicError) == .changedCheckout ? text("checkout.changed") : text("profile.action.error") + ": " + String(describing: error) }
                if bootstrap && reveal { self.quickBootstrapActivity?.error = message; self.unreadFailure = true }
                else { self.message = message }
            }
        }
    }

    /// Recovery is available in Mini, Full and the floating card without opening a detail view.
    var mintRecoveryRecord: TaskRecord? {
        if let pending = self.mintRecoveryRequest { return pending }
        guard let activity = self.quickBootstrapActivity else { return nil }
        let record = activity.record(in: self.records)
        return record.installingMint == true ? record : nil
    }

    var canInstallMint: Bool {
        guard let record = self.mintRecoveryRecord else { return false }
        return !self.requestingBootstrap && !self.admissionsClosed && !self.switchingBranch && self.pendingCount < 100
            && !self.records.contains { $0.id == record.id && [.queued, .running].contains($0.status) }
    }

    /// This button is the explicit approval for both Homebrew installation and the pinned Bootstrap.
    func installMintAndContinue() {
        guard self.canInstallMint, let record = self.mintRecoveryRecord, let execution = record.profileExecution else { return }
        self.requestProfile(execution: execution, expected: record.project,
                            recordID: self.records.contains(where: { $0.id == record.id }) ? UUID() : record.id,
                            navigate: false, installingMint: true)
    }
}

extension TaskCoordinator {
    /// Read-only presentation adapter: historical feed widgets retain their navigation, never their executor.
    private func updateProfileCIFeed() {
        let current = self.profileRemote.runs.compactMap { run -> RemoteTestRun? in
            guard let binding = run.execution.binding, let gitlab = run.gitlab ?? self.ciSettings.connection else { return nil }
            let values = run.execution.parameters
            func value(_ field: ProfileFormField) -> String { binding.parameter(field).flatMap { values[$0] } ?? "" }
            let plan = UITestPlan(rawValue: value(.plan)) ?? .smoke
            var record = RemoteTestRun(id: run.id, requestID: run.requestID, checkout: run.checkout, branch: run.branch, plan: plan, jenkins: run.jenkins, gitlab: gitlab, createdAt: run.createdAt)
            switch binding.role {
            case .qualityGates: record.parameters = .qualityGates(Dictionary(uniqueKeysWithValues: QualityGate.allCases.map { ($0, value($0.profileField) == "true") }))
            case .beta: record.parameters = .beta(target: value(.target), rebase: value(.rebase), upload: value(.upload))
            default: record.parameters = .uiTests(plan)
            }
            record.status = run.status; record.queueURL = run.queueURL; record.buildURL = run.buildURL
            record.pipelineID = run.pipelineID; record.pipelineURL = run.pipelineURL; record.sha = run.sha
            record.jobs = run.jobs; record.allureURL = run.reportURL; record.error = run.error
            return record
        }
        self.ciMonitor.updateRuns(self.remoteTests.runs + current, jenkins: self.jenkinsSettings.connection)
    }
    private func applyProfileServices() {
        guard let services = self.activeProfile?.profile.services else { return }
        self.ci.branchOwnerPattern = services.branchOwnerPattern
        self.ciMonitor.branchOwnerPattern = services.branchOwnerPattern
        if let address = services.jenkinsURL { self.jenkinsSettings.address = address }
        if let address = services.gitLabURL { self.ciSettings.address = address }
        if let path = services.gitLabProject { self.ciSettings.projectPath = path }
    }
    func requestRemoteProfile(snapshot: ProfileSnapshot, action: ActionDefinition, parameters: [String: String], reviewed: ProfileRemoteContract? = nil) {
        Task {
            do { _ = try await self.submitRemoteProfile(snapshot: snapshot, action: action, parameters: parameters, reviewed: reviewed) }
            catch { self.message = text("profile.action.error") + ": " + String(describing: error) }
        }
    }
    func submitRemoteProfile(snapshot: ProfileSnapshot, action: ActionDefinition, parameters: [String: String], requestID: UUID = UUID(), reviewed: ProfileRemoteContract? = nil, expected: ProjectContext? = nil, beforeSubmit: (() async throws -> Void)? = nil) async throws -> ProfileRemoteRun {
        guard let current = expected ?? self.project, expected == nil || self.projects.contains(current), let jenkins = self.jenkinsSettings.connection,
              snapshot.profile.services?.jenkinsURL == jenkins.baseURL.absoluteString,
              !self.switchingBranch, !self.admissionsClosed else { throw CIError.invalidConfiguration }
        let gitlab = self.ciSettings.connection(forCheckout: current.path, services: snapshot.profile.services)
        if action.remote?.tracking == .gitLabPipeline {
            guard let gitlab, snapshot.profile.services?.gitLabURL == gitlab.baseURL.absoluteString,
                  snapshot.profile.services?.gitLabProject == gitlab.projectPath else { throw CIError.invalidConfiguration }
        }
        try self.profileStore.verify(snapshot)
        let execution = ProfileExecution(snapshot: snapshot, actionID: action.id, parameters: parameters)
        return try await self.profileRemote.submit(id: requestID, checkout: current, execution: execution, jenkins: jenkins, gitlab: gitlab, reviewed: reviewed) {
            let checked = try await Task.detached { try EnvironmentInspector.project(path: current.path, developerDirectory: current.developerDirectory, appleTarget: current.appleTarget) }.value
            guard checked == current, self.projects.contains(current), self.activeProfile == snapshot,
                  self.jenkinsSettings.connection == jenkins, self.ciSettings.connection(forCheckout: current.path, services: snapshot.profile.services) == gitlab,
                  !self.switchingBranch, !self.admissionsClosed else { throw ProfileError.revision }
            try await beforeSubmit?()
            guard self.activeProfile == snapshot, self.jenkinsSettings.connection == jenkins,
                  self.projects.contains(current), !self.switchingBranch, !self.admissionsClosed else { throw ProfileError.revision }
        }
    }
}


extension TaskCoordinator {
    /// Register a chat checkout without changing the desktop's selected project or active task.
    func bindPanelCheckout(_ path: String) async throws -> ProjectContext {
        let normalized = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let existing = projects.first { $0.path == normalized }
        let target = existing?.appleTarget ?? activeProfile?.profile.appleTarget
        let checked = try await Task.detached { try EnvironmentInspector.project(path: normalized, developerDirectory: existing?.developerDirectory, appleTarget: target) }.value
        if let index = projects.firstIndex(where: { $0.path == checked.path }) { projects[index] = checked }
        else { projects.append(checked) }
        saveProjects(); return checked
    }
    func refreshPanelContext(_ path: String) async {
        let interval = FramePerformanceTrace.begin("Panel heartbeat")
        defer { FramePerformanceTrace.end("Panel heartbeat", interval) }
        let revision = branchRevision
        guard !switchingBranch, !hasGitOperation, let old = projects.first(where: { $0.path == path }),
              let checked = try? await simulatorServices.inspect(old),
              !switchingBranch, !hasGitOperation, branchRevision == revision,
              let index = projects.firstIndex(of: old), checked != old else { return }
        projects[index] = checked; saveProjects()
    }
    /// Explicit local branch switching uses the same checkout gate as the native branch picker.
    func switchPanelBranch(_ name: String, project: ProjectContext) async throws {
        try await self.builds.recoverQueueHistory()
        try Task.checkCancellation()
        _ = try self.startBranchSwitch(name, project: project, requestID: UUID())
    }
    /// Setup uses native system dialogs and can complete with the main Mimic window closed.
    func panelSetup(_ operation: String, project: ProjectContext?) async throws {
        guard !admissionsClosed else { throw MimicError.changedCheckout }
        if operation == "appearance" { openSettings(group: .appearance); showPanel?(); return }
        if operation == "profile" { importProfile(checkout: project?.path); return }
        guard let project, let index = projects.firstIndex(of: project), !switchingBranch else { throw MimicError.changedCheckout }
        if operation == "xcode" {
            let panel = NSOpenPanel(); panel.directoryURL = URL(fileURLWithPath: "/Applications"); panel.canChooseDirectories = false
            guard panel.runModal() == .OK, let url = panel.url else { return }
            let developer = url.appendingPathComponent("Contents/Developer").path
            guard FileManager.default.fileExists(atPath: developer + "/usr/bin/xcodebuild") else { throw MimicError.changedCheckout }
            projects[index].developerDirectory = developer
        } else if operation == "target" {
            let panel = NSOpenPanel(); panel.directoryURL = URL(fileURLWithPath: project.path); panel.canChooseDirectories = false
            panel.allowedContentTypes = [.init(filenameExtension: "xcworkspace") ?? .data, .init(filenameExtension: "xcodeproj") ?? .data]
            guard panel.runModal() == .OK, let url = panel.url, url.path.hasPrefix(project.path + "/") else { return }
            var configurationProject: String?
            if url.pathExtension == "xcworkspace" {
                panel.allowedContentTypes = [.init(filenameExtension: "xcodeproj") ?? .data]; panel.message = text("profile.configuration.project")
                guard panel.runModal() == .OK, let source = panel.url, source.path.hasPrefix(project.path + "/") else { return }
                configurationProject = String(source.path.dropFirst(project.path.count + 1))
            }
            projects[index].appleTarget = AppleTarget(path: String(url.path.dropFirst(project.path.count + 1)), configurationProject: configurationProject)
        } else if operation == "xcodeMCP" { await builds.xcode.connect(project: project) }
        else { throw MimicError.changedCheckout }
        saveProjects()
    }
}

extension TaskCoordinator {
    func panelBranches(_ project: ProjectContext, origin: Bool) async throws -> [LocalBranch] {
        if origin { return try await branchService.originBranches(project) }
        return try await branchService.branches(project)
    }
}
