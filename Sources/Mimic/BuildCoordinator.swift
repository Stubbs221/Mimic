//
//  BuildCoordinator.swift
//  Mimic
//
//  Created by Василий Маслов on 04.10.2026.
import AppKit
import Combine
import Darwin
import Foundation
import MimicCore
import os

/// Build execution outlives every observer. TaskCoordinator admits it to the same global queue.
@MainActor final class BuildCoordinator: ObservableObject {
    @Published private(set) var records: [BuildActivity] = []
    @Published var draft = BuildParameters()
    @Published private(set) var catalogue = BuildCatalogue()
    @Published private(set) var loading = false
    @Published private(set) var catalogueProgress: BuildCatalogueProgress?
    @Published var message = ""
    @Published var pinned = false
    @Published var overlayWidth: CGFloat = BuildActivityPanel.preferredWidth
    @Published private(set) var manualSubmitting = false
    @Published var selectedID: UUID?
    @Published private(set) var revision = UUID()
    @Published var xcodeSimulatorConfirmed = false
    let xcode: XcodeBuildConnection
    private let store: BuildHistoryStore
    private let helper: URL
    private let defaults: UserDefaults
    private let inspect: @Sendable (ProjectContext) async throws -> ProjectContext
    private let resolveDeveloper: @Sendable (ProjectContext) async throws -> String
    private let makeCommand: @Sendable (BuildActivity, String?) throws -> CommandSpec
    private let makeStageCommand: @Sendable (BuildActivity, BuildStage, CommandSpec) throws -> CommandSpec
    private let readResult: @Sendable (BuildActivity, Data) -> BuildResult
    private let presentationDiscover: @Sendable (ProjectContext, String, Bool, String?, String?) async throws -> BuildCatalogue
    private let discover: @Sendable (ProjectContext, String, Bool, String?, String?) async throws -> BuildCatalogue
    private let validateSelection: @Sendable (ProjectContext, String, Bool, String?, String?) async throws -> BuildCatalogue
    private let discoveryService: BuildDiscovery
    private let usesDiscoveryService: Bool
    var artifactLeases: Set<UUID> = []
    var checkPreparation: (ProjectContext, BuildParameters, UUID) async throws -> Void = { _, _, _ in }
    var artifactRoot: URL { store.directory }
    private var sourceMonitor: Task<Void, Never>?
    private var changeSnapshots: [UUID: GitActivitySnapshot] = [:]
    private var outputs: [UUID: BuildOutput] = [:]
    private var testProgress: [UUID: BuildTestProgress] = [:]
    private var buildEvents: BuildEventStream?
    private var buildEventsMonitor: Task<Void, Never>?
    private var savedTails: [UUID: [String]] = [:]
    private var workers: [UUID: BuildOutputWorker] = [:]
    private var logTruncation = Set<UUID>()
    let historyLoadedCompletely: Bool
    @Published private(set) var queueHistoryReady: Bool
    private var ledger: [String: Admission] = [:]
    private var historyReload: Task<HistorySnapshot, Never>?
    private var observedHistoryRecoveries: [UUID: Task<Void, Error>] = [:]
    private var historyWrite: Task<Void, Error>?
    private var historySnapshotRepair: Task<Void, Never>?
    private var historyDirty = false
    private var dirtyRequestIDs = Set<String>()
    private var queuedCancellations: [UUID: BuildActivity] = [:]
    var hasUnflushedHistory: Bool { historyWrite != nil || historyDirty }
    private var pendingAdmissions: [UUID: (payload: BuildAdmissionPayload, task: Task<BuildActivity, Error>, order: UInt64)] = [:]
    private var nextAdmissionOrder: UInt64 = 0
    private var responseFileSupport: [String: Bool] = [:]
    private var workflowCancellations: [String: BridgeValue] = [:]
    private var workflowCancellationsLoaded = false
    private var dirtyWorkflowCancellationIDs = Set<String>()
    private var resultQueries: [UUID: Task<BuildResult, Error>] = [:]
    private var resultRemovalAttempts: Set<UUID>
    private var diagnosticQueries: [UUID: (revision: Int?, task: Task<(prompt: String, truncated: Bool), Never>)] = [:]
    private var recentResults: [BuildResultStore.Snapshot] = []
    private var finishingIDs: Set<UUID> = []
    private var session: PTYSession?
    private var continuationTask: Task<Void, Never>?
    private var productChoice: CheckedContinuation<BuildProduct, Error>?
    private var preparation: Task<Void, Never>?
    private var updateTimer: Task<Void, Never>?
    private var launchID: UUID?
    private var catalogueRevision = UUID()
    private var catalogueContext: ProjectContext?
    private var catalogueScheme = ""
    private var catalogueDeveloper = ""
    private var restoredContext: ProjectContext?
    private var restoredProfile = ""
    private var presentationRequest: (profile: String, project: ProjectContext, scheme: String, tests: Bool, task: Task<Void, Never>)?
    private var preloadTask: Task<Void, Never>?
    @Published private(set) var catalogueLoadedAt: Date?
    var catalogueStale: Bool { catalogueLoadedAt.map { Date().timeIntervalSince($0) >= 600 } ?? true }

    private var stopped = false
    private var draftKey: String?
    private var renderBatch = Data()
    private let signposter = OSSignposter(subsystem: "local.vmaslov.Mimic", category: "BuildOutput")
    var schedule: () -> Void = { }
    var currentProject: () -> ProjectContext? = { nil }
    /// Additional registered chat contexts may enter the same FIFO without changing desktop selection.
    var currentProfile: () -> ProfileSnapshot? = { nil }
    var acceptsProject: (ProjectContext) -> Bool = { _ in false }
    var acceptsMacroBuild: (UUID, ProjectContext) -> Bool = { _, _ in false }
    private func accepts(_ project: ProjectContext, activityID: UUID? = nil) -> Bool {
        currentProject() == project || acceptsProject(project) || activityID.map { acceptsMacroBuild($0, project) } == true
    }
    var mayAdmit: () -> Bool = { true }
    var queuePositionForActivity: (UUID) -> Int? = { _ in nil }
    var otherLocalBlocker: (ProjectContext) -> UUID? = { _ in nil }
    var showResult: (UUID) -> Void = { _ in }
    var showOverlay: (UUID) -> Void = { _ in }
    @Published var overlaySelection: UUID?
    var showSimulator: (BuildActivity) -> Void = { _ in }
    /// Fresh evidence that the Xcode owning an uncertain activity is idle; unset keeps the manual acknowledgement only.
    var confirmsXcodeIdle: ((BuildActivity) async -> Bool)?
    var inspectXcodeState: ((BuildActivity) async -> XcodeRecoveryObservation)?
    private var xcodeChecks: [UUID: Task<XcodeRecoveryObservation, Never>] = [:]
    private var unknownResolver: Task<Void, Never>?
    var terminalOutput: ((UUID, Data) -> Void)?
    private var terminalOwner: UUID?
    struct Admission: Codable, Sendable { let project: ProjectContext; let parameters: BuildParameters; let source: String; var record: BuildActivity? = nil }
    struct HistorySnapshot: Sendable {
        let records: [BuildActivity]
        let ledger: [String: Admission]
        let dirtyRequestIDs: Set<String>
        let failed: Bool
    }

    init(directory: URL, helper: URL, defaults: UserDefaults, history: HistorySnapshot? = nil, inspect: @escaping @Sendable (ProjectContext) async throws -> ProjectContext = { project in
        try await Task.detached { try EnvironmentInspector.project(path: project.path, developerDirectory: project.developerDirectory, appleTarget: project.appleTarget) }.value
    }, resolveDeveloper: @escaping @Sendable (ProjectContext) async throws -> String = { project in
        let directory: String
        if let selected = project.developerDirectory { directory = selected } else { directory = await Task.detached { EnvironmentInspector.capture("/usr/bin/xcode-select", ["-p"]).1 }.value }
        guard !directory.isEmpty else { throw BuildError.configuration }; return directory
    }, makeCommand: @escaping @Sendable (BuildActivity, String?) throws -> CommandSpec = { record, resultPath in
        var project = record.project; project.developerDirectory = record.selectedDeveloperDirectory
        let base = resultPath.map { URL(fileURLWithPath: $0).deletingPathExtension().path }
        return try record.parameters.command(project: project, resultBundlePath: resultPath, derivedDataPath: record.compilationDerivedDataPath ?? record.preparedDerivedDataPath ?? base.map { $0 + "-DerivedData" }, enumerationPath: base.map { $0 + ".tests.json" })
    }, makeStageCommand: @escaping @Sendable (BuildActivity, BuildStage, CommandSpec) throws -> CommandSpec = { _, _, command in command }, discover: (@Sendable (ProjectContext, String, Bool, String?, String?) async throws -> BuildCatalogue)? = nil,
       validateSelection: (@Sendable (ProjectContext, String, Bool, String?, String?) async throws -> BuildCatalogue)? = nil, discoveryService: BuildDiscovery = .shared,
       readResult: @escaping @Sendable (BuildActivity, Data) -> BuildResult = { BuildResultReader.read(record: $0, output: $1) },
       xcode: XcodeBuildConnection = XcodeBuildConnection()) {
        let store = BuildHistoryStore(directory: directory)
        self.store = store; self.helper = helper; self.defaults = defaults; self.inspect = inspect
        self.discoveryService = discoveryService; self.xcode = xcode
        self.usesDiscoveryService = discover == nil
        self.discover = discover ?? { project, scheme, tests, id, revision in try await discoveryService.catalogue(project: project, scheme: scheme, includeTestPlans: tests, profileID: id, profileRevision: revision) };
        self.presentationDiscover = discover ?? { project, scheme, tests, id, revision in try await discoveryService.catalogue(project: project, scheme: scheme, includeTestPlans: tests, profileID: id, profileRevision: revision, useCache: true) }
        self.validateSelection = validateSelection ?? discover ?? { project, scheme, tests, id, revision in try await discoveryService.selectionCatalogue(project: project, scheme: scheme, includeTestPlans: tests, profileID: id, profileRevision: revision) }
        self.resolveDeveloper = resolveDeveloper; self.makeCommand = makeCommand; self.makeStageCommand = makeStageCommand
        self.readResult = readResult
        let history = history ?? Self.readHistory(store)
        historyLoadedCompletely = !history.failed
        queueHistoryReady = !history.failed
        records = history.records
        ledger = history.ledger
        resultRemovalAttempts = Self.removedResultIDs(in: history, store: store)
        dirtyRequestIDs = history.failed ? [] : history.dirtyRequestIDs
        if history.failed { message = text("history.error") }
        else if !records.isEmpty || !dirtyRequestIDs.isEmpty { persist() }
    }

    private nonisolated static func removedResultIDs(in history: HistorySnapshot, store: BuildHistoryStore) -> Set<UUID> {
        let results = BuildResultStore(root: store.directory)
        return Set(history.ledger.values.compactMap { admission in
            guard let record = admission.record, let target = record.cleanupActivityID else { return nil }
            if record.cleanupResultRemovalStarted == true { return target }
            // Older receipts already recorded the exact identities of successfully removed artifacts.
            let resultPath = results.url(target).path
            let wasRemoved = record.cleanupArtifacts?.contains { artifact in
                artifact.path == resultPath && record.cleanupRemoved?.contains(artifact.id) == true
            }
            return wasRemoved == true ? target : nil
        })
    }

    /// The native owner reads both files before exposing the coordinator to observers or admitting requests.
    nonisolated static func loadHistory(directory: URL) async -> HistorySnapshot {
        await loadHistory(store: BuildHistoryStore(directory: directory))
    }

    private nonisolated static func loadHistory(store: BuildHistoryStore) async -> HistorySnapshot {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: readHistory(store))
            }
        }
    }

    private nonisolated static func readHistory(_ store: BuildHistoryStore) -> HistorySnapshot {
        var saved: [BuildActivity] = []
        var ledger: [String: Admission] = [:]
        var failed = false
        do { saved = try store.loadSnapshot() } catch { failed = true }
        do {
            let path = store.directory.appendingPathComponent("requests.json")
            ledger = try JSONDecoder().decode([String: Admission].self, from: Data(contentsOf: path))
        } catch CocoaError.fileReadNoSuchFile {
        } catch { failed = true }
        do {
            let journal = BuildRequestJournal<Admission>(directory: store.directory)
            ledger.merge(try journal.load(), uniquingKeysWith: { _, updated in updated })
        } catch { failed = true }

        // Repair old duplicate rows, preferring facts from a build that actually started.
        var records: [BuildActivity] = []
        var indices: [UUID: Int] = [:]
        for record in saved {
            if let index = indices[record.id] {
                if prefersHistoryRecord(record, over: records[index]) { records[index] = record }
            } else {
                indices[record.id] = records.count
                records.append(record)
            }
        }
        let recoveredAt = Date()
        var dirtyRequestIDs = Set<String>()
        for (key, admission) in ledger {
            guard let record = admission.record, key == record.id.uuidString else { continue }
            if record.status == .cancelled && record.phase == "build.phase.queued" {
                ledger[key]?.record?.phase = "build.phase.cancelled"
                dirtyRequestIDs.insert(key)
            }
            if let index = indices[record.id] {
                if prefersHistoryRecord(record, over: records[index]) { records[index] = record }
            } else if record.status.isPending || record.status == .unknown && record.queueReleased != true {
                records.append(record)
            }
        }
        records = records.map { saved in
            var record = BuildHistoryStore.recoverAfterRestart(saved, at: recoveredAt)
            if record.status == .cancelled && record.phase == "build.phase.queued" {
                record.phase = "build.phase.cancelled"
            }
            return record
        }
        // Either file can be ahead after an interrupted write. An ID in either is already known.
        for record in records {
            let key = record.id.uuidString
            if !sameRequestRevision(ledger[key]?.record, record) { dirtyRequestIDs.insert(key) }
            ledger[key] = Admission(project: record.project, parameters: record.parameters, source: record.source, record: record)
        }
        return .init(records: records, ledger: ledger, dirtyRequestIDs: dirtyRequestIDs, failed: failed)
    }

    private nonisolated static func prefersHistoryRecord(_ candidate: BuildActivity, over previous: BuildActivity) -> Bool {
        if (previous.startedAt == nil) != (candidate.startedAt == nil) { return candidate.startedAt != nil }
        // Queue checks can advance a lost attempt's revision without establishing its outcome.
        if confirmsXcodeOutcome(candidate, for: previous) { return true }
        if confirmsXcodeOutcome(previous, for: candidate) { return false }

        // Recovery advances the displayed revision. Compare the last durable evidence.
        let candidateWasRecovered = isProvisionalRecovery(candidate)
        let previousWasRecovered = isProvisionalRecovery(previous)
        let candidateRevision = (candidate.stateRevision ?? 0) - (candidateWasRecovered ? 1 : 0)
        let previousRevision = (previous.stateRevision ?? 0) - (previousWasRecovered ? 1 : 0)
        if candidateRevision != previousRevision { return candidateRevision > previousRevision }
        if candidateWasRecovered != previousWasRecovered { return previousWasRecovered }

        // Old Xcode snapshots used the same unknown state for restart recovery and lost replies.
        // At the same revision, only a confirmed outcome supersedes that uncertainty.
        guard previous.restartRecoveryRevision == nil, previousRevision > 0,
              previous.parameters.backend == .xcodeMCP, previous.startedAt != nil,
              previous.status == .unknown, previous.tracking == .lost else { return false }
        return [.succeeded, .failed, .cancelled].contains(candidate.status)
    }

    private nonisolated static func isUncertainXcodeAttempt(_ record: BuildActivity) -> Bool {
        record.parameters.backend == .xcodeMCP && record.startedAt != nil && record.status == .unknown && record.tracking == .lost
    }

    private nonisolated static func confirmsXcodeOutcome(_ saved: BuildActivity, for uncertain: BuildActivity) -> Bool {
        isUncertainXcodeAttempt(uncertain) && saved.id == uncertain.id && saved.createdAt == uncertain.createdAt
            && saved.startedAt == uncertain.startedAt && saved.parameters.backend == .xcodeMCP
            && [.succeeded, .failed, .cancelled].contains(saved.status)
    }

    private nonisolated static func isProvisionalRecovery(_ record: BuildActivity) -> Bool {
        if let recoveryRevision = record.restartRecoveryRevision {
            return recoveryRevision == record.stateRevision
        }
        // Older snapshots marked interrupted activities as lost even if the build had started.
        return record.status == .interrupted && record.tracking == .lost && (record.stateRevision ?? 0) > 0
    }

    private nonisolated static func sameRequestRevision(_ previous: BuildActivity?, _ record: BuildActivity) -> Bool {
        guard let previous else { return false }
        return previous.status == record.status && previous.stateRevision == record.stateRevision && previous.createdAt == record.createdAt
            && previous.project == record.project && previous.parameters == record.parameters
            && previous.restartRecoveryRevision == record.restartRecoveryRevision
    }
    /// Preflight awaits happen before a queued record exists; development replacement must wait for them too.
    @Published private(set) var admittingCount = 0
    var busy: Bool { launchID != nil || records.contains { $0.status == .unknown && $0.queueReleased != true } }
    var hasPending: Bool { busy || records.contains { $0.status.isPending } }
    var schedulableRecords: [BuildActivity] { records.filter { queuedCancellations[$0.id] == nil } }
    var next: BuildActivity? { schedulableRecords.filter { $0.status == .queued }.min { $0.createdAt < $1.createdAt } }
    var active: BuildActivity? { records.first { $0.id == launchID } }
    var pendingCount: Int { records.filter { $0.status == .queued }.count }
    var automaticOverlayActivity: BuildActivity? { active ?? records.last { $0.startedAt != nil } }
    var overlayActivity: BuildActivity? { overlaySelection.flatMap(activity) ?? automaticOverlayActivity }
    /// History is immutable presentation input; viewing a failure only changes its durable acknowledgement.
    func panelActivity(project: ProjectContext) -> BuildActivity? {
        let scoped = records.filter { $0.project == project }
        if let pending = scoped.first(where: { $0.status == .running || $0.status == .preparing }) ?? scoped.first(where: { $0.status == .queued }) { return pending }
        if let unknown = scoped.last(where: { $0.status == .unknown && $0.queueReleased != true }) { return unknown }
        let previousFailure = scoped.last(where: { [.failed, .interrupted, .unknown].contains($0.status) })
        let acknowledged = previousFailure.map { defaults.string(forKey: failureViewedKey(project)) == $0.id.uuidString } ?? true
        if acknowledged, let latest = scoped.last, latest.status == .succeeded,
           (previousFailure == nil || (latest.finishedAt ?? latest.createdAt).timeIntervalSince1970 > defaults.double(forKey: failureViewedKey(project) + ".at")),
           (latest.finishedAt ?? latest.createdAt).addingTimeInterval(5) > .now { return latest }
        guard let failure = scoped.last(where: { [.failed, .interrupted, .unknown].contains($0.status) }),
              defaults.string(forKey: failureViewedKey(project)) != failure.id.uuidString else { return nil }
        return failure
    }
    var panelActivity: BuildActivity? { currentProject().flatMap { panelActivity(project: $0) } }
    private func failureViewedKey(_ project: ProjectContext) -> String {
        "build.failureViewed." + project.path + "|" + project.branch + "|" + (project.appleTarget?.path ?? "")
    }
    func markResultViewed(_ id: UUID) {
        guard let record = activity(id), [.failed, .interrupted, .unknown].contains(record.status),
              records.last(where: { $0.project == record.project && [.failed, .interrupted, .unknown].contains($0.status) })?.id == id else { return }
        defaults.set(id.uuidString, forKey: failureViewedKey(record.project)); defaults.set(Date().timeIntervalSince1970, forKey: failureViewedKey(record.project) + ".at"); revision = UUID()
    }
    var panelBusy: Bool { manualSubmitting || pendingAdmissions.values.contains { $0.payload.project.path == currentProject()?.path } || records.contains { $0.project == currentProject() && ($0.status.isPending || $0.status == .unknown && $0.queueReleased != true) } }
    var draftCompatible: Bool {
        return catalogueContext == currentProject() && catalogueScheme == draft.scheme && (try? catalogue.validate(draftFor(.build))) != nil
    }
    var testsCompatible: Bool {
        guard catalogueContext == currentProject(), catalogueScheme == draft.scheme, draft.testTarget != nil else { return false }
        let parameters = draftFor(.test)
        return (try? parameters.validate()) != nil && (try? catalogue.validate(parameters)) != nil
    }
    /// An older scheme's catalogue can remain visible to build settings while its target list reloads.
    var panelTestTargets: [BuildTestTarget] {
        guard catalogueContext == currentProject(), catalogueScheme == draft.scheme else { return [] }
        return catalogue.testTargets ?? []
    }
    var availableTests: BuildTestCatalogue? {
        guard let project = currentProject() else { return nil }
        return testCatalogue(project: project, parameters: draft, developer: catalogueDeveloper)
    }

    /// Compact actions use the same draft and admission ledger; opening a picker never submits work.
    func draftFor(_ operation: BuildOperation, intent: BuildIntent? = nil) -> BuildParameters {
        var parameters = draft; parameters.operation = operation; parameters.intent = intent
        parameters.backend = .cli; parameters.workspaceTab = ""
        parameters.platform = catalogue.destinations.first { $0.id == parameters.destinationID }?.platform
        if operation == .test, let target = parameters.testTarget {
            parameters.backend = .cli; parameters.workspaceTab = ""; parameters.testIdentifiers = []
            parameters.testPlan = catalogue.testTargets?.first(where: { $0.name == target })?.testPlan ?? parameters.testPlan
        }
        if operation == .build { parameters.testTarget = nil; parameters.testIdentifiers = []; if intent != .catalogue { parameters.testPlan = "" } }
        if parameters.backend == .xcodeMCP, intent != .run { parameters.scheme = ""; parameters.configuration = ""; parameters.destinationID = ""; parameters.testPlan = ""; parameters.platform = nil }
        if intent == .run { parameters.backend = .xcodeMCP; parameters.workspaceTab = "" }
        return parameters
    }
    func perform(_ operation: BuildOperation = .build, intent: BuildIntent? = nil) {
        guard !panelBusy, let project = currentProject() else { return }
        manualSubmitting = true
        saveDraft(project: project)
        Task {
            defer { manualSubmitting = false }
            do {
                if self.draft.backend == .cli && (self.catalogueContext != project || self.catalogueScheme != self.draft.scheme) {
                    await self.refreshCatalogue(project: project)
                }
                let parameters = self.draftFor(operation, intent: intent)
                try parameters.validate()
                if parameters.backend == .cli, try await resolveDeveloper(project) != catalogueDeveloper {
                    await refreshCatalogue(project: project); throw BuildError.configuration
                }
                _ = try await submit(id: UUID(), project: project, parameters: parameters, source: "Mimic", simulatorConfirmed: parameters.backend == .xcodeMCP && (parameters.intent == .run || xcodeSimulatorConfirmed), owner: "desktop")
            }
            catch { message = text("build.error." + ((error as? WorkflowFieldError)?.code ?? (error as? BuildError)?.rawValue ?? "unavailable")) }
        }
    }
    func chooseProduct(_ productID: String, activityID: UUID) throws {
        guard launchID == activityID, active?.stage == .products, let product = active?.products?.first(where: { $0.id == productID }), let choice = productChoice else { throw BuildError.context }
        productChoice = nil; update(activityID) { $0.selectedProductID = productID }; choice.resume(returning: product)
    }
    var selected: BuildActivity? { records.first { $0.id == selectedID } }
    func lastLines(_ id: UUID) -> [String] {
        let interval = signposter.beginInterval("Tail")
        defer { signposter.endInterval("Tail", interval) }
        if let output = outputs[id] { return output.lastLines }
        if let tail = savedTails[id] { return tail }
        let tail = BuildOutput.savedTail(output(id))
        savedTails[id] = tail; return tail
    }
    func output(_ id: UUID) -> Data {
        if let output = outputs[id] { return output.bytes }
        return Self.savedOutput(at: store.logURL(id))
    }
    private nonisolated static func savedOutput(at url: URL) -> Data {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return Data() }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_size > 0 else { return Data() }
        let count = min(Int(status.st_size), 512 * 1024)
        let offset = UInt64(status.st_size) - UInt64(count)
        guard (try? handle.seek(toOffset: offset)) != nil else { return Data() }
        let bytes = (try? handle.read(upToCount: count)) ?? Data()
        return Data(BuildOutput.slice(bytes, after: 0, limit: bytes.count).text.utf8)
    }

    /// A preflight failure can have a result without any compiler transcript.
    func hasHistoryOutput(_ id: UUID) -> Bool {
        if let output = outputs[id] { return !output.bytes.isEmpty }
        guard let log = savedLogURL(id),
              let size = try? log.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return false }
        return size > 0
    }

    // MARK: - Configuration and admission

    /// Startup and checkout selection restore saved data before validating the catalogue in the background.
    func preloadCatalogue(project: ProjectContext) {
        preloadTask?.cancel()
        preloadTask = Task { [weak self] in
            guard let self, !self.stopped else { return }
            await self.restoreDraft(project: project)
            guard !Task.isCancelled, self.currentProject() == project, self.draft.backend == .cli else { return }
            await self.refreshCatalogue(project: project)
        }
    }

    /// View creation only restores local preferences. Discovery reuses unchanged saved metadata.
    func refreshCatalogue(project: ProjectContext, scheme: String? = nil, includeTestPlans: Bool = false, force: Bool = false) async {
        let chosen = scheme ?? draft.scheme
        let profile = currentProfile().map { $0.id + ":" + $0.revision } ?? ""
        if let request = presentationRequest, request.profile == profile, request.project == project, request.scheme == chosen, request.tests == includeTestPlans {
            await request.task.value; return
        }
        let task = Task { await self.loadCatalogue(project: project, scheme: scheme, includeTestPlans: includeTestPlans, force: force) }
        presentationRequest = (profile, project, chosen, includeTestPlans, task)
        await task.value
        if presentationRequest?.profile == profile, presentationRequest?.project == project, presentationRequest?.scheme == chosen, presentationRequest?.tests == includeTestPlans { presentationRequest = nil }
    }

    private func loadCatalogue(project: ProjectContext, scheme: String?, includeTestPlans: Bool, force: Bool) async {
        let token = UUID(), profile = currentProfile(); catalogueRevision = token; loading = true; message = ""
        catalogueProgress = .init()
        var progressMonitor: Task<Void, Never>?
        defer { progressMonitor?.cancel(); if catalogueRevision == token { loading = false; catalogueProgress = nil } }
        do {
            let developer = try await resolveDeveloper(project)
            let key = "build.configuration." + project.path + "|" + developer
            guard catalogueRevision == token, currentProject() == project, currentProfile() == profile else { return }
            if draftKey != key {
                draftKey = key
                draft = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(BuildParameters.self, from: $0) } ?? .init()
                if defaults.data(forKey: key + ".selectionContext").flatMap({ try? JSONDecoder().decode(ProjectContext.self, from: $0) }) != project { draft.testIdentifiers = [] }
            }
            let chosen = scheme ?? draft.scheme
            var captured = project; captured.developerDirectory = developer
            let tests = true
            if usesDiscoveryService {
                progressMonitor = Task { [captured] in
                    while !Task.isCancelled {
                        let progress = await discoveryService.progress(project: captured, scheme: chosen, includeTestPlans: tests, profileID: profile?.id, profileRevision: profile?.revision)
                        guard !Task.isCancelled, catalogueRevision == token, currentProject() == project, currentProfile() == profile else { return }
                        if let progress, catalogueProgress != progress { catalogueProgress = progress }
                        do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                    }
                }
            }
            let result = try await (force ? discover : presentationDiscover)(captured, chosen, true, profile?.id, profile?.revision)
            guard catalogueRevision == token, currentProject() == project, currentProfile() == profile else { return }
            let cached = await discoveryService.cachedCatalogue(project: captured, scheme: chosen, includeTestPlans: true, profileID: profile?.id, profileRevision: profile?.revision)
            guard catalogueRevision == token, currentProject() == project, currentProfile() == profile else { return }
            catalogueLoadedAt = cached?.loadedAt ?? Date(); catalogue = result; catalogueContext = project; catalogueScheme = chosen; catalogueDeveloper = developer
            if let targets = result.testTargets, !targets.contains(where: { $0.name == draft.testTarget }) { draft.testTarget = targets.first?.name }
            if !result.schemes.contains(draft.scheme) { draft.scheme = "" }
            if !result.configurations.contains(draft.configuration) { draft.configuration = result.configurations.contains("Debug") ? "Debug" : "" }
            if !result.destinations.contains(where: { $0.id == draft.destinationID }) { draft.destinationID = "" }
            if includeTestPlans || draft.operation == .test, !result.testPlans.contains(draft.testPlan) { if !draft.testPlan.isEmpty { draft.testIdentifiers = [] }; draft.testPlan = "" }
        } catch { if catalogueRevision == token { message = text("build.error." + ((error as? BuildError)?.rawValue ?? "catalogue")) } }
        if catalogueRevision == token { loading = false }
    }
    func restoreDraft(project: ProjectContext) async {
        let profile = currentProfile().map { $0.id + ":" + $0.revision } ?? ""
        guard restoredContext != project || restoredProfile != profile else { return }
        presentationRequest = nil
        restoredContext = project; restoredProfile = profile
        catalogueLoadedAt = nil
        catalogueRevision = UUID(); loading = false; catalogueProgress = nil; catalogueContext = nil; catalogue = .init(); xcodeSimulatorConfirmed = false
        guard let developer = try? await resolveDeveloper(project), currentProject() == project, restoredProfile == profile else { return }
        let key = "build.configuration." + project.path + "|" + developer; draftKey = key
        draft = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(BuildParameters.self, from: $0) } ?? .init()
        draft.backend = .cli; draft.workspaceTab = ""
        if defaults.data(forKey: key + ".selectionContext").flatMap({ try? JSONDecoder().decode(ProjectContext.self, from: $0) }) != project { draft.testIdentifiers = [] }
        var captured = project; captured.developerDirectory = developer
        let cached = await discoveryService.cachedCatalogue(project: captured, scheme: draft.scheme, profileID: currentProfile()?.id, profileRevision: currentProfile()?.revision)
        guard currentProject() == project, restoredProfile == profile else { return }
        if let cached { if let targets = cached.value.testTargets, !targets.contains(where: { $0.name == draft.testTarget }) { draft.testTarget = targets.first?.name }; catalogue = cached.value; catalogueLoadedAt = cached.loadedAt; catalogueContext = project; catalogueScheme = draft.scheme; catalogueDeveloper = developer }
    }
    func saveDraft(project: ProjectContext) {
        guard currentProject() == project, let key = draftKey else { return }
        defaults.set(try? JSONEncoder().encode(draft), forKey: key)
        defaults.set(try? JSONEncoder().encode(project), forKey: key + ".selectionContext")
    }
    func testCatalogue(project: ProjectContext, parameters: BuildParameters, developer: String) -> BuildTestCatalogue? {
        records.reversed().compactMap(\.testCatalogue).first { $0.matches(project: project, parameters: parameters, developer: developer) }
    }
    func panelDraft(project: ProjectContext, developer: String) -> BuildParameters {
        let key = "build.configuration." + project.path + "|" + developer
        var value = currentProject() == project && draftKey == key ? draft : defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(BuildParameters.self, from: $0) } ?? .init()
        let savedContext = defaults.data(forKey: key + ".selectionContext").flatMap { try? JSONDecoder().decode(ProjectContext.self, from: $0) }
        if savedContext != project { value.testIdentifiers = [] }
        value.intent = nil; value.backend = .cli; value.workspaceTab = ""
        return value
    }
    func savePanelDraft(_ parameters: BuildParameters, project: ProjectContext, developer: String) {
        let key = "build.configuration." + project.path + "|" + developer
        defaults.set(try? JSONEncoder().encode(parameters), forKey: key)
        defaults.set(try? JSONEncoder().encode(project), forKey: key + ".selectionContext")
        if currentProject() == project { draftKey = key; draft = parameters }
    }
    func submitDraft() {
        guard let project = currentProject() else { return }
        var parameters = draft
        parameters.platform = catalogue.destinations.first(where: { $0.id == parameters.destinationID })?.platform
        if parameters.backend == .xcodeMCP { parameters.scheme = ""; parameters.configuration = ""; parameters.destinationID = ""; parameters.testPlan = "" }
        if parameters.operation == .build { parameters.testIdentifiers = []; parameters.testPlan = "" }
        saveDraft(project: project)
        Task {
            do { _ = try await submit(id: UUID(), project: project, parameters: parameters, source: "Mimic", simulatorConfirmed: xcodeSimulatorConfirmed) }
            catch { message = text("build.error." + ((error as? WorkflowFieldError)?.code ?? (error as? BuildError)?.rawValue ?? "unavailable")) }
        }
    }
    /// Coalesces an identical in-flight request before any await and reserves its queue budget.
    /// Session-scoped callers can revalidate their context at the durable admission boundary.
    func submit(id: UUID, project: ProjectContext, parameters: BuildParameters, source: String, simulatorConfirmed: Bool = false, workflowID: String? = nil, sourceRequirement: BuildAdmissionSource = .optional, selectionID: UUID? = nil, cleanupArtifacts: [ManagedArtifact]? = nil, cleanupActivityID: UUID? = nil, cleanupPreviewID: UUID? = nil, expectedCases: [String: [String]]? = nil, owner: String? = nil, enqueue: Bool = false, preserveProducts: Bool = false, authorize: (() throws -> Void)? = nil) async throws -> BuildActivity {
        try authorize?()
        let payload = BuildAdmissionPayload(project: project, parameters: parameters, owner: owner, workflowID: workflowID, selectionID: selectionID, sourceRequirement: sourceRequirement, expectedCases: expectedCases, cleanupArtifacts: cleanupArtifacts, cleanupActivityID: cleanupActivityID, cleanupPreviewID: cleanupPreviewID, simulatorConfirmed: simulatorConfirmed, enqueue: enqueue, preserveProducts: preserveProducts)
        if let pending = pendingAdmissions[id] {
            guard pending.payload == payload else { throw BuildError.duplicate }
            return try await pending.task.value
        }
        if ledger[id.uuidString] != nil { return try await admit(id: id, payload: payload, source: source, authorize: authorize) }
        try parameters.validate()
        if historyLoadedCompletely { try checkAdmissionPolicy(id: id, project: project, owner: owner, workflowID: workflowID, enqueue: enqueue) }
        let task = Task {
            defer { self.pendingAdmissions[id] = nil }
            return try await self.admit(id: id, payload: payload, source: source, authorize: authorize)
        }
        pendingAdmissions[id] = (payload, task, nextAdmissionOrder)
        nextAdmissionOrder += 1
        return try await task.value
    }

    private func checkAdmissionPolicy(id: UUID, project: ProjectContext, owner: String?, workflowID: String?, enqueue: Bool) throws {
        // A request consulting the history can suspend before checking its reservation.
        let order = pendingAdmissions[id]?.order ?? nextAdmissionOrder
        let pending = pendingAdmissions.filter { $0.value.order < order && activity($0.key) == nil }
        let schedulable = schedulableRecords
        let queuedCount = schedulable.count { $0.status == .queued }
        guard ledger.count < 10_000, queuedCount + pending.count < 100 else { throw WorkflowFieldError("capacity", field: "queue", limit: 100) }
        let scoped = schedulable.filter { $0.id != id && $0.project.path == project.path && ($0.status.isPending || $0.status == .unknown && $0.queueReleased != true) }
        if !enqueue {
            let earlier = pending.filter { $0.value.payload.project.path == project.path }.min { $0.value.order < $1.value.order }
            if let existing = scoped.first?.id ?? earlier?.key ?? otherLocalBlocker(project) {
                throw WorkflowFieldError("busy", field: "enqueue", existingActivityID: existing)
            }
        } else {
            guard let workflowID, UUID(uuidString: workflowID) != nil else { throw WorkflowFieldError("workflowRequired", field: "workflowID") }
            let count = schedulable.filter { $0.id != id && $0.owner == owner && $0.workflowID == workflowID && $0.status == .queued }.count + pending.filter { $0.value.payload.owner == owner && $0.value.payload.workflowID == workflowID }.count
            guard count < WorkflowContract.pendingBudget else { throw WorkflowFieldError("pendingBudget", field: "enqueue", limit: WorkflowContract.pendingBudget) }
        }
    }

    /// A batch changes every queued record before rescheduling, so cancellation cannot start the next item.
    func cancelWorkflowPending(_ workflow: String, owner: String, requestID: UUID) async throws -> BridgeValue {
        if !workflowCancellationsLoaded {
            let saved = try await Self.loadWorkflowCancellations(store)
            if !workflowCancellationsLoaded {
                workflowCancellations = saved
                workflowCancellationsLoaded = true
            }
        }
        try Task.checkCancellation()
        let key = requestID.uuidString
        if let previous = workflowCancellations[key] {
            guard previous["owner"] == .string(owner), previous["workflowID"] == .string(workflow) else { throw BuildError.duplicate }
            try await flushHistory()
            schedule()
            return previous
        }
        guard activity(requestID) == nil, pendingAdmissions[requestID] == nil, workflowCancellations.count < 10_000 else { throw BuildError.duplicate }
        let scoped = records.filter { $0.owner == owner && $0.workflowID == workflow }
            .map { queuedCancellations[$0.id] ?? $0 }
        let queued = scoped.filter { $0.status == .queued }
        let cancelled = queued.map(\.id)
        for record in queued { stageQueuedCancellation(record) }
        let result: BridgeValue = .object(["owner": .string(owner), "workflowID": .string(workflow), "cancelled": try .encode(cancelled), "started": try .encode(scoped.filter { $0.status == .running || $0.status == .preparing || $0.status == .unknown }.map(\.id)), "finished": try .encode(scoped.filter { !$0.status.isPending && $0.status != .unknown }.map(\.id))])
        workflowCancellations[key] = result
        dirtyWorkflowCancellationIDs.insert(key)
        persist()
        try await flushHistory()
        schedule(); return result
    }

    private nonisolated static func loadWorkflowCancellations(_ store: BuildHistoryStore) async throws -> [String: BridgeValue] {
        try await Task.detached(priority: .utility) {
            let path = store.directory.appendingPathComponent("workflow-cancellations.json")
            var receipts: [String: BridgeValue] = [:]
            do {
                receipts = try JSONDecoder().decode([String: BridgeValue].self, from: Data(contentsOf: path))
            } catch CocoaError.fileReadNoSuchFile {
            } catch {
                throw BuildError.historyUnavailable
            }
            let journal = BuildRequestJournal<Admission>(directory: store.directory)
            do { receipts.merge(try journal.loadWorkflowCancellations(), uniquingKeysWith: { _, saved in saved }) }
            catch { throw BuildError.historyUnavailable }
            return receipts
        }.value
    }

    private func replayAdmission(_ id: UUID, matching payload: BuildAdmissionPayload,
                                 authorize: (() throws -> Void)? = nil) throws -> BuildActivity? {
        guard let admission = ledger[id.uuidString] else { return nil }
        try authorize?()
        let record = admission.record
        let productDirectory = store.directory.appendingPathComponent(id.uuidString + "-DerivedData").path
        guard (record?.compilationDerivedDataPath == productDirectory) == payload.preserveProducts,
              admission.project == payload.project, admission.parameters == payload.parameters,
              record?.owner == payload.owner, (record?.enqueue ?? false) == payload.enqueue,
              record?.workflowID == payload.workflowID, record?.selectionID == payload.selectionID,
              record?.cleanupArtifacts == payload.cleanupArtifacts, record?.cleanupActivityID == payload.cleanupActivityID,
              record?.cleanupPreviewID == payload.cleanupPreviewID, record?.requestedTestCases == payload.expectedCases,
              payload.sourceRequirement.accepts(record?.sourceProvenance?.admitted) else { throw BuildError.duplicate }
        guard let current = activity(id) else { throw BuildError.stopped }
        return current
    }

    /// Later submissions can validate concurrently, but cannot enter the checkout queue ahead of its reservations.
    private func waitForEarlierAdmissions(_ id: UUID, checkout: String) async throws {
        guard let order = pendingAdmissions[id]?.order else { return }
        while ledger[id.uuidString] == nil && pendingAdmissions.contains(where: { earlierID, admission in
            admission.order < order && admission.payload.project.path == checkout && !admission.task.isCancelled && activity(earlierID) == nil
        }) {
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    /// Ledger survives history eviction. A known ID can never start a second operation.
    private func admit(id: UUID, payload: BuildAdmissionPayload, source: String, authorize: (() throws -> Void)?) async throws -> BuildActivity {
        try Task.checkCancellation()
        let project = payload.project, parameters = payload.parameters
        let owner = payload.owner, workflowID = payload.workflowID, enqueue = payload.enqueue
        let admittedProfile = currentProfile(), admissionStarted = Date()
        self.admittingCount += 1
        defer { self.admittingCount -= 1 }
        try parameters.validate()
        if let workflowID {
            guard UUID(uuidString: workflowID) != nil else { throw BuildError.arguments }
        }
        guard parameters.backend != .cli || !payload.simulatorConfirmed else { throw BuildError.arguments }
        guard !payload.preserveProducts || parameters.backend == .cli && parameters.operation == .build && parameters.intent == nil else { throw BuildError.arguments }
        if needsHistoryReconciliation(id) {
            try await recoverAdmissionHistory(for: id)
            try authorize?()
        }
        if let replay = try replayAdmission(id, matching: payload) { return replay }
        guard !stopped, mayAdmit(), accepts(project, activityID: id) else { throw BuildError.context }
        if !historyLoadedCompletely { try checkAdmissionPolicy(id: id, project: project, owner: owner, workflowID: workflowID, enqueue: enqueue) }
        let actual = try await inspect(project)
        let developer = try await resolveDeveloper(project)
        guard actual == project, accepts(project, activityID: id), mayAdmit(), !stopped else { throw BuildError.context }
        if let replay = try replayAdmission(id, matching: payload, authorize: authorize) { return replay }
        if let blocker = readinessBlocker(project: project, parameters: parameters, simulatorConfirmed: payload.simulatorConfirmed, activityID: id) { throw blocker }
        if parameters.intent == .cleanup {
            // The admission reservation precedes this scan, so competing requests fail before reading artifacts.
            try checkAdmissionPolicy(id: id, project: project, owner: owner, workflowID: workflowID, enqueue: enqueue)
            try authorize?()
            guard let target = payload.cleanupActivityID, let manifest = payload.cleanupArtifacts else { throw BuildError.arguments }
            let paths = try artifacts(target)
            let current = try await ManagedArtifactReader.inspect(paths, root: store.directory)
            try authorize?()
            guard current == manifest, !artifactInUse(target) else { throw BuildError.sourceChanged }
        } else {
            try await checkPreparation(project, parameters, id)
        }
        try Task.checkCancellation()
        if enqueue { try await waitForEarlierAdmissions(id, checkout: project.path) }
        if let replay = try replayAdmission(id, matching: payload, authorize: authorize) { return replay }
        let exclusions = admittedProfile?.profile.sourceExclusions ?? []
        let revision: SourceRevision?
        if parameters.intent == .cleanup {
            // The approved manifest identifies managed outputs independently of checkout contents.
            revision = nil
        } else if payload.sourceRequirement == .required {
            try authorize?()
            revision = try await SourceRevisionReader.observe(path: project.path, exclusions: exclusions)
        } else {
            revision = try? await SourceRevisionReader.observe(path: project.path, exclusions: exclusions)
        }
        try Task.checkCancellation()
        if let replay = try replayAdmission(id, matching: payload, authorize: authorize) { return replay }
        guard payload.sourceRequirement.accepts(revision) else { throw BuildError.sourceChanged }
        guard accepts(project, activityID: id), mayAdmit(), !stopped, currentProfile() == admittedProfile else { throw BuildError.context }
        try checkAdmissionPolicy(id: id, project: project, owner: owner, workflowID: workflowID, enqueue: enqueue)
        var record = BuildActivity(id: id, project: project, parameters: parameters, source: source)
        record.owner = owner; record.enqueue = enqueue
        record.stageDurations = ["admission": Date().timeIntervalSince(admissionStarted)]
        if parameters.intent != .cleanup {
            record.sourceProvenance = SourceProvenance(admitted: revision)
            record.sourceExclusions = exclusions
            record.strictSource = payload.sourceRequirement != .optional
        }
        record.selectionID = payload.selectionID; record.requestedTestCases = payload.expectedCases
        record.cleanupArtifacts = payload.cleanupArtifacts; record.cleanupActivityID = payload.cleanupActivityID; record.cleanupPreviewID = payload.cleanupPreviewID
        if payload.preserveProducts {
            // The simulator step uses this invocation’s app even after another step compiles.
            record.compilationDerivedDataPath = store.directory.appendingPathComponent(id.uuidString + "-DerivedData").path
        } else if parameters.backend == .cli, parameters.intent != .cleanup {
            record.compilationDerivedDataPath = try BuildCompilationCache.directory(root: store.directory, project: project, developer: developer, parameters: parameters, profileRevision: admittedProfile?.revision).path
        }
        if parameters.operation == .test, parameters.backend == .cli, let prepared = records.last(where: { $0.testCatalogue?.matches(project: project, parameters: parameters, developer: developer) == true && revision != nil && $0.sourceProvenance?.finished == revision && $0.sourceProvenance?.stability == "unchangedObserved" }) {
            let path = prepared.compilationDerivedDataPath ?? store.directory.appendingPathComponent(prepared.id.uuidString + "-DerivedData").path
            if FileManager.default.fileExists(atPath: path) { record.preparedDerivedDataPath = path }
        }
        if parameters.intent == .catalogue {
            record.catalogueCacheReason = "contractNotDeclared"
            if let policy = admittedProfile?.profile.catalogueReuse, policy.complete {
                var capturedProject = project; capturedProject.developerDirectory = developer
                let fingerprint = try? await Task.detached { try BuildInputFingerprint.inspect(project: capturedProject, parameters: parameters, profile: admittedProfile, policy: policy) }.value
                guard accepts(project, activityID: id), mayAdmit(), !stopped, currentProfile() == admittedProfile else { throw BuildError.context }
                try checkAdmissionPolicy(id: id, project: project, owner: owner, workflowID: workflowID, enqueue: enqueue)
                record.buildInputFingerprint = fingerprint
                record.catalogueCacheReason = fingerprint == nil ? "inputsUnavailable" : "inputsChangedOrNotPrepared"
                if let fingerprint, let prepared = records.last(where: { $0.buildInputFingerprint == fingerprint && $0.testCatalogue != nil && $0.status == .succeeded && $0.sourceProvenance?.stability == "unchangedObserved" }), let cached = prepared.testCatalogue {
                    record.testCatalogue = BuildTestCatalogue(project: project, developerDirectory: developer, parameters: parameters, tests: cached.tests)
                    record.catalogueReusedFrom = prepared.id; record.catalogueCacheReason = "matchingBuildInputs"
                }
            }
        }
        record.destinationName = catalogue.destinations.first { $0.id == parameters.destinationID }?.name
        record.workflowID = workflowID; record.stateRevision = 1
        record.selectedDeveloperDirectory = developer; record.profileID = admittedProfile?.id; record.profileRevision = admittedProfile?.revision
        record.stageDurations?["admission"] = Date().timeIntervalSince(admissionStarted)
        repeat { try await flushHistory() } while historyWrite != nil
        try Task.checkCancellation()
        if let replay = try replayAdmission(id, matching: payload, authorize: authorize) { return replay }
        guard !stopped, mayAdmit(), accepts(project, activityID: id), currentProfile() == admittedProfile else { throw BuildError.context }
        try checkAdmissionPolicy(id: id, project: project, owner: owner, workflowID: workflowID, enqueue: enqueue)
        let candidate = record, retainedIDs = ledger.keys, store = store, pruneArtifacts = historyLoadedCompletely
        let admission = Admission(project: project, parameters: parameters, source: source, record: candidate)
        let stagedRecords = records + [candidate]
        let write = Task {
            defer { historyWrite = nil; startHistoryWrite() }
            guard pendingAdmissions[id]?.task.isCancelled != true else { throw CancellationError() }
            try authorize?()
            let writeResult = try await Self.writeHistory(store, records: stagedRecords, updates: [id.uuidString: admission], retainedIDs: retainedIDs,
                                                          admission: true, pruneArtifacts: pruneArtifacts)
            ledger[id.uuidString] = admission
            let authorized = authorize.map { (try? $0()) != nil } ?? true
            if stopped || pendingAdmissions[id]?.task.isCancelled == true || !authorized {
                stageQueuedCancellation(candidate)
            }
            if writeResult.needsSnapshotRepair { repairHistorySnapshot() }
            records.append(candidate)
            if queuedCancellations[id] != nil || writeResult.needsSnapshotRepair { persist() }
        }
        historyWrite = write
        try await write.value
        if queuedCancellations[id] != nil { try await flushHistory() }
        schedule(); return activity(id) ?? record
    }

    // MARK: - Execution

    func start(_ queued: BuildActivity) {
        guard !busy, !stopped, historySnapshotRepair == nil, queuedCancellations[queued.id] == nil,
              let record = records.first(where: { $0.id == queued.id }), record.status == .queued else { return }
        launchID = record.id; update(record.id) { $0.status = .preparing; $0.phase = "build.phase.preparing"; $0.stageDurations = ($0.stageDurations ?? [:]).merging(["queueWait": Date().timeIntervalSince($0.createdAt)], uniquingKeysWith: { _, value in value }) }; persist()
        preparation = Task { [weak self] in
            guard let self else { return }
            do {
                guard currentProfile()?.id == record.profileID, currentProfile()?.revision == record.profileRevision else { throw BuildError.context }
                if record.parameters.intent != .cleanup { try await checkPreparation(record.project, record.parameters, record.id) }
                let actual = try await inspect(record.project)
                let developer = try await resolveDeveloper(record.project)
                guard !Task.isCancelled, launchID == record.id else { return }
                guard actual == record.project, accepts(record.project, activityID: record.id), developer == record.selectedDeveloperDirectory else { throw BuildError.context }
                if record.parameters.intent == .cleanup {
                    try await begin(record); try await performManagedCleanup(record)
                    await finish(record.id, status: .succeeded); return
                }
                if record.catalogueReusedFrom != nil, record.testCatalogue != nil {
                    try await verifyStartContext(record)
                    try await begin(record)
                    try await observeCatalogueStart(record)
                    update(record.id) { $0.processOutcome = "notStartedCatalogueReuse" }
                    await finish(record.id, status: .succeeded); return
                }
                if record.parameters.backend == .cli {
                    var captured = record.project; captured.developerDirectory = record.selectedDeveloperDirectory
                    let catalog = try await validateSelection(captured, record.parameters.scheme, record.parameters.operation.usesTestPlan || record.parameters.intent == .catalogue, record.profileID, record.profileRevision)
                    guard !Task.isCancelled, launchID == record.id else { return }
                    try catalog.validate(record.parameters)
                    try await verifyStartContext(record)
                    if record.parameters.intent != .catalogue { try await observeStart(record) }
                    try await launchCLI(record)
                } else if record.parameters.intent == .run {
                    try await verifyStartContext(record)
                    try await observeStart(record); try await launchXcodeRun(record)
                } else { try await observeStart(record); try await launchXcode(record) }
            } catch {
                guard launchID == record.id else { return }
                let started = active?.status == .running
                let remoteStarted = active?.xcodeRequestID != nil
                let mayHaveDispatched = active?.xcodeDispatchRecorded == true
                let failure = error as? XcodeRunFailure
                let requestedStop = active?.xcodeCancellationRequested == true && (error is CancellationError || error as? BuildError == .stopped)
                if let failure { update(record.id) { $0.runDiagnostic = failure.diagnostic } }
                else if started, record.parameters.intent == .run, !Task.isCancelled, !requestedStop {
                    update(record.id) { $0.runDiagnostic = .init(category: remoteStarted ? .connection : .context, step: remoteStarted ? "mcp.transport" : "preflight", message: String(describing: error)) }
                }
                // A reported build failure or a blocked launch is conclusive even after the build request started.
                let status: BuildStatus
                if error is XcodeRunCancelledBeforeLaunch || Task.isCancelled && !mayHaveDispatched && (!started || session == nil) {
                    status = .cancelled
                } else if failure?.buildFailed == true || failure?.launchPrevented == true || !mayHaveDispatched {
                    status = .failed
                } else {
                    status = .unknown
                }
                // The failed step and Xcode's own error text are the diagnostic; the public code stays coarse.
                if let failure, started { await consume(record.id, bytes: Data((failure.summary + "\n" + (failure.issues.isEmpty ? "" : failure.issues + "\n")).utf8)) }
                let code: String? = failure?.buildFailed == true ? nil : failure?.code.rawValue ?? (error as? BuildError)?.rawValue ?? "unavailable"
                await finish(record.id, status: status, error: status == .cancelled ? nil : code)
            }
        }
    }
    private func verifyStartContext(_ record: BuildActivity) async throws {
        let actual = try await inspect(record.project)
        let developer = try await resolveDeveloper(record.project)
        guard !Task.isCancelled, launchID == record.id, actual == record.project, accepts(record.project, activityID: record.id), developer == record.selectedDeveloperDirectory,
              currentProfile()?.id == record.profileID, currentProfile()?.revision == record.profileRevision else { throw BuildError.context }
    }
    /// Strict checks bind admission to execution; legacy calls still record provenance without inventing it.
    private func observeStart(_ record: BuildActivity) async throws {
        let revision = try? await SourceRevisionReader.observe(path: record.project.path, exclusions: record.sourceExclusions ?? [])
        try validateStartRevision(revision, for: record)
        let snapshot = try? await Task.detached { try GitActivitySnapshot.capture(path: record.project.path) }.value
        guard launchID == record.id, !Task.isCancelled else { throw CancellationError() }
        recordStartObservation(record, revision: revision, snapshot: snapshot)
    }

    private func observeCatalogueStart(_ record: BuildActivity) async throws {
        let observation = try? await GitActivitySnapshot.observeWithRevision(path: record.project.path, exclusions: record.sourceExclusions ?? [])
        try validateStartRevision(observation?.revision, for: record)
        try await verifyStartContext(record)
        recordStartObservation(record, revision: observation?.revision, snapshot: observation?.snapshot)
    }

    private func validateStartRevision(_ revision: SourceRevision?, for record: BuildActivity) throws {
        guard launchID == record.id, !Task.isCancelled else { throw CancellationError() }
        if record.selectionID != nil || record.strictSource == true {
            guard revision != nil, revision == record.sourceProvenance?.admitted else { throw BuildError.sourceChanged }
        }
    }

    private func recordStartObservation(_ record: BuildActivity, revision: SourceRevision?, snapshot: GitActivitySnapshot?) {
        changeSnapshots[record.id] = snapshot
        update(record.id) { $0.sourceProvenance?.started = revision; $0.sourceProvenance?.observe(revision) }
        sourceMonitor = Task { [weak self] in
            let exclusions = record.sourceExclusions ?? []
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                // A writable mapping can change the bytes before a file version changes.
                let next = try? await SourceRevisionReader.observe(path: record.project.path, exclusions: exclusions)
                guard !Task.isCancelled, let self, self.launchID == record.id else { return }
                let previous = self.active?.sourceProvenance
                self.update(record.id) { $0.sourceProvenance?.observe(next) }
                let observed = self.active?.sourceProvenance
                if previous?.changed != observed?.changed || previous?.unavailable != observed?.unavailable { self.persist() }
            }
        }
    }
    private func begin(_ record: BuildActivity) async throws {
        guard currentProfile()?.id == record.profileID, currentProfile()?.revision == record.profileRevision else { throw BuildError.context }
        outputs[record.id] = BuildOutput()
        let worker = BuildOutputWorker()
        try await worker.open(store.logURL(record.id))
        guard launchID == record.id, !Task.isCancelled else { throw CancellationError() }
        workers[record.id] = worker
        // Persist the start marker while the launch is still cancellable and owns the queue.
        update(record.id) {
            $0.startedAt = Date()
            if record.parameters.backend == .xcodeMCP { $0.xcodeDispatchRecorded = false }
        }
        persist()
        let retried = try await flushHistoryRetryingWrites()
        try await verifyStartContext(record)
        if retried && (record.strictSource == true || record.selectionID != nil) {
            let source = try? await SourceRevisionReader.observe(path: record.project.path, exclusions: record.sourceExclusions ?? [])
            try validateStartRevision(source, for: record)
        }
        guard launchID == record.id, !Task.isCancelled else { throw CancellationError() }
        guard currentProfile()?.id == record.profileID, currentProfile()?.revision == record.profileRevision else { throw BuildError.context }
        if record.parameters.backend == .cli { markRunning(record) }
    }

    private func markRunning(_ record: BuildActivity) {
        update(record.id) { $0.status = .running; $0.stage = record.parameters.intent == .cleanup ? .cleanup : record.parameters.intent == .catalogue ? .catalogue : .compilation; $0.phase = record.parameters.intent == .cleanup ? "build.phase.cleanup" : record.parameters.intent == .catalogue ? "build.phase.catalogue" : "build.phase.running" }
        persist()
    }

    private func recordXcodeDispatch(_ record: BuildActivity, validatingConnection: XcodeBuildConnection.DispatchValidation) async throws {
        while true {
            _ = try await flushHistoryRetryingWrites()
            try await verifyStartContext(record)
            try await validatingConnection()
            update(record.id) { $0.xcodeDispatchRecorded = true }
            persist()
            var written = false
            do {
                try await flushHistory()
                written = true
                try await verifyStartContext(record)
                try await validatingConnection()
                if record.strictSource == true || record.selectionID != nil {
                    let source = try? await SourceRevisionReader.observe(path: record.project.path, exclusions: record.sourceExclusions ?? [])
                    try validateStartRevision(source, for: record)
                }
                try await verifyStartContext(record)
                markRunning(record)
                return
            } catch {
                guard launchID == record.id else { throw error }
                update(record.id) { $0.xcodeDispatchRecorded = false }
                persist()
                if written { throw error }
                try await Task.sleep(for: .seconds(1))
            }
        }
    }
    private func launchCLI(_ record: BuildActivity) async throws {
        let resultPath = store.directory.appendingPathComponent(record.id.uuidString + ".xcresult").path
        var command = try makeCommand(record, resultPath)
        if record.parameters.operation == .test, command.executable == "/usr/bin/xcrun", command.arguments.first == "xcodebuild", record.parameters.testTarget == nil {
            let developer = record.selectedDeveloperDirectory ?? ""
            let version = await Task.detached { ReadOnlyProcessSupport.captureXcodeHelp(developer: developer) }.value
            let supports = responseFileSupport[version.identity] ?? version.supportsResponseFile
            responseFileSupport[version.identity] = supports
            command = try TestSelectionCommand.prepare(command, record: record, root: store.directory, supportsResponseFile: supports)
            try await verifyStartContext(record)
        }
        if command.executable == "/usr/bin/xcrun", command.arguments.first == "xcodebuild" {
            let environment = await Task.detached { ReadOnlyProcessSupport.environmentSnapshot(developer: record.selectedDeveloperDirectory ?? "", platform: record.parameters.platform ?? .ios) }.value
            guard launchID == record.id, !Task.isCancelled else { throw CancellationError() }
            update(record.id) { $0.toolchainEnvironment = environment }
            try await verifyStartContext(record)
        }
        try await begin(record)
        if record.parameters.intent == .catalogue {
            try await observeCatalogueStart(record)
        } else if record.strictSource == true {
            let current = try? await SourceRevisionReader.observe(path: record.project.path, exclusions: record.sourceExclusions ?? [])
            try Task.checkCancellation()
            guard current != nil, current == record.sourceProvenance?.admitted else { throw BuildError.sourceChanged }
            try await verifyStartContext(record)
        }
        guard !Task.isCancelled, launchID == record.id else { throw CancellationError() }
        if let stream = try? BuildEventStream() {
            if let observed = stream.attaching(to: command) {
                command = observed; buildEvents = stream
                buildEventsMonitor = Task { [weak self] in
                    while !Task.isCancelled {
                        guard let self, self.launchID == record.id, self.active?.hasPrivateInput != true else { return }
                        if let progress = stream.snapshot, self.active?.executionProgress != progress {
                            self.update(record.id) { $0.executionProgress = progress }
                        }
                        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                    }
                }
            } else { stream.stop() }
        }
        let runner = PTYSession(); session = runner
        runner.onOutputAsync = { [weak self] in await self?.consume(record.id, bytes: $0) }
        runner.onEvent = { [weak self] event in
            guard let self, self.launchID == record.id, event.kind == "exit" else { return }
            self.update(record.id) { $0.stage = .processFinalizing; $0.phase = "build.phase.processFinalizing"; $0.exitCode = event.code; $0.signal = event.signal }
        }
        runner.onCompletion = { [weak self] event in
            guard let self, self.launchID == record.id else { return }
            continuationTask = Task {
            await finishBuildEvents(record.id)
            guard self.launchID == record.id else { return }
            update(record.id) {
                $0.exitCode = event?.code; $0.signal = event?.signal
                // A TaskHost launch failure can also carry a nonzero wrapper exit code.
                if event == nil { $0.processOutcome = "outcomeUnobserved" }
                else if event?.launchError != 0 { $0.processOutcome = "notStarted" }
                if FileManager.default.fileExists(atPath: resultPath) { $0.resultBundlePath = resultPath }
            }
            let status: BuildStatus = event?.cancelled == true ? .cancelled : event?.code == 0 && event?.signal == 0 && event?.launchError == 0 ? .succeeded : .failed
            guard status == .succeeded, record.parameters.intent != nil else { await finish(record.id, status: status, error: status == .failed && record.parameters.intent != nil ? "stage." + (record.parameters.intent == .catalogue ? "catalogue" : "compilation") : nil); return }
            do {
                try await completeWorkflow(record, resultPath: resultPath)
                try Task.checkCancellation()
                await finish(record.id, status: .succeeded)
                if record.parameters.intent == .run { showSimulator(record) }
            } catch {
                let cancelled = Task.isCancelled || error is CancellationError
                await finish(record.id, status: cancelled ? .cancelled : .failed, error: cancelled ? nil : "stage." + (active?.stage?.rawValue ?? "compilation"))
            }
            }
        }
        try runner.start(helper: helper, command: command)
    }

    // MARK: - Private panel workflows

    /// Queue ownership covers product selection too; cancelling a picker releases its suspended continuation.
    private func completeWorkflow(_ record: BuildActivity, resultPath: String) async throws {
        try await verifyStartContext(record)
        let base = URL(fileURLWithPath: resultPath).deletingPathExtension().path
        if record.parameters.intent == .catalogue {
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: base + ".tests.json")); defer { try? handle.close() }
            let data = try handle.read(upToCount: 16 * 1024 * 1024 + 1) ?? Data()
            guard data.count <= 16 * 1024 * 1024 else { throw BuildError.catalogueResponse }
            let tests = try BuildTestCatalogue.parse(data)
            try await verifyStartContext(record)
            let catalogue = BuildTestCatalogue(project: record.project, developerDirectory: record.selectedDeveloperDirectory ?? "", parameters: record.parameters, tests: tests)
            update(record.id) { $0.testCatalogue = catalogue; $0.completedStages = 1 }; persist(); return
        }
        update(record.id) { $0.completedStages = 1; $0.stage = .products; $0.phase = "build.phase.products" }; persist()
        var project = record.project; project.developerDirectory = record.selectedDeveloperDirectory
        let derived = record.compilationDerivedDataPath ?? base + "-DerivedData"
        let build = try record.parameters.command(project: project, derivedDataPath: derived)
        let settings = CommandSpec(executable: build.executable, arguments: Array(build.arguments.dropLast()) + ["-showBuildSettings", "-json"], directory: build.directory, environment: build.environment)
        let raw = try await workflowCommand(record, command: settings)
        let output = String(decoding: raw, as: UTF8.self)
        let products = try BuildProduct.parse(output: output, derivedData: URL(fileURLWithPath: derived))
        try await verifyStartContext(record)
        update(record.id) { $0.products = products }; persist()
        let product: BuildProduct
        if products.count == 1 { product = products[0] }
        else { product = try await withCheckedThrowingContinuation { productChoice = $0 } }
        try await verifyStartContext(record)
        let info = try Data(contentsOf: URL(fileURLWithPath: product.path).appendingPathComponent("Info.plist"))
        guard let dictionary = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any], dictionary["CFBundleIdentifier"] as? String == product.bundleIdentifier else { throw BuildError.configuration }
        update(record.id) { $0.selectedProductID = product.id; $0.stage = .installation; $0.phase = "build.phase.installation" }; persist()
        func simctl(_ arguments: [String]) -> CommandSpec { .init(executable: "/usr/bin/xcrun", arguments: ["simctl"] + arguments, directory: project.path, environment: EnvironmentInspector.environment(project: project)) }
        _ = try await workflowCommand(record, command: simctl(["boot", record.parameters.destinationID]), acceptedCodes: [0, 149])
        _ = try await workflowCommand(record, command: simctl(["bootstatus", record.parameters.destinationID, "-b"]))
        _ = try await workflowCommand(record, command: simctl(["install", record.parameters.destinationID, product.path]))
        try await verifyStartContext(record)
        update(record.id) { $0.completedStages = 2; $0.stage = .launch; $0.phase = "build.phase.launch" }; persist()
        _ = try await workflowCommand(record, command: simctl(["launch", record.parameters.destinationID, product.bundleIdentifier]))
        try await verifyStartContext(record)
        update(record.id) { $0.completedStages = 3 }
    }

    private func workflowCommand(_ record: BuildActivity, command: CommandSpec, acceptedCodes: Set<Int> = [0]) async throws -> Data {
        try Task.checkCancellation()
        guard launchID == record.id else { throw CancellationError() }
        let command = try makeStageCommand(record, active?.stage ?? .compilation, command)
        let runner = PTYSession(); session = runner
        var captured = Data()
        var overflow = false, timedOut = false
        var deadline: Task<Void, Never>?
        defer { deadline?.cancel() }
        runner.onOutputAsync = { [weak self] bytes in
            if captured.count + bytes.count > 4 * 1024 * 1024 { overflow = true }
            if captured.count < 4 * 1024 * 1024 { captured.append(bytes.prefix(4 * 1024 * 1024 - captured.count)) }
            await self?.consume(record.id, bytes: bytes)
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                runner.onCompletion = { event in
                    if timedOut { continuation.resume(throwing: BuildError.catalogueTimeout) }
                    else if overflow { continuation.resume(throwing: BuildError.catalogueResponse) }
                    else if event?.cancelled == true { continuation.resume(throwing: CancellationError()) }
                    else if let code = event?.code, acceptedCodes.contains(code), event?.signal == 0, event?.launchError == 0 { continuation.resume(returning: captured) }
                    else { continuation.resume(throwing: BuildError.unavailable) }
                }
                do {
                    try runner.start(helper: helper, command: command)
                    if active?.stage == .products {
                        deadline = Task { try? await Task.sleep(for: .seconds(120)); guard !Task.isCancelled else { return }; timedOut = true; runner.cancel() }
                    }
                } catch { continuation.resume(throwing: error) }
            }
        } onCancel: { Task { @MainActor in runner.cancel() } }
    }
    private func launchXcode(_ record: BuildActivity) async throws {
        try await xcode.refreshWindows()
        try await verifyStartContext(record)
        guard xcode.project == record.project, xcode.developerDirectory == record.selectedDeveloperDirectory, xcode.hasWorkspace(record.parameters.workspaceTab, path: record.project.workspace), xcode.supports(record.parameters.operation) else { throw BuildError.configuration }
        try await begin(record)
        update(record.id) { $0.tracking = .unavailable }
        let result = try await xcode.run(record, beforeDispatch: { try await self.recordXcodeDispatch(record, validatingConnection: $0) }, requestStarted: { [weak self] requestID in self?.update(record.id) { $0.xcodeRequestID = requestID }; self?.persist() }, progress: { [weak self] message in
            guard let self, self.launchID == record.id else { return }
            if self.active?.tracking != .live { update(record.id) { $0.tracking = .live } }
            await consume(record.id, bytes: Data((message + "\n").utf8))
        })
        await consume(record.id, bytes: Data((result.text + "\n").utf8))
        update(record.id) { $0.errorCount = result.errors; $0.warningCount = result.warnings; $0.resultSummaryPath = result.summaryPath; $0.truncated = result.truncated }
        await finish(record.id, status: result.status)
    }
    private func launchXcodeRun(_ record: BuildActivity) async throws {
        try await begin(record)
        let detail = try await xcode.runWithDebugger(record, beforeDispatch: { try await self.recordXcodeDispatch(record, validatingConnection: $0) }, requestStarted: { [weak self] requestID in
            guard let self, self.launchID == record.id else { return }
            self.update(record.id) { $0.xcodeRequestID = requestID }; self.persist()
            if self.active?.xcodeCancellationRequested == true { self.requestXcodeRunCancellation(record) }
        }, progress: { [weak self] progress in
            guard let self, self.launchID == record.id, self.active?.stage == .compilation else { return }
            self.update(record.id) {
                var value = progress
                if value.fraction == nil { value.fraction = $0.executionProgress?.fraction }
                if value.operation == nil { value.operation = $0.executionProgress?.operation }
                $0.executionProgress = value
            }
        }, authorize: { [weak self] in
            guard let self else { throw BuildError.stopped }
            try Task.checkCancellation(); try await self.verifyStartContext(record)
            guard self.active?.xcodeCancellationRequested != true else { throw XcodeRunCancelledBeforeLaunch() }
        }, cancellationRequested: { [weak self] in
            self?.launchID == record.id && self?.active?.xcodeCancellationRequested == true
        }, processLaunched: { [weak self] pid, birth in
            guard let self, self.launchID == record.id else { return }
            self.update(record.id) { $0.debuggerProcessID = pid; $0.debuggerProcessBirth = birth }; self.persist()
        }, stage: { [weak self] stage, completed in
            guard let self, self.launchID == record.id else { return }
            self.update(record.id) { $0.stage = stage; $0.completedStages = completed; $0.phase = "build.phase." + stage.rawValue }
        }, phase: { [weak self] key in
            guard let self, self.launchID == record.id else { return }
            self.update(record.id) { $0.phase = key }
        })
        update(record.id) { $0.completedStages = 3; $0.debuggerAttached = true }
        if active?.xcodeCancellationRequested != true { try await verifyStartContext(record) }
        await consume(record.id, bytes: Data((detail + "\n").utf8))
        await finish(record.id, status: .succeeded)
        if activity(record.id)?.status == .succeeded { showSimulator(record) }
    }
    private func consume(_ id: UUID, bytes: Data, final: Bool = false) async {
        guard let worker = workers[id] else { return }
        let prompt = String(decoding: bytes.suffix(4096), as: UTF8.self)
        if prompt.range(of: #"(?i)(?:password|passphrase|verification code|enter[^\n]{0,80}|\[y/n\]|\(y/n\))[:? >]\s*$"#, options: .regularExpression) != nil { update(id) { $0.needsInput = true } }
        // Pipe chunks are <=64 KiB. Large MCP results are sliced before UI delivery.
        var offset = 0
        repeat {
            let end = min(bytes.count, offset + 64 * 1024)
            let batch = await worker.append(Data(bytes[offset..<end]), final: final && end == bytes.count)
            guard launchID == id else { return }
            outputs[id] = batch.output
            if let record = active, record.id == id, record.parameters.operation == .test {
                var progress = testProgress[id] ?? BuildTestProgress()
                let count = progress.append(String(decoding: batch.emitted, as: UTF8.self), selected: record.parameters.testIdentifiers)
                testProgress[id] = progress
                if count > 0 { update(id) { $0.completedTestCount = count } }
            }
            if batch.logTruncated { logTruncation.insert(id) }
            if batch.logFailed { message = text("log.error") }
            renderBatch.append(batch.emitted)
            if renderBatch.count > 512 * 1024 {
                let tail = BuildOutput.slice(renderBatch, after: renderBatch.count - 512 * 1024, limit: 512 * 1024)
                renderBatch = Data(tail.text.utf8); logTruncation.insert(id)
            }
            if updateTimer == nil {
                updateTimer = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled, let self, self.launchID == id else { return }
                    self.deliverOutput(id)
                    if self.active?.stage == .compilation, let phase = self.outputs[id]?.phase, self.active?.phase != "build.phase." + phase {
                        self.signposter.emitEvent("PhaseChanged")
                        self.update(id) { $0.phase = "build.phase." + phase }
                    }
                    self.revision = UUID(); self.updateTimer = nil
                }
            }
            offset = end
        } while offset < bytes.count
    }
    private func deliverOutput(_ id: UUID) {
        let interval = signposter.beginInterval("UIBatch")
        defer { signposter.endInterval("UIBatch", interval) }
        var cursor = 0
        while cursor < renderBatch.count {
            let slice = BuildOutput.slice(renderBatch, after: cursor)
            terminalOutput?(id, Data(slice.text.utf8)); cursor = slice.nextCursor
        }
        renderBatch.removeAll(keepingCapacity: true)
    }
    /// The activity, rather than any visible card, owns the event channel through process exit.
    private func finishBuildEvents(_ id: UUID) async {
        guard launchID == id else { return }
        buildEventsMonitor?.cancel(); buildEventsMonitor = nil
        let stream = buildEvents; buildEvents = nil
        let progress = await stream?.finish()
        guard launchID == id, active?.hasPrivateInput != true, let progress else { return }
        update(id) { $0.executionProgress = progress }
    }
    private func finish(_ id: UUID, status: BuildStatus, error: String? = nil) async {
        guard launchID == id, finishingIDs.insert(id).inserted else { return }
        defer { finishingIDs.remove(id) }
        await finishBuildEvents(id)
        guard launchID == id else { return }
        let record = active
        let monitor = sourceMonitor; sourceMonitor = nil
        monitor?.cancel()
        await monitor?.value
        guard launchID == id else { return }
        if let record, record.parameters.intent != .cleanup {
            // Finalization owns this boundary snapshot even when the launching task was cancelled.
            let revision: SourceRevision?
            let after: GitActivitySnapshot?
            if record.parameters.intent == .catalogue {
                let observation = await Task.detached {
                    try? await GitActivitySnapshot.observeWithRevision(path: record.project.path, exclusions: record.sourceExclusions ?? [])
                }.value
                revision = observation?.revision
                after = observation?.snapshot
            } else {
                revision = try? await Task.detached { try SourceRevisionReader.capture(path: record.project.path, exclusions: record.sourceExclusions ?? []) }.value
                after = try? await Task.detached { try GitActivitySnapshot.capture(path: record.project.path) }.value
            }
            guard launchID == id else { return }
            let changes = changeSnapshots.removeValue(forKey: id).flatMap { before in after.map { before.changes(after: $0) } }
            update(id) { $0.sourceProvenance?.observe(revision); $0.changes = changes ?? { var value = ActivityChanges(); value.unavailable = true; return value }() }
        }
        await consume(id, bytes: Data(), final: true)
        guard launchID == id else { return }
        updateTimer?.cancel(); updateTimer = nil
        deliverOutput(id)
        let truncated = logTruncation.contains(id) || outputs[id]?.truncated == true || records.first { $0.id == id }?.truncated == true
        var finalStatus = status, finalError = error
        let isXcodeRun = record?.parameters.backend == .xcodeMCP && record?.parameters.intent == .run
        var extractedResult: BuildResult?
        if var completed = active, status != .unknown {
            completed.status = status; completed.finishedAt = Date()
            completed.processOutcome = completed.processOutcome ?? status.rawValue
            completed.cancellationOutcome = status == .cancelled ? "confirmed" : completed.cancellationOutcome
            update(id) { $0.stage = .extractingResults; $0.phase = "build.phase.extractingResults"; $0.processOutcome = completed.processOutcome; $0.cancellationOutcome = completed.cancellationOutcome }
            let bytes = output(id)
            let reader = readResult
            extractedResult = await Task.detached { [completed] in reader(completed, bytes) }.value
            guard launchID == id else { return }
            update(id) { $0.stage = .verifyingCoverage; $0.phase = "build.phase.verifyingCoverage" }
        }
        if isXcodeRun, status == .succeeded || status == .unknown, active?.xcodeCancellationRequested == true, let record {
            do {
                try await xcode.stopOwnedRun(record)
                finalStatus = .cancelled; finalError = nil
                update(id) { $0.cancellationOutcome = "confirmed"; $0.debuggerAttached = false }
            } catch {
                finalStatus = .unknown; finalError = "xcodeCancellationUnconfirmed"
            }
            guard launchID == id else { return }
        }
        if var result = extractedResult, finalStatus != .unknown {
            if finalStatus == .cancelled || !isXcodeRun && (Task.isCancelled || active?.cancellationOutcome == "requested") {
                finalStatus = .cancelled; result.cancellationOutcome = "confirmed"
                update(id) { $0.cancellationOutcome = "confirmed" }
                if result.verification?.verdict == "passed" { result.verification?.verdict = "incomplete" }
            } else if status == .succeeded, record?.parameters.operation == .test, result.verification?.verdict != "passed" {
                finalStatus = .failed; finalError = "testsUnverified"
            }
            update(id) { $0.verificationSummary = result.verification.map(BuildVerificationSummary.init) }
            // Coverage and cancellation are settled before this final artifact is published.
            let store = BuildResultStore(root: store.directory)
            do { try await store.saveAsync(result, id: id) } catch { finalError = "resultPersistenceFailed"; if finalStatus == .succeeded { finalStatus = .failed } }
        }
        workers[id] = nil; testProgress[id] = nil; logTruncation.remove(id); session = nil; launchID = nil; preparation = nil; continuationTask = nil
        update(id) {
            $0.status = finalStatus; $0.finishedAt = Date(); $0.errorCode = finalError; $0.truncated = truncated; $0.needsInput = false
            $0.phase = "build.phase." + finalStatus.rawValue
            if finalStatus == .unknown { $0.tracking = .lost }
        }
        let ids = Set(records.suffix(8).map(\.id)); outputs = outputs.filter { ids.contains($0.key) }
        if records.first(where: { $0.id == id })?.hasPrivateInput == true { outputs[id] = nil; savedTails[id] = nil }
        revision = UUID(); persist(); schedule()
        if finalStatus == .unknown { resolveUnknownWhenIdle() }
        // Products and catalogue caches remain managed outputs until an explicit cleanup.
    }

    func cancel(_ id: UUID) {
        guard let record = records.first(where: { $0.id == id }), record.canCancel else { return }
        if record.status == .queued {
            stageQueuedCancellation(record)
            persist()
            schedule()
            return
        }
        update(id) { $0.cancellationOutcome = "requested" }
        if record.status == .preparing {
            preparation?.cancel(); Task { await finish(id, status: .cancelled) }
        } else {
            if record.parameters.backend == .xcodeMCP, record.parameters.intent == .run {
                update(id) { $0.xcodeCancellationRequested = true }; persist()
                if record.xcodeRequestID != nil { requestXcodeRunCancellation(record) }
                return
            }
            if session == nil, record.xcodeRequestID == nil, !finishingIDs.contains(id) { preparation?.cancel(); return }
            if record.parameters.intent == .cleanup { preparation?.cancel() }
            continuationTask?.cancel(); session?.cancel()
            if let choice = productChoice { productChoice = nil; choice.resume(throwing: CancellationError()) }
        }
    }

    private func requestXcodeRunCancellation(_ record: BuildActivity) {
        Task { [weak self] in
            guard let self, self.launchID == record.id else { return }
            do { try await self.xcode.requestRunCancellation(record) }
            catch {
                guard self.launchID == record.id else { return }
                self.update(record.id) { $0.errorCode = "xcodeCancellationUnconfirmed" }; self.persist()
            }
        }
    }

    /// Stop preflight and mark all queued rows before the shared scheduler can pick another one.
    func interruptWorkflow(_ workflow: UUID) {
        let key = workflow.uuidString
        for admission in pendingAdmissions.values where admission.payload.workflowID == key { admission.task.cancel() }
        let queued = records.filter { $0.workflowID == key && $0.status == .queued }
        for activity in queued { stageQueuedCancellation(activity) }
        if !queued.isEmpty { persist() }
        if let active, active.workflowID == key, active.canCancel { cancel(active.id) }
    }
    /// Xcode-owned uncertain outcomes release the queue once Xcode itself shows no work in progress.
    /// Nothing is retried; other backends keep the manual acknowledgement.
    func resolveUnknownWhenIdle() {
        guard !stopped, unknownResolver == nil, confirmsXcodeIdle != nil || inspectXcodeState != nil else { return }
        unknownResolver = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let pending = self.records.filter { $0.status == .unknown && $0.queueReleased != true && $0.parameters.backend == .xcodeMCP }
                guard !pending.isEmpty else { self.unknownResolver = nil; return }
                for record in pending where self.launchID == nil {
                    _ = try? await self.checkUnknown(record.id)
                }
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }
    /// All observers share one read-only check of this activity's pinned Xcode and workspace.
    /// A late reply can neither change another activity nor convert an unknown Run into success.
    func checkUnknown(_ id: UUID) async throws -> XcodeRecoveryObservation {
        guard !stopped, let record = records.first(where: { $0.id == id }), record.status == .unknown,
              record.queueReleased != true, record.parameters.backend == .xcodeMCP else { throw BuildError.context }
        if let check = xcodeChecks[id] { return await check.value }
        let inspect = inspectXcodeState, confirms = confirmsXcodeIdle
        let check = Task { [weak self] in
            var observation: XcodeRecoveryObservation
            if let process = self?.xcode.recoverRunProcess(record) { observation = process }
            else if let inspect { observation = await inspect(record) }
            else if let confirms { observation = .init(await confirms(record) ? .idle : .busy) }
            else { observation = .init(.unavailable, message: "No Xcode state observer is available") }
            if observation.state == .idle, record.parameters.intent == .run, record.debuggerProcessID == nil,
               record.xcodeDispatchRecorded == true || record.xcodeRequestID != nil || record.restartRecoveryRevision != nil {
                // The workspace can be idle after a detach while the launched application is still running.
                observation = .init(.unavailable, message: text("build.recovery.missingRunProcess"))
            }
            guard let self else { return observation }
            self.xcodeChecks[id] = nil
            guard !self.stopped, !Task.isCancelled, let current = self.records.first(where: { $0.id == id }),
                  current.project == record.project, current.selectedDeveloperDirectory == record.selectedDeveloperDirectory,
                  current.status == .unknown, current.queueReleased != true else { return observation }
            self.update(id) { $0.xcodeRecovery = observation }
            if observation.state == .idle, self.launchID == nil { self.acknowledgeUnknown(id) }
            else { self.persist() }
            return observation
        }
        xcodeChecks[id] = check
        objectWillChange.send()
        return await check.value
    }
    /// Explicit acknowledgement releases an uncertain operation; it never asserts that Xcode stopped.
    func acknowledgeUnknown(_ id: UUID) {
        guard records.first(where: { $0.id == id })?.status == .unknown else { return }
        update(id) { $0.queueReleased = true }; persist(); schedule()
    }
    /// The app-only escape hatch requires an explicit confirmation after an unavailable check.
    func releaseUnknown(_ id: UUID, confirmed: Bool) throws {
        guard confirmed, let record = records.first(where: { $0.id == id }), record.status == .unknown,
              record.parameters.backend == .xcodeMCP, record.queueReleased != true,
              record.xcodeRecovery?.state == .unavailable, xcodeChecks[id] == nil else { throw BuildError.context }
        acknowledgeUnknown(id)
    }
    func stop() {
        unknownResolver?.cancel(); unknownResolver = nil
        for recovery in observedHistoryRecoveries.values { recovery.cancel() }
        for check in xcodeChecks.values { check.cancel() }; xcodeChecks.removeAll()
        buildEventsMonitor?.cancel(); buildEventsMonitor = nil
        buildEvents?.stop(); buildEvents = nil
        preloadTask?.cancel(); preloadTask = nil
        if usesDiscoveryService { let discovery = discoveryService; Task { await discovery.stop() } }
        stopped = true
        historySnapshotRepair?.cancel(); historySnapshotRepair = nil
        for record in records where record.status == .queued { cancel(record.id) }
        if let active, active.canCancel { cancel(active.id) }
    }
    private func update(_ id: UUID, _ mutate: (inout BuildActivity) -> Void) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        let previous = records[index].stage, started = records[index].stageStartedAt, wasPending = records[index].status.isPending
        mutate(&records[index])
        if records[index].stage != previous || wasPending && !records[index].status.isPending {
            if let previous, let started { records[index].stageDurations = (records[index].stageDurations ?? [:]).merging([previous.rawValue: Date().timeIntervalSince(started)], uniquingKeysWith: +) }
        }
        if records[index].stage != previous {
            records[index].stageStartedAt = Date()
        }
        records[index].stateRevision = (records[index].stateRevision ?? 0) + 1
    }
    // Reserve the queue item immediately and publish its terminal state after the history write.
    private func stageQueuedCancellation(_ record: BuildActivity) {
        guard queuedCancellations[record.id] == nil else { return }
        var cancelled = record
        cancelled.status = .cancelled
        cancelled.phase = "build.phase.cancelled"
        cancelled.finishedAt = .now
        cancelled.cancellationOutcome = "cancelledBeforeStart"
        cancelled.stateRevision = (record.stateRevision ?? 0) + 1
        queuedCancellations[record.id] = cancelled
    }

    private func persist() {
        savedTails = savedTails.filter { id, _ in records.contains { $0.id == id } }
        for visible in records {
            let record = queuedCancellations[visible.id] ?? visible
            let key = record.id.uuidString
            guard !Self.sameRequestRevision(ledger[key]?.record, record) else { continue }
            ledger[key] = Admission(project: record.project, parameters: record.parameters, source: record.source, record: record)
            dirtyRequestIDs.insert(key)
        }
        records = retainedHistory(records)
        historyDirty = true
        startHistoryWrite()
    }

    private func retainedHistory(_ records: [BuildActivity]) -> [BuildActivity] {
        let live = records.filter { $0.status.isPending || $0.status == .unknown }
        let completed = records.filter { !$0.status.isPending && $0.status != .unknown }.suffix(100)
        var retained = Array(completed) + live
        if let selectedID, !retained.contains(where: { $0.id == selectedID }),
           let selected = records.first(where: { $0.id == selectedID }) {
            retained.append(selected)
        }
        return retained.sorted { $0.createdAt < $1.createdAt }
    }

    // MARK: - History durability

    /// Keep the admitted build in the shared FIFO until the history writer can publish it.
    private func repairHistorySnapshot() {
        guard historySnapshotRepair == nil, !stopped else { return }
        historySnapshotRepair = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(1))
                _ = try await self?.flushHistoryRetryingWrites()
            } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.historySnapshotRepair = nil
            if self.message == text("history.error") { self.message = "" }
            self.schedule()
        }
    }

    /// One writer owns both snapshots. State changes during I/O are gathered into the next write.
    private func startHistoryWrite() {
        guard historyWrite == nil, historyDirty else { return }
        historyDirty = false
        let store = store, retainedIDs = ledger.keys, cancellations = queuedCancellations, pruneArtifacts = historyLoadedCompletely
        let snapshot = retainedHistory(records.map { cancellations[$0.id] ?? $0 })
        let updates = Dictionary(uniqueKeysWithValues: dirtyRequestIDs.compactMap { id in ledger[id].map { (id, $0) } })
        let cancellationReceipts = Dictionary(uniqueKeysWithValues: dirtyWorkflowCancellationIDs.compactMap { id in workflowCancellations[id].map { (id, $0) } })
        dirtyRequestIDs.removeAll()
        dirtyWorkflowCancellationIDs.removeAll()
        historyWrite = Task {
            let retained: [String: Admission]
            do {
                retained = try await Self.writeHistory(store, records: snapshot, updates: updates, retainedIDs: retainedIDs,
                                                       workflowCancellations: cancellationReceipts, pruneArtifacts: pruneArtifacts).retained
            }
            catch {
                dirtyRequestIDs.formUnion(updates.keys)
                dirtyWorkflowCancellationIDs.formUnion(cancellationReceipts.keys)
                historyWrite = nil; historyDirty = true; message = text("history.error")
                if !queuedCancellations.isEmpty { repairHistorySnapshot() }
                throw error
            }
            let wasBusy = busy
            var reconciled = cancellations
            for (key, admission) in retained {
                guard let saved = admission.record, let current = activity(saved.id), Self.confirmsXcodeOutcome(saved, for: current) else { continue }
                ledger[key] = admission
                dirtyRequestIDs.remove(key)
                reconciled[saved.id] = saved
            }
            if !reconciled.isEmpty {
                records = retainedHistory(records.map { reconciled[$0.id] ?? $0 })
                for id in cancellations.keys { queuedCancellations[id] = nil }
            }
            historyWrite = nil
            startHistoryWrite()
            if !cancellations.isEmpty || wasBusy && !busy { schedule() }
        }
    }

    /// Admission, launch and graceful exit may wait for durability without blocking the main thread.
    func flushHistory() async throws {
        startHistoryWrite()
        while let write = historyWrite { try await write.value }
    }

    /// Wait out temporary write failures before admitting work to the executor.
    private func flushHistoryRetryingWrites() async throws -> Bool {
        var retried = false
        repeat {
            try Task.checkCancellation()
            do { try await flushHistory() }
            catch {
                retried = true
                try await Task.sleep(for: .seconds(1))
            }
        } while hasUnflushedHistory
        if retried && message == text("history.error") { message = "" }
        return retried
    }

    private struct HistoryWriteResult: Sendable {
        var retained: [String: Admission] = [:]
        var needsSnapshotRepair = false
    }

    private nonisolated static func writeHistory(_ store: BuildHistoryStore, records: [BuildActivity], updates: [String: Admission], retainedIDs: [String: Admission].Keys, admission: Bool = false, workflowCancellations: [String: BridgeValue] = [:], pruneArtifacts: Bool) async throws -> HistoryWriteResult {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<HistoryWriteResult, Error>) in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result {
                    let journal = BuildRequestJournal<Admission>(directory: store.directory)
                    var result = HistoryWriteResult()
                    if admission {
                        var committed = false
                        do {
                            try store.saveSnapshot(records, beforePublishing: {
                                try journal.save(updates, admission: true)
                                committed = true
                            })
                        } catch {
                            guard committed else { throw error }
                            // A failed rename cannot undo an accepted request. Republish the view through the history writer.
                            result.needsSnapshotRepair = true
                            return result
                        }
                    } else {
                        let keepExisting: [String: (Admission) -> Bool] = updates.compactMapValues { entry in
                            guard let uncertain = entry.record, isUncertainXcodeAttempt(uncertain) else { return nil }
                            return { existing in existing.record.map { confirmsXcodeOutcome($0, for: uncertain) } == true }
                        }
                        result.retained = try journal.save(updates, keepExisting: keepExisting, workflowCancellations: workflowCancellations)
                        try store.saveSnapshot(records.map { result.retained[$0.id.uuidString]?.record ?? $0 })
                    }
                    if pruneArtifacts { store.pruneArtifacts(retaining: Set(records.map { $0.id.uuidString }).union(retainedIDs)) }
                    return result
                })
            }
        }
    }

    // MARK: - Independent observers and diagnostic review

    /// A read-only observer owns its deadline, never the underlying operation.
    /// Cancellation or a disconnected caller therefore cannot cancel a build.
    func waitForActivity(_ id: UUID, afterRevision: Int?, timeoutMs: Int) async throws -> (activity: BuildActivity, timedOut: Bool) {
        guard (0...WorkflowContract.maximumWaitMilliseconds).contains(timeoutMs) else { throw WorkflowFieldError("outOfRange", field: "timeoutMs", limit: WorkflowContract.maximumWaitMilliseconds) }
        let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
        try Task.checkCancellation()
        if needsHistoryReconciliation(id) {
            let cached = activity(id)
            if try await waitForHistoryRecovery(id, until: deadline) == false {
                guard let record = cached ?? activity(id) else { throw BuildError.historyUnavailable }
                return (record, true)
            }
        }
        while true {
            try Task.checkCancellation()
            guard let record = activity(id) else { throw BuildError.notFound }
            if !record.status.isPending || afterRevision.map({ (record.stateRevision ?? 0) != $0 }) == true {
                return (record, false)
            }
            if ContinuousClock.now >= deadline { return (record, true) }
            try await Task.sleep(for: min(.milliseconds(100), ContinuousClock.now.duration(to: deadline)))
        }
    }

    /// Concurrent observers share saved-result decoding, or one legacy extraction and durable write.
    func result(_ id: UUID) async throws -> BuildResult {
        guard let record = try await observedActivity(id) else { throw BuildError.notFound }
        return try await result(record)
    }

    func result(_ record: BuildActivity) async throws -> BuildResult {
        let id = record.id
        guard !record.status.isPending, record.status != .unknown else { throw WorkflowFieldError("resultsPending", field: "activityID", existingActivityID: id) }
        if let query = resultQueries[id] { return try await query.value }
        guard !artifactCleanupReserved(id) else { throw WorkflowFieldError("busy", field: "activityID", existingActivityID: id) }
        let storage = BuildResultStore(root: store.directory), reader = readResult
        let cachedOutput = record.hasPrivateInput == true ? Data() : outputs[id]?.bytes
        let log = store.logURL(id)
        let cached = recentResults.first { $0.id == id }
        let cleanupAttempted = resultRemovalAttempts.contains(id)
        let task = Task {
            defer { resultQueries[id] = nil }
            if record.hasPrivateInput != true {
                let saved = try await storage.loadAsync(id, reusing: cached)
                recentResults.removeAll { $0.id == id }
                if let saved {
                    rememberResult(saved)
                    return saved.result
                }
                if cleanupAttempted { return removedResult(for: record) }
            }
            let value = await Task.detached(priority: .userInitiated) {
                reader(record, cachedOutput ?? Self.savedOutput(at: log))
            }.value
            if record.hasPrivateInput != true { try await storage.saveAsync(value, id: id) }
            return value
        }
        resultQueries[id] = task
        return try await task.value
    }

    /// A response can outlive its result read while it checks source freshness.
    func resultForDelivery(_ result: BuildResult, activity record: BuildActivity) throws -> BuildResult {
        guard !artifactCleanupReserved(record.id) else {
            throw WorkflowFieldError("busy", field: "activityID", existingActivityID: record.id)
        }
        let files = FileManager.default
        if resultRemovalAttempts.contains(record.id),
           !files.fileExists(atPath: BuildResultStore(root: store.directory).url(record.id).path) {
            return removedResult(for: record)
        }
        // Interrupted cleanup may remove the bundle while leaving the saved historical facts.
        if result.artifactAvailability == "available", let path = record.resultBundlePath,
           !files.fileExists(atPath: path) {
            var expired = result
            expired.artifactAvailability = "expired"
            expired.artifacts.removeAll { $0.kind == "xcresult" }
            return expired
        }
        return result
    }

    private func removedResult(for record: BuildActivity) -> BuildResult {
        var result = BuildResult()
        result.artifactAvailability = "expired"
        result.extractionErrors = ["resultRemoved"]
        result.processOutcome = record.processOutcome ?? record.status.rawValue
        result.cancellationOutcome = record.cancellationOutcome
        result.sourceProvenance = record.sourceProvenance
        return result
    }

    /// Keep recent paginated readers warm while bounding retention across activities by both count and file bytes.
    private func rememberResult(_ snapshot: BuildResultStore.Snapshot) {
        var bytes = snapshot.bytes + recentResults.reduce(0) { $0 + $1.bytes }
        while bytes > BuildResultStore.maximumBytes || recentResults.count >= 4 {
            bytes -= recentResults.removeLast().bytes
        }
        recentResults.insert(snapshot, at: 0)
    }

    /// Queue positions are current presentation facts, not persisted execution provenance.
    func presentation(_ record: BuildActivity) -> BuildActivity {
        var value = record
        value.xcodeCheckInProgress = xcodeChecks[record.id] != nil
        value.queuePosition = record.status == .queued ? queuePositionForActivity(record.id) ?? records.filter { $0.status == .queued }.sorted { $0.createdAt < $1.createdAt }.firstIndex { $0.id == record.id }.map { $0 + 1 } : nil
        if let workflow = record.workflowID { value.workflowPendingCount = records.filter { $0.id != record.id && $0.owner == record.owner && $0.workflowID == workflow && $0.status == .queued }.count }
        return value
    }

    /// The admission ledger retains metadata after visible-history eviction.
    func activity(_ id: UUID) -> BuildActivity? { records.first { $0.id == id } ?? ledger[id.uuidString]?.record }

    private func needsHistoryReconciliation(_ id: UUID) -> Bool {
        guard !historyLoadedCompletely else { return false }
        if ledger[id.uuidString] == nil { return true }
        guard let current = activity(id) else { return false }
        return Self.isProvisionalRecovery(current) || Self.isUncertainXcodeAttempt(current)
    }

    func observedActivity(_ id: UUID) async throws -> BuildActivity? {
        try Task.checkCancellation()
        if needsHistoryReconciliation(id) { try await startObservedHistoryRecovery(id).value }
        try Task.checkCancellation()
        return activity(id)
    }

    private func startObservedHistoryRecovery(_ id: UUID) -> Task<Void, Error> {
        if let recovery = observedHistoryRecoveries[id] { return recovery }
        let recovery = Task {
            defer { observedHistoryRecoveries[id] = nil }
            try await recoverAdmissionHistory(for: id)
        }
        observedHistoryRecoveries[id] = recovery
        return recovery
    }

    /// The observer can stop waiting independently of the shared recovery and its synchronous disk reads.
    private func waitForHistoryRecovery(_ id: UUID, until deadline: ContinuousClock.Instant) async throws -> Bool {
        let recovery = startObservedHistoryRecovery(id)
        guard ContinuousClock.now < deadline else { return false }
        let (events, continuation) = AsyncStream.makeStream(of: Result<Void, Error>.self)
        let signal = Task {
            let result = await recovery.result
            guard !Task.isCancelled else { return }
            continuation.yield(result)
            continuation.finish()
        }
        let timer = Task {
            try? await Task.sleep(until: deadline, clock: .continuous)
            if !Task.isCancelled { continuation.finish() }
        }
        defer { signal.cancel(); timer.cancel() }
        var iterator = events.makeAsyncIterator()
        let result = await iterator.next()
        try Task.checkCancellation()
        guard let result, ContinuousClock.now < deadline else { return false }
        try result.get()
        return true
    }

    func recoverQueueHistory() async throws {
        guard !queueHistoryReady else { return }
        try await recoverAdmissionHistory()
    }

    /// Reconcile queue ownership and the requested activity against the same durable snapshot.
    private func recoverAdmissionHistory(for id: UUID? = nil) async throws {
        guard let history = await reloadIncompleteHistory() else { throw BuildError.historyUnavailable }
        try Task.checkCancellation()
        let canStartBeforeRecovery = queueHistoryReady && !busy
        let recoveredBlockers = history.records.filter { $0.status == .unknown && $0.queueReleased != true }
        var toReconcile = Set(records.lazy.filter { $0.status == .unknown && $0.queueReleased != true }.map(\.id))
        toReconcile.formUnion(recoveredBlockers.map(\.id))
        if let id { toReconcile.insert(id) }
        for activityID in toReconcile { _ = recoveryActivity(activityID, history: history) }
        ledger.merge(history.ledger, uniquingKeysWith: { current, _ in current })
        let visibleIDs = Set(records.map(\.id))
        let blockers = recoveredBlockers.compactMap { saved -> BuildActivity? in
            guard !visibleIDs.contains(saved.id), let restored = activity(saved.id),
                  restored.status == .unknown, restored.queueReleased != true else { return nil }
            return restored
        }
        if !blockers.isEmpty { records = retainedHistory(records + blockers) }
        if !queueHistoryReady { queueHistoryReady = true }
        if records.contains(where: { $0.status == .unknown && $0.queueReleased != true }) { resolveUnknownWhenIdle() }
        if !canStartBeforeRecovery && !busy { schedule() }
    }

    /// Recovered attempts are reconciled individually so they cannot replace the live queue.
    func reloadIncompleteHistory() async -> HistorySnapshot? {
        guard !historyLoadedCompletely else { return nil }
        let reload: Task<HistorySnapshot, Never>
        if let historyReload { reload = historyReload }
        else {
            reload = Task { [weak self, store] in
                defer { self?.historyReload = nil }
                return await Self.loadHistory(store: store)
            }
            historyReload = reload
        }
        let history = await reload.value
        guard !history.failed else { return nil }
        resultRemovalAttempts.formUnion(Self.removedResultIDs(in: history, store: store))
        return history
    }

    func recoveryActivity(_ id: UUID, history: HistorySnapshot?) -> BuildActivity? {
        let current = activity(id)
        let key = id.uuidString
        guard pendingAdmissions[id] == nil, current?.status.isPending != true, let history,
              let admission = history.ledger[key], let saved = admission.record else { return current }
        if let current, !Self.prefersHistoryRecord(saved, over: current) { return current }
        ledger[key] = admission
        if let index = records.firstIndex(where: { $0.id == id }) { records[index] = saved }
        return saved
    }

    /// Presentation can open a recorded result whose row has aged out of the visible history.
    func revealHistoryRecord(_ id: UUID) -> Bool {
        guard let record = activity(id) else { return false }
        if !records.contains(where: { $0.id == id }) {
            records = (records + [record]).sorted { $0.createdAt < $1.createdAt }
        }
        return true
    }

    func confirmsNoAdmission(_ id: UUID, history: HistorySnapshot?) -> Bool {
        (historyLoadedCompletely || history != nil) && pendingAdmissions[id] == nil
            && history?.ledger[id.uuidString] == nil && ledger[id.uuidString] == nil && activity(id) == nil
    }

    /// Read-only settings extraction never builds and is restricted to this invocation's managed DerivedData.
    func productsFor(_ id: UUID) async throws -> [BuildProduct] {
        guard let record = activity(id), record.parameters.backend == .cli else { throw BuildError.notFound }
        if let cache = record.compilationDerivedDataPath {
            let owner = ledger.values.compactMap(\.record).filter { $0.compilationDerivedDataPath == cache && $0.startedAt != nil }.max { $0.createdAt < $1.createdAt }
            guard owner?.id == id else { throw BuildError.selectionExpired }
        }
        if let products = record.products { return products }
        guard record.status == .succeeded, record.parameters.operation == .build, record.parameters.intent != .catalogue else { throw BuildError.context }
        var project = record.project; project.developerDirectory = record.selectedDeveloperDirectory
        let derived = record.compilationDerivedDataPath.map { URL(fileURLWithPath: $0) } ?? store.directory.appendingPathComponent(id.uuidString + "-DerivedData")
        let command = try record.parameters.command(project: project, derivedDataPath: derived.path)
        let result = await Task.detached { EnvironmentInspector.boundedCapture(command.executable, Array(command.arguments.dropLast()) + ["-showBuildSettings", "-json"], directory: command.directory, environment: command.environment, timeout: 30, maximumBytes: 8 * 1024 * 1024) }.value
        guard result.0 == 0 else { throw BuildError.catalogueResponse }
        let products = try BuildProduct.parse(output: result.1, derivedData: derived)
        guard activity(id)?.stateRevision == record.stateRevision else { throw BuildError.context }
        update(id) { $0.products = products }; persist(); return products
    }
    func artifactCleanupReserved(_ id: UUID) -> Bool { records.contains { $0.cleanupActivityID == id && ($0.status.isPending || $0.status == .unknown) } }
    func artifactInUse(_ id: UUID) -> Bool { artifactLeases.contains(id) || resultQueries[id] != nil || diagnosticQueries[id] != nil }
    /// Deletion is a persisted build-queue activity, sharing FIFO and cancellation with every local operation.
    private func performManagedCleanup(_ record: BuildActivity) async throws {
        guard let target = record.cleanupActivityID, let manifest = record.cleanupArtifacts, !artifactInUse(target) else { throw BuildError.context }
        recentResults.removeAll { $0.id == target }
        let paths = try artifacts(target), root = store.directory
        let resultPath = BuildResultStore(root: root).url(target).path
        let snapshots = try await ManagedArtifactReader.prepareRemoval(paths, root: root)
        guard snapshots.map(\.artifact) == manifest, !artifactInUse(target), !Task.isCancelled else { throw BuildError.sourceChanged }
        for snapshot in snapshots {
            guard !Task.isCancelled, !artifactInUse(target), launchID == record.id else { throw CancellationError() }
            if snapshot.artifact.path == resultPath, !resultRemovalAttempts.contains(target) {
                update(record.id) { $0.cleanupResultRemovalStarted = true }
                persist()
                try await flushHistory()
                resultRemovalAttempts.insert(target)
                guard !artifactInUse(target), launchID == record.id else { throw CancellationError() }
            }
            try await ManagedArtifactReader.removeUnchanged(snapshot, root: root)
            update(record.id) { $0.cleanupRemoved = ($0.cleanupRemoved ?? []) + [snapshot.artifact.id] }; persist()
        }
    }
    func artifacts(_ id: UUID) throws -> [URL] {
        guard let record = activity(id), !artifactInUse(id), !record.status.isPending, record.status != .unknown else { throw BuildError.context }
        let base = store.directory.appendingPathComponent(id.uuidString)
        return [base.appendingPathExtension("xcresult"), base.appendingPathExtension("log"), URL(fileURLWithPath: base.path + ".tests.json"), URL(fileURLWithPath: base.path + "-DerivedData"), BuildResultStore(root: store.directory).url(id), URL(fileURLWithPath: base.path + ".selection.txt"), URL(fileURLWithPath: base.path + "-Attachments"), store.directory.appendingPathComponent("ArtifactIndex").appendingPathComponent(id.uuidString)].filter { url in
            FileManager.default.fileExists(atPath: url.path) && !records.contains { ($0.status.isPending || $0.status == .unknown) && $0.preparedDerivedDataPath == url.path }
        }
    }

    /// Admission preconditions are shared with the MCP readiness check. Queue occupancy alone is not a blocker.
    func readinessBlocker(project: ProjectContext, parameters: BuildParameters, simulatorConfirmed: Bool, activityID: UUID? = nil) -> BuildError? {
        guard !stopped, mayAdmit(), accepts(project, activityID: activityID) else { return .context }
        guard ledger.count < 10_000, pendingCount < 100 else { return .capacity }
        guard parameters.backend != .cli || !simulatorConfirmed else { return .arguments }
        if parameters.backend == .xcodeMCP, parameters.intent == .run {
            guard simulatorConfirmed, parameters.platform != .tvos else { return .configuration }
        } else if parameters.backend == .xcodeMCP {
            guard simulatorConfirmed, xcode.supports(parameters.operation), xcode.hasWorkspace(parameters.workspaceTab, path: project.workspace), xcode.project == project else { return .configuration }
        }
        return nil
    }

    /// Uses the same checkout inspector and Xcode resolver as admission without creating a record.
    func inspectReadiness(project: ProjectContext) async throws -> String {
        guard try await inspect(project) == project, accepts(project) else { throw BuildError.context }
        return try await resolveDeveloper(project)
    }

    /// Resolve the native iOS Simulator target once, before a macro build attempt is saved.
    func prepareMacroIOSBuild(source: ProjectContext, isolated: ProjectContext, profile: ProfileSnapshot,
                              simulator: MacroStepSettings? = nil) async throws -> MacroPreviewModel.BuildAttempt {
        guard let preset = profile.profile.macroIOSBuild, let target = profile.profile.appleTarget else { throw BuildError.configuration }
        let developer = try await resolveDeveloper(source)
        var project = isolated
        project.appleTarget = target
        project.developerDirectory = developer
        let catalogue = try await validateSelection(project, preset.scheme, false, profile.id, profile.revision)
        let available = catalogue.destinations.filter { $0.platform == .ios && UUID(uuidString: $0.id) != nil }
        let destination: BuildDestination?
        if let simulator {
            guard let device = try await MacroSimulatorDestination.resolve(simulator, in: project) else { throw BuildError.configuration }
            destination = available.first { UUID(uuidString: $0.id) == device }
        } else {
            let selected = panelDraft(project: source, developer: developer).destinationID
            destination = available.first(where: { $0.id == selected }) ?? available.first
        }
        guard let destination else { throw BuildError.configuration }
        let parameters = BuildParameters(scheme: preset.scheme, configuration: preset.configuration, destinationID: destination.id, platform: .ios)
        try catalogue.validate(parameters)
        let path = project.path
        let revision = try await Task.detached { try SourceRevisionReader.capture(path: path, exclusions: profile.profile.sourceExclusions ?? []) }.value
        guard try await inspect(project) == project else { throw BuildError.sourceChanged }
        return .init(id: UUID(), project: project, parameters: parameters, sourceRevision: revision,
                     preserveProducts: simulator.map { _ in true })
    }

    func canInput(_ id: UUID) -> Bool { launchID == id && session != nil && active?.status == .running && !finishingIDs.contains(id) }
    func privateInput(_ id: UUID, bytes: Data) async throws {
        guard canInput(id), let worker = workers[id] else { throw BuildError.notFound }
        try await worker.makePrivate()
        guard canInput(id) else { throw BuildError.stopped }
        buildEvents?.makePrivate(); buildEventsMonitor?.cancel(); buildEventsMonitor = nil
        update(id) { $0.hasPrivateInput = true; $0.executionProgress = nil }
        persist()
        try await flushHistory()
        guard canInput(id) else { throw BuildError.stopped }
        let accepted = session?.send(bytes) == true
        if accepted { update(id) { $0.needsInput = false } }
        guard accepted else { throw BuildError.capacity }
    }
    func resize(_ id: UUID, columns: Int, rows: Int) { if canInput(id) { session?.resize(columns: columns, rows: rows) } }

    func attachTerminal(owner: UUID, output: @escaping (UUID, Data) -> Void) { terminalOwner = owner; terminalOutput = output }
    func detachTerminal(owner: UUID) { if terminalOwner == owner { terminalOwner = nil; terminalOutput = nil } }
    func savedLogURL(_ id: UUID) -> URL? {
        guard records.contains(where: { $0.id == id }), FileManager.default.fileExists(atPath: store.logURL(id).path) else { return nil }
        return store.logURL(id)
    }
    func readLog(_ id: UUID, after cursor: Int, privateChannel: Bool = false) throws -> BuildLogSlice {
        guard records.contains(where: { $0.id == id }) else { throw BuildError.notFound }
        if records.first(where: { $0.id == id })?.hasPrivateInput == true && !privateChannel { return .init(text: "", nextCursor: cursor, gap: false) }
        if records.first(where: { $0.id == id })?.status.isPending == true, let output = outputs[id] { return output.read(after: cursor) }
        guard let handle = FileHandle(forReadingAtPath: store.logURL(id).path) else { return .init(text: "", nextCursor: cursor, gap: false) }
        defer { try? handle.close() }
        let size = Int(try handle.seekToEnd()); let offset = min(cursor, size)
        try handle.seek(toOffset: UInt64(offset))
        let bytes = try handle.read(upToCount: 64 * 1024 + 4) ?? Data()
        return BuildOutput.slice(bytes, base: offset, after: cursor)
    }
    func diagnostic(_ id: UUID) async throws -> String { try await diagnosticPayload(id).prompt }
    /// The complete numbered prompt is bounded, including configuration; framing and identity remain intact.
    func diagnosticPayload(_ id: UUID) async throws -> (prompt: String, truncated: Bool) {
        try Task.checkCancellation()
        guard let record = records.first(where: { $0.id == id }), record.diagnosticAvailable else { throw BuildError.diagnostic }
        guard !artifactCleanupReserved(id) else { throw WorkflowFieldError("busy", field: "activityID", existingActivityID: id) }

        let task: Task<(prompt: String, truncated: Bool), Never>
        if let existing = diagnosticQueries[id] {
            guard existing.revision == record.stateRevision else { throw WorkflowFieldError("busy", field: "activityID", existingActivityID: id) }
            task = existing.task
        } else {
            let cached = outputs[id]?.bytes
            let log = store.logURL(id)
            let instructions = text("build.diagnostic.instructions")
            task = Task {
                defer { diagnosticQueries[id] = nil }
                return await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async {
                        let output = cached ?? Self.savedOutput(at: log)
                        continuation.resume(returning: Self.renderDiagnostic(record, output: output, instructions: instructions))
                    }
                }
            }
            diagnosticQueries[id] = (record.stateRevision, task)
        }
        let payload = await task.value
        try Task.checkCancellation()
        guard let current = records.first(where: { $0.id == id }), current.diagnosticAvailable,
              current.stateRevision == record.stateRevision else { throw BuildError.diagnostic }
        return payload
    }

    private nonisolated static func renderDiagnostic(_ record: BuildActivity, output: Data, instructions: String) -> (prompt: String, truncated: Bool) {
        let configuration = DiagnosticText.bounded(record.parameters.scheme + " | " + record.parameters.configuration + " | " + record.parameters.destinationID + " | " + record.parameters.testPlan + " | " + record.parameters.workspaceTab + " | " + record.parameters.testIdentifiers.joined(separator: ", "), limit: 8192)
        let header = """
        \(instructions)
        ID: \(record.id.uuidString)
        Checkout: \(record.project.path)
        Branch: \(record.project.branch); SHA: \(record.project.commit)
        Backend: \(record.parameters.backend.rawValue); operation: \(record.parameters.operation.rawValue)
        Xcode: \(record.selectedDeveloperDirectory ?? "unknown")
        Parameters: \(configuration.text)
        Preparation: \(record.errorCode ?? "none")
        Status: \(record.status.rawValue); exit: \(record.exitCode.map(String.init) ?? "unknown")
        """
        let raw = DiagnosticText.bounded(String(decoding: output, as: UTF8.self))
        let boundedHeader = DiagnosticText.bounded(header, limit: 16 * 1024)
        let fragment = DiagnosticText.bounded(DiagnosticText.numbered(raw.text), limit: DiagnosticText.maximumBytes - boundedHeader.text.utf8.count - 256)
        let truncated = configuration.truncated || boundedHeader.truncated || raw.truncated || fragment.truncated
        return (boundedHeader.text + (truncated ? "\n[TRUNCATED DIAGNOSTIC]" : "") + "\n<diagnostic-data>\n" + fragment.text + "\n</diagnostic-data>", truncated)
    }
}
