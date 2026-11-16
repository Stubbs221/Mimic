//
//  MacroPreviewModel.swift
//  Mimic
//
//  Created by Василий Маслов on 15.11.2026.
import Combine
import Foundation
import MimicCore

enum MacroBootstrapFailure: LocalizedError {
    case unavailable, checkout, admission, unknownResult, unknownJenkins, rejectedJenkins, failed(TaskStatus)

    var errorDescription: String? {
        switch self {
        case .unavailable: "Импортируйте доверенный профиль с действием Bootstrap для iOS."
        case .checkout: "Выберите checkout проекта перед запуском макроса."
        case .admission: "Mimic не смог поставить Bootstrap в очередь. Проверьте требования профиля и состояние очереди."
        case .unknownResult: "Результат Bootstrap не подтверждён. Макрос остановлен на этом шаге."
        case .unknownJenkins: "Jenkins не подтвердил отправку. Проверьте историю CI перед повтором."
        case .rejectedJenkins: "Jenkins отклонил запуск. Проверьте историю CI."
        case .failed(let status):
            status == .interrupted ? "Bootstrap прерван. Его результат не подтверждён." : "Bootstrap не завершился успешно. Push ещё не выполнен."
        }
    }
}

/// Coordinates the opt-in catalogue and its isolated Git runs.
@MainActor
final class MacroPreviewModel: ObservableObject {
    enum Step: String, Codable, CaseIterable, Identifiable {
        case rebase, bootstrap, push, jenkins
        var id: Self { self }
        var title: String {
            switch self {
            case .rebase: "Rebase"
            case .bootstrap: "Bootstrap"
            case .push: "Push"
            case .jenkins: "АТ в Jenkins"
            }
        }
        var detail: String {
            switch self {
            case .rebase: "origin/develop"
            case .bootstrap: "iOS"
            case .push: "Подтверждение"
            case .jenkins: "ios-ui-tests"
            }
        }
    }

    struct Node: Codable, Equatable, Identifiable {
        var id = UUID()
        var step: Step
        var value = ""
        var askAtLaunch = false
        var x: Double = 0
        var y: Double = 0
    }

    struct Entry: Codable, Equatable, Identifiable {
        var id: String
        var revision: Int
        var title: String
        var author: String
        var editable: Bool
        var appearance: MacroLauncherAppearance
        var nodes: [Node]
        var stars: Int
        var weekly: Int
        var starred = false
    }

    enum Phase: String, Codable {
        case working, conflict, push, interrupted, accepted, completed, failed, cancelled
        var active: Bool { self == .working || self == .conflict || self == .push || self == .interrupted }
    }

    /// A fresh ID invalidates earlier approvals even when the remote ref returns to a previously reviewed SHA.
    struct PushConfirmation: Codable, Equatable, Identifiable {
        var id = UUID()
        let oldSHA: String
        let newSHA: String
        let remoteChanged: Bool
        var remote: String? = nil
    }

    /// The assistant receives only the isolated run checkout. Git decides when the step is done.
    struct ConflictHandoff: Codable, Equatable {
        let baseSHA: String
        let checkoutPath: String
        let instructions: String
        var agent: AIProvider? = nil

        init(baseSHA: String, checkout: URL) {
            self.baseSHA = baseSHA
            checkoutPath = checkout.path
            instructions = """
            Разреши текущий конфликт Git rebase в checkout:
            \(checkoutPath)

            Работай только в этой копии. Сохрани изменения ветки и базы \(baseSHA). +            Разреши все конфликты, добавь исправленные файлы в индекс и доведи git rebase --continue до конца. +            Оставь исходную ветку активной и checkout чистым. Bootstrap, push и CI выполняет Mimic.
            """
        }
    }

    struct Run: Codable, Equatable, Identifiable {
        var id: UUID
        var macroID: String
        var title: String
        var revision: Int
        var nodes: [Node]
        var answers: [String: String]
        var checkout: URL
        var branch: String?
        var step = 0
        var phase: Phase = .working
        var conflictHandoff: ConflictHandoff?
        var pushConfirmation: PushConfirmation?
        var failure: String?
        var live: Bool? = nil
        var acceptedURL: URL? = nil
        var jenkinsRequestID: UUID? = nil
        var startedAt: Double? = nil
        var jenkinsURL: URL? { acceptedURL ?? (phase == .accepted && live != true ? MacroPreviewFixture.simulatedJenkinsURL : nil) }
        var completedStages: Int {
            phase == .accepted || phase == .completed ? nodes.count : min(max(0, step), nodes.count)
        }
        var actionTitle: String {
            switch phase {
            case .push: "Подтвердить push"
            case .conflict: "Конфликт rebase"
            case .interrupted: "Продолжить"
            case .working: nodes.indices.contains(step) ? nodes[step].step.title : "Ход запуска"
            default: "Результат"
            }
        }
        /// Short tooltip copy keeps the current action readable in the compact launcher.
        var stageHelp: String {
            switch phase {
            case .working: nodes.indices.contains(step) ? nodes[step].step.title + " · \(step + 1)/\(nodes.count)" : actionTitle
            case .conflict: "Разрешить конфликт rebase"
            case .push: "Подтвердить push"
            case .interrupted: "Продолжить макрос"
            default: actionTitle
            }
        }
        var message: String {
            switch phase {
            case .working: nodes[step].step.title + " · " + String(step + 1) + "/" + String(nodes.count)
            case .conflict: "Конфликт rebase"
            case .push:
                pushConfirmation?.remoteChanged == true
                    ? "Удалённая ветка изменилась. Сверьте SHA и подтвердите push заново."
                    : "Требуется подтверждение push"
            case .interrupted: failure ?? "Макрос прерван. Его можно продолжить."
            case .accepted: "Jenkins принял запуск"
            case .completed: "Выполнено"
            case .failed: failure ?? "Запуск остановлен"
            case .cancelled: "Отменено"
            }
        }
        enum CodingKeys: String, CodingKey {
            case id, macroID, title, revision, nodes, answers, checkout, branch, step, phase, conflictHandoff, pushConfirmation, failure, live, acceptedURL, jenkinsRequestID, startedAt
        }
    }

    /// Keep the confirmed progress and CI reference without retaining checkout paths, arguments or diagnostic output.
    struct HistoryItem: Codable, Equatable, Identifiable {
        let id: UUID
        let macroID: String
        let startedAt: Double?
        let branch: String?
        var phase: Phase
        let step: Step?
        let completedStages: Int
        let totalStages: Int
        var jenkinsURL: URL?
        let jenkinsRequestID: UUID?

        init(run: Run) {
            id = run.id
            macroID = run.macroID
            startedAt = run.startedAt
            branch = run.branch ?? MacroPreviewFixture.branch
            phase = run.phase
            step = run.nodes.indices.contains(run.step) ? run.nodes[run.step].step : nil
            completedStages = run.completedStages
            totalStages = run.nodes.count
            jenkinsURL = run.jenkinsURL
            jenkinsRequestID = run.jenkinsRequestID
        }
    }

    struct Snapshot: Encodable {
        var entries: [Entry]
        var pins: MacroLauncherPins
        var run: Run?
        var message: String?
        var history: [HistoryItem] = []
        var historyNotice: String?
        var profileBootstrap = false
        var live = false
        var jenkinsJob: String?
        let checkout = "Новый временный репозиторий"
        let branch = MacroPreviewFixture.branch
        let colors = Dictionary(uniqueKeysWithValues: MacroLauncherAppearance.Tone.allCases.map {
            ($0.rawValue, String(format: "#%06x", $0.previewRGB))
        })

        enum CodingKeys: String, CodingKey {
            case entries, pins, run, message, history, historyNotice, profileBootstrap, live, jenkinsJob, checkout, branch, colors
        }
    }

    struct Command: Codable {
        enum Operation: String, Codable { case pin, unpin, reorder, star, launch, resolve, checkRebase, confirmPush, resume, cancel, alwaysOn }
        var operation: Operation
        var macroID: String?
        var pins: [String]?
        var revision: UInt64?
        var runID: UUID?
        var conflict: Bool?
        var agent: String?
        var answers: [String: String]?
        var confirmationID: UUID?
        var oldSHA: String?
        var newSHA: String?
        var starred: Bool?
        var live: Bool?
    }

    struct BootstrapPlan: Codable {
        let source: ProjectContext
        let execution: ProfileExecution?
        var remote: String? = nil
        var jenkins: [String: ProfileExecution]? = nil
    }

    /// The queue record and the checkpoint share this identity before the adapter is allowed to start.
    struct BootstrapAttempt: Codable {
        let taskID: UUID
        let project: ProjectContext
        let execution: ProfileExecution
    }

    struct BootstrapDriver {
        let capture: (ProjectContext?, Entry, [String: String]) throws -> BootstrapPlan
        let wait: (BootstrapAttempt, UUID, Bool) async throws -> Void
        let cancel: (UUID) -> Void
        let ownsActiveCheckout: (URL) -> Bool
        let submitJenkins: (ProjectContext, ProfileExecution, UUID, MacroPreviewFixture) async throws -> URL
        let reconcileJenkins: (UUID) throws -> URL
    }

    /// The push intent is saved before starting Git. Approvals never survive a restart.
    private struct Checkpoint: Codable {
        enum Stage: String, Codable { case resolvingRebase, bootstrap, awaitingPush, sendingPush, afterPush, submittingJenkins }
        let run: Run
        let review: MacroPreviewFixture.PushReview?
        let stage: Stage
        let bootstrap: BootstrapAttempt?
        let plan: BootstrapPlan?
        var jenkinsRequest: UUID? = nil
    }

    /// Definitions and votes belong to the catalogue. Launch parameters and checkouts live in the run checkpoint.
    private struct Catalog: Codable {
        struct Vote: Codable {
            let firstStarAt: Date
            var starred: Bool
        }

        var entries: [Entry]
        var votes: [String: Vote] = [:]

        func snapshot(now: Date) -> [Entry] {
            entries.map { entry in
                guard let vote = votes[entry.id], vote.starred else { return entry }
                var counted = entry
                counted.starred = true
                counted.stars += 1
                if now.timeIntervalSince(vote.firstStarAt) < 7 * 24 * 60 * 60 { counted.weekly += 1 }
                return counted
            }
        }
    }

    static let user = "Василий"
    static let profileMacroID = "preview-1"
    static let previewURL = URL(string: "https://gitlab.example.invalid")
    static let directoryName = "MacroPreview"
    @Published private(set) var state: Snapshot
    var showAlwaysOn: ((String, ProjectContext?) -> Void)?
    var allowsLaunch: ((ProjectContext?) -> Bool)?
    private let storage: MacroLauncherPreferences
    private let scope: MacroLauncherScope
    private let directory: URL
    private let catalogURL: URL
    private let historyURL: URL
    private var historyReadable = true
    private var catalog: Catalog
    private let runsDirectory: URL
    private let bootstrapDriver: BootstrapDriver?
    private var bootstrapPlan: BootstrapPlan?
    private var checkpoint: Checkpoint?
    private var worker: Task<Void, Never>?
    private var conflictWatcher: Task<Void, Never>?
    private var fixture: MacroPreviewFixture?
    private var admittedRuns: Set<UUID> = []

    init(directory: URL, runsDirectory: URL? = nil, defaults: UserDefaults? = UserDefaults(suiteName: "local.vmaslov.Mimic.MacroPreview"),
         pilotProfileID: String? = nil, bootstrapDriver: BootstrapDriver? = nil) throws {
        guard let defaults, let base = Self.previewURL else { throw MacroLauncherError.invalidScope }
        self.directory = directory
        self.runsDirectory = runsDirectory ?? directory
        self.bootstrapDriver = bootstrapDriver
        let catalogURL = directory.appendingPathComponent("catalog.json")
        self.catalogURL = catalogURL
        historyURL = directory.appendingPathComponent("run-history.json")
        let catalog: Catalog
        do {
            catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: catalogURL))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            catalog = Catalog(entries: pilotProfileID == nil ? Self.examples() : Self.profileExamples())
        }
        self.catalog = catalog
        scope = try MacroLauncherScope(profileID: pilotProfileID.map { "pilot:" + $0 } ?? "macro-preview", gitLabBase: base, userID: 1)
        storage = MacroLauncherPreferences(defaults: defaults)
        let entries = catalog.snapshot(now: Date())
        let pins = try storage.load(for: scope)
        let initializationKey = pilotProfileID.map { "macroPilot.initialized." + $0 } ?? "initialized"
        if !defaults.bool(forKey: initializationKey) {
            var next = pins
            for entry in entries.prefix(5) where !next.ids.contains(entry.id) {
                next = try storage.apply(.pin(entry.id), to: scope, expectedRevision: next.revision)
            }
            defaults.set(true, forKey: initializationKey)
        }
        state = Snapshot(entries: entries, pins: try storage.load(for: scope), profileBootstrap: bootstrapDriver != nil, live: pilotProfileID != nil)
        do {
            state.history = try JSONDecoder().decode([HistoryItem].self, from: Data(contentsOf: historyURL))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // No runs were recorded before this launch.
        } catch {
            historyReadable = false
            state.historyNotice = "Не удалось прочитать сохранённую историю."
        }
        do {
            let saved = try JSONDecoder().decode(Checkpoint.self, from: Data(contentsOf: Self.checkpointURL(in: directory)))
            if state.history.contains(where: { $0.id == saved.run.id && !$0.phase.active }) {
                try FileManager.default.removeItem(at: Self.checkpointURL(in: directory))
                restoreHistory(excluding: nil)
                return
            }
            let candidates = [self.fixtureRoot(saved.run.id), directory.appendingPathComponent(saved.run.id.uuidString)]
            guard saved.run.nodes.indices.contains(saved.run.step),
                  let root = candidates.first(where: {
                      saved.run.checkout.standardizedFileURL.path == $0.appendingPathComponent("checkout").standardizedFileURL.path
                  }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let step = saved.run.nodes[saved.run.step].step
            switch saved.stage {
            case .resolvingRebase:
                guard step == .rebase, let handoff = saved.run.conflictHandoff,
                      handoff.checkoutPath == saved.run.checkout.path,
                      let plan = saved.plan, plan.source.branch == saved.run.branch else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                bootstrapPlan = plan
            case .bootstrap:
                guard step == .bootstrap, let attempt = saved.bootstrap, attempt.project.path == ProjectContext(path: saved.run.checkout.path).path,
                      attempt.project.branch == saved.run.branch else { throw CocoaError(.fileReadCorruptFile) }
            case .awaitingPush, .sendingPush:
                guard [.push, .jenkins].contains(step), saved.review != nil else { throw CocoaError(.fileReadCorruptFile) }
            case .afterPush:
                guard step == .jenkins, saved.review != nil else { throw CocoaError(.fileReadCorruptFile) }
            case .submittingJenkins:
                let node = saved.run.nodes[saved.run.step]
                guard step == .jenkins, saved.jenkinsRequest != nil, saved.plan?.jenkins?[node.id.uuidString] != nil else { throw CocoaError(.fileReadCorruptFile) }
            }
            bootstrapPlan = saved.plan
            checkpoint = saved
            fixture = MacroPreviewFixture(root: root, branch: saved.run.branch ?? MacroPreviewFixture.branch,
                                          pushedSHA: saved.stage == .afterPush ? saved.review?.newSHA : nil, publishingRemote: saved.plan?.remote)
            admittedRuns.insert(saved.run.id)
            if saved.stage == .resolvingRebase { setRun(saved.run) }
            else { self.interrupt(saved) }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // A fresh installation has no run to restore.
        }
        restoreHistory(excluding: state.run?.id)
    }

    deinit { worker?.cancel(); conflictWatcher?.cancel() }

    static func hasCheckpoint(in directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: Self.checkpointURL(in: directory).path)
    }

    func entry(_ id: String) -> Entry? { state.entries.first { $0.id == id } }

    // MARK: - Run history

    private func restoreHistory(excluding restoredID: UUID?) {
        var items = state.history
        for index in items.indices where items[index].id != restoredID && items[index].phase.active {
            items[index].phase = .interrupted
        }
        saveHistory(items)
        refreshHistoryLinks()
    }

    func refreshHistoryLinks() {
        guard let driver = bootstrapDriver else { return }
        var items = state.history
        for index in items.indices {
            if let request = items[index].jenkinsRequestID, let url = try? driver.reconcileJenkins(request) {
                items[index].jenkinsURL = url
            }
        }
        saveHistory(items)
    }

    private func setRun(_ run: Run) {
        var items = state.history
        var item = HistoryItem(run: run)
        if let request = item.jenkinsRequestID, let url = try? bootstrapDriver?.reconcileJenkins(request) {
            item.jenkinsURL = url
        }
        if let index = items.firstIndex(where: { $0.id == run.id }) {
            items[index] = item
        } else {
            items.insert(item, at: 0)
        }
        var perMacro: [String: Int] = [:]
        items = items.filter { item in
            perMacro[item.macroID, default: 0] += 1
            return perMacro[item.macroID, default: 0] <= 5
        }
        saveHistory(items)
        state.run = run
    }

    private func saveHistory(_ items: [HistoryItem]) {
        let changed = items != state.history
        if historyReadable, changed || state.historyNotice != nil {
            do {
                try JSONEncoder().encode(items).write(to: historyURL, options: .atomic)
                state.historyNotice = nil
            } catch {
                state.historyNotice = "Не удалось сохранить историю запусков."
            }
        }
        if changed { state.history = items }
    }

    // MARK: - Catalogue

    func updateJenkinsJob(_ job: String?) {
        if state.jenkinsJob != job { state.jenkinsJob = job }
    }

    func refreshCatalog() {
        let entries = catalog.snapshot(now: Date())
        if entries != state.entries { state.entries = entries }
    }

    private func saveCatalog(_ next: Catalog) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(next).write(to: catalogURL, options: .atomic)
        catalog = next
        refreshCatalog()
    }

    func publish(_ draft: Entry) {
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !draft.nodes.isEmpty else { state.message = "Добавьте название и хотя бы один шаг."; return }
        var next = draft
        next.title = title
        var updated = catalog
        if let index = updated.entries.firstIndex(where: { $0.id == draft.id }) {
            let current = updated.entries[index]
            guard current.editable, current.revision == draft.revision else {
                state.message = "Макрос изменился. Откройте его снова."; return
            }
            next.revision = current.revision + 1
            next.stars = current.stars; next.weekly = current.weekly; next.starred = current.starred
            updated.entries[index] = next
        } else {
            next.revision = 1; next.author = Self.user; next.editable = true
            next.stars = 0; next.weekly = 0; next.starred = false
            updated.entries.append(next)
        }
        do {
            try saveCatalog(updated)
            state.message = nil
        } catch {
            state.message = "Не удалось сохранить каталог макросов."
        }
    }

    func archive(_ entry: Entry) {
        guard let current = self.entry(entry.id), current.editable, current.revision == entry.revision else {
            state.message = "Макрос изменился. Откройте его снова."; return
        }
        var updated = catalog
        updated.entries.removeAll { $0.id == entry.id }
        updated.votes.removeValue(forKey: entry.id)
        do {
            try saveCatalog(updated)
            state.message = nil
        } catch {
            state.message = "Не удалось сохранить каталог макросов."
        }
    }

    func apply(_ command: Command, source: ProjectContext? = nil) {
        refreshCatalog()
        state.message = nil
        do {
            switch command.operation {
            case .pin, .unpin, .reorder:
                guard let revision = command.revision else { throw MacroLauncherError.invalidPins }
                let edit: MacroLauncherPreferences.Edit
                switch command.operation {
                case .pin:
                    guard let id = command.macroID, entry(id) != nil else { throw MacroLauncherError.invalidPins }
                    edit = .pin(id)
                case .unpin:
                    guard let id = command.macroID else { throw MacroLauncherError.invalidPins }
                    edit = .unpin(id)
                default: edit = .reorder(command.pins ?? [])
                }
                state.pins = try storage.apply(edit, to: scope, expectedRevision: revision)
            case .star:
                guard let starred = command.starred, let id = command.macroID, let entry = entry(id), entry.starred != starred else { return }
                var updated = catalog
                updated.votes[id] = .init(firstStarAt: updated.votes[id]?.firstStarAt ?? Date(), starred: starred)
                try saveCatalog(updated)
            case .alwaysOn:
                guard let id = command.macroID, entry(id) != nil || state.run?.macroID == id else { return }
                self.showAlwaysOn?(id, source)
            case .launch:
                guard let id = command.macroID, let entry = entry(id), let runID = command.runID else { return }
                guard self.allowsLaunch?(source) != false else { throw MacroBootstrapFailure.checkout }
                guard !admittedRuns.contains(runID) else { return }
                guard state.run?.phase.active != true else { state.message = "Уже выполняется другой макрос."; return }
                guard command.revision == UInt64(entry.revision) else { throw MacroLauncherError.conflict }
                let answers = command.answers ?? [:]
                let requested = entry.nodes.filter(\.askAtLaunch).map { $0.id.uuidString }
                guard Set(answers.keys).isSubset(of: Set(requested)),
                      requested.allSatisfy({ answers[$0]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false })
                else { state.message = "Укажите параметры запуска."; return }
                let plan: BootstrapPlan?
                do {
                    if state.live || id == Self.profileMacroID && self.bootstrapDriver != nil {
                        guard let driver = self.bootstrapDriver else { throw MacroBootstrapFailure.unavailable }
                        plan = try driver.capture(source, entry, answers)
                        if let jobs = plan?.jenkins?.values, !jobs.allSatisfy({ $0.action?.remote?.job == state.jenkinsJob }) {
                            throw ProfileError.revision
                        }
                    } else { plan = nil }
                } catch {
                    state.message = error.localizedDescription
                    return
                }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                if runsDirectory != directory {
                    try FileManager.default.createDirectory(at: runsDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                }
                if let previous = self.fixture {
                    if self.bootstrapDriver?.ownsActiveCheckout(previous.checkout) != true,
                       !MacroPreviewFixture.hasRebase(at: previous.checkout) { Task { await previous.discard() } }
                } else {
                    self.discardOldFixtures()
                }
                admittedRuns.insert(runID)
                self.bootstrapPlan = plan
                let fixture = MacroPreviewFixture(root: self.fixtureRoot(runID), branch: plan?.source.branch ?? MacroPreviewFixture.branch, publishingRemote: plan?.remote)
                self.fixture = fixture
                let run = Run(id: runID, macroID: id, title: entry.title, revision: entry.revision,
                              nodes: entry.nodes, answers: answers, checkout: fixture.checkout, branch: plan?.source.branch,
                              live: state.live, startedAt: Date().timeIntervalSince1970)
                let conflict = command.conflict == true
                execute(run) {
                    try await fixture.prepare(conflict: conflict, source: plan?.source)
                    return .ready
                }
            case .resolve:
                guard var run = state.run, run.id == command.runID, run.phase == .conflict, let fixture,
                      let agent = AIProvider.allCases.first(where: { $0.displayName == command.agent }) else { return }
                if var handoff = run.conflictHandoff {
                    guard handoff.agent == nil || handoff.agent == agent else { return }
                    handoff.agent = agent
                    run.conflictHandoff = handoff
                    try self.saveCheckpoint(run, stage: .resolvingRebase, plan: self.bootstrapPlan)
                    setRun(run)
                    self.watchConflict(run, fixture: fixture)
                } else {
                    execute(run) {
                        try await fixture.resolveDemoConflict()
                        return .finished
                    }
                }
            case .checkRebase:
                guard let run = state.run, run.id == command.runID, run.phase == .conflict,
                      run.conflictHandoff?.agent != nil, let fixture else { return }
                self.watchConflict(run, fixture: fixture)
            case .confirmPush:
                guard let run = state.run, run.id == command.runID, run.phase == .push, let fixture,
                      let confirmation = run.pushConfirmation, command.confirmationID == confirmation.id,
                      command.oldSHA == confirmation.oldSHA, command.newSHA == confirmation.newSHA else { return }
                let review = MacroPreviewFixture.PushReview(oldSHA: confirmation.oldSHA, newSHA: confirmation.newSHA)
                try self.saveCheckpoint(run, review: review, stage: .sendingPush)
                execute(run) {
                    try await fixture.push(review)
                    return .pushed
                }
            case .resume:
                guard let run = state.run, run.id == command.runID, run.phase == .interrupted,
                      let saved = self.checkpoint, let fixture else { return }
                if let request = saved.jenkinsRequest, saved.stage == .submittingJenkins {
                    guard let driver = self.bootstrapDriver else { return }
                    execute(run) { .jenkinsAccepted(try driver.reconcileJenkins(request), request) }
                } else if let attempt = saved.bootstrap, saved.stage == .bootstrap {
                    self.waitForBootstrap(run, attempt: attempt, admit: false)
                } else if saved.stage == .afterPush {
                    self.advance()
                } else if let previous = saved.review {
                    execute(run) {
                        let review = try await fixture.reconcilePush(previous, wasSent: saved.stage == .sendingPush)
                        guard let review else { return .pushed }
                        return .push(review, remoteChanged: review.oldSHA != previous.oldSHA)
                    }
                }
            case .cancel:
                guard var run = state.run, run.id == command.runID, run.phase.active else { return }
                let taskID = self.checkpoint?.bootstrap?.taskID
                try self.clearCheckpoint()
                if let taskID { self.bootstrapDriver?.cancel(taskID) }
                worker?.cancel()
                conflictWatcher?.cancel()
                run.pushConfirmation = nil
                run.phase = .cancelled
                setRun(run)
            }
        } catch MacroLauncherError.limit {
            state.message = "Можно закрепить до \(MacroLauncherPins.limit) макросов. Освободите место в настройке плитки."
        } catch MacroLauncherError.conflict {
            state.pins = (try? storage.load(for: scope)) ?? state.pins
            state.message = "Данные изменились. Проверьте текущий вариант."
        } catch {
            state.message = "Не удалось сохранить состояние макроса. " + error.localizedDescription
        }
    }

    func awaitsBootstrap(_ taskID: UUID, runID: UUID, project: ProjectContext, execution: ProfileExecution) -> Bool {
        guard state.run?.id == runID, state.run?.phase == .working, let attempt = checkpoint?.bootstrap else { return false }
        return attempt.taskID == taskID && attempt.project == project && attempt.execution == execution
    }

    // MARK: - Recovery checkpoint

    private static func checkpointURL(in directory: URL) -> URL {
        directory.appendingPathComponent("pending.json")
    }

    /// Generated checkouts need a path old profile scripts can pass through a shell. Keep checkpoints in Application Support.
    static func localRunsDirectory() -> URL {
        let manager = FileManager.default
        let caches = manager.urls(for: .cachesDirectory, in: .userDomainMask).first
        let parent = caches.flatMap { url in
            url.resolvingSymlinksInPath().path.contains(where: \.isWhitespace) ? nil : url
        } ?? manager.temporaryDirectory
        return parent.appendingPathComponent("local.vmaslov.Mimic/MacroRuns", isDirectory: true)
    }

    private func fixtureRoot(_ id: UUID) -> URL {
        runsDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func discardOldFixtures() {
        let fileManager = FileManager.default
        let entries = (try? fileManager.contentsOfDirectory(at: runsDirectory, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for entry in entries where UUID(uuidString: entry.lastPathComponent) != nil {
            let checkout = entry.appendingPathComponent("checkout")
            if self.bootstrapDriver?.ownsActiveCheckout(checkout) == true || MacroPreviewFixture.hasRebase(at: checkout) { continue }
            try? fileManager.removeItem(at: entry)
        }
    }

    private func saveCheckpoint(_ run: Run, review: MacroPreviewFixture.PushReview? = nil,
                                stage: Checkpoint.Stage, bootstrap: BootstrapAttempt? = nil, plan: BootstrapPlan? = nil, jenkinsRequest: UUID? = nil) throws {
        var run = run
        run.pushConfirmation = nil
        run.failure = nil
        run.phase = stage == .resolvingRebase ? .conflict : .interrupted
        let saved = Checkpoint(run: run, review: review, stage: stage, bootstrap: bootstrap, plan: plan ?? self.bootstrapPlan, jenkinsRequest: jenkinsRequest)
        try JSONEncoder().encode(saved).write(to: Self.checkpointURL(in: directory), options: .atomic)
        checkpoint = saved
    }

    private func clearCheckpoint() throws {
        guard checkpoint != nil else { return }
        do {
            try FileManager.default.removeItem(at: Self.checkpointURL(in: directory))
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // There is no pending run left on disk.
        }
        checkpoint = nil
    }

    private func interrupt(_ saved: Checkpoint, reason: String? = nil) {
        var run = saved.run
        run.phase = saved.stage == .resolvingRebase ? .conflict : .interrupted
        run.pushConfirmation = nil
        run.failure = reason
        if let request = saved.jenkinsRequest, let url = try? bootstrapDriver?.reconcileJenkins(request) {
            run.acceptedURL = url
            run.jenkinsRequestID = request
        }
        setRun(run)
    }

    // MARK: - Fixture execution

    private enum Outcome {
        case ready, conflict(ConflictHandoff?), bootstrap(BootstrapAttempt), push(MacroPreviewFixture.PushReview, remoteChanged: Bool), pushed, finished, jenkinsAccepted(URL, UUID)
    }

    private func advance() {
        guard let run = state.run, let fixture else { return }
        let node = run.nodes[run.step]
        let plan = run.answers[node.id.uuidString] ?? node.value
        let bootstrapPlan = self.bootstrapPlan
        if node.step == .jenkins, run.live == true {
            guard let bootstrapPlan, let driver = self.bootstrapDriver,
                  let execution = bootstrapPlan.jenkins?[node.id.uuidString] else {
                var failed = run
                failed.phase = .failed
                failed.failure = "Задание Jenkins из профиля недоступно."
                setRun(failed)
                return
            }
            let request = UUID()
            execute(run) {
                try self.saveCheckpoint(run, stage: .submittingJenkins, jenkinsRequest: request)
                return .jenkinsAccepted(try await driver.submitJenkins(bootstrapPlan.source, execution, request, fixture), request)
            }
            return
        }
        execute(run) {
            switch node.step {
            case .rebase:
                switch try await fixture.rebase() {
                case .completed: return .finished
                case .demoConflict: return .conflict(nil)
                case .conflict(let baseSHA): return .conflict(.init(baseSHA: baseSHA, checkout: run.checkout))
                }
            case .bootstrap:
                if let bootstrapPlan, let execution = bootstrapPlan.execution {
                    let project = try await fixture.bootstrapProject(source: bootstrapPlan.source)
                    return .bootstrap(.init(taskID: UUID(), project: project, execution: execution))
                }
                if run.live == true { throw MacroBootstrapFailure.unavailable }
                try await fixture.bootstrap()
                return .finished
            case .push:
                return .push(try await fixture.reviewPush(), remoteChanged: false)
            case .jenkins:
                try await fixture.jenkins(plan: plan, step: run.step)
                return .finished
            }
        }
    }

    /// Only the current run may publish a result or schedule the next step after an async Git operation.
    private func execute(_ run: Run, operation: @escaping () async throws -> Outcome) {
        var working = run
        working.phase = .working
        working.pushConfirmation = nil
        working.failure = nil
        setRun(working)
        worker = Task { [weak self] in
            do {
                let result: Outcome
                do {
                    result = try await operation()
                } catch MacroPreviewFixture.Failure.remoteChanged(let review) {
                    result = .push(review, remoteChanged: true)
                }
                guard let self, self.isCurrent(run) else { return }
                switch result {
                case .ready: self.advance()
                case .conflict(let handoff):
                    var paused = run
                    paused.phase = .conflict
                    paused.conflictHandoff = handoff
                    if handoff != nil {
                        try self.saveCheckpoint(paused, stage: .resolvingRebase, plan: self.bootstrapPlan)
                    }
                    self.setRun(paused)
                case .bootstrap(let attempt):
                    try self.saveCheckpoint(run, stage: .bootstrap, bootstrap: attempt)
                    self.waitForBootstrap(run, attempt: attempt, admit: true)
                case .push(let review, let remoteChanged):
                    try self.pauseForPush(run, review: review, remoteChanged: remoteChanged)
                case .pushed: try self.completePush()
                case .finished: try self.finishStep()
                case .jenkinsAccepted(let url, let request):
                    try self.finishStep(jenkins: (url, request))
                }
            } catch {
                guard let self, self.isCurrent(run) else { return }
                if let saved = self.checkpoint {
                    self.interrupt(saved, reason: error.localizedDescription)
                    return
                }
                var failed = run
                failed.failure = error.localizedDescription
                failed.phase = .failed
                self.setRun(failed)
            }
        }
    }

    /// Poll only after selection or an explicit recheck of a restored pause. A stale observer cannot advance a run.
    private func watchConflict(_ run: Run, fixture: MacroPreviewFixture) {
        guard let handoff = run.conflictHandoff else { return }
        conflictWatcher?.cancel()
        state.run?.failure = nil
        conflictWatcher = Task { [weak self] in
            do {
                while !(try await fixture.checkConflictResolution(baseSHA: handoff.baseSHA)) {
                    try await Task.sleep(for: .seconds(2))
                }
                guard !Task.isCancelled, let self, self.state.run?.id == run.id, self.state.run?.phase == .conflict else { return }
                try self.finishStep()
            } catch {
                guard !Task.isCancelled, let self, self.state.run?.id == run.id, self.state.run?.phase == .conflict else { return }
                self.state.run?.failure = "Git не подтвердил rebase. Проверьте ветку, базовый SHA и чистоту checkout."
            }
        }
    }

    private func waitForBootstrap(_ run: Run, attempt: BootstrapAttempt, admit: Bool) {
        let driver = self.bootstrapDriver
        let fixture = self.fixture
        execute(run) {
            guard let driver, let fixture else { throw MacroBootstrapFailure.unavailable }
            try await driver.wait(attempt, run.id, admit)
            guard try await fixture.bootstrapProject(source: attempt.project) == attempt.project else {
                throw MacroPreviewFixture.Failure.localChanged
            }
            return .finished
        }
    }

    private func pauseForPush(_ run: Run, review: MacroPreviewFixture.PushReview, remoteChanged: Bool) throws {
        try self.saveCheckpoint(run, review: review, stage: .awaitingPush)
        var paused = run
        paused.pushConfirmation = PushConfirmation(oldSHA: review.oldSHA, newSHA: review.newSHA, remoteChanged: remoteChanged, remote: self.bootstrapPlan?.remote)
        paused.phase = .push
        paused.failure = nil
        setRun(paused)
    }

    private func isCurrent(_ run: Run) -> Bool {
        !Task.isCancelled && state.run?.id == run.id && state.run?.step == run.step && state.run?.phase == .working
    }

    private func completePush() throws {
        guard var run = state.run, let review = checkpoint?.review else { return }
        if run.live == true || run.nodes[run.step].step != .jenkins {
            let next = run.step + 1
            guard run.nodes.indices.contains(next), run.nodes[next].step == .jenkins else {
                try self.finishStep()
                return
            }
            run.step = next
        }
        // Persist the next step before the Jenkins stub can accept the run.
        try self.saveCheckpoint(run, review: review, stage: .afterPush)
        setRun(run)
        self.advance()
    }

    private static func profileExamples() -> [Entry] {
        let templates: [(String, String, [Step])] = [
            (profileMacroID, "Подготовить ветку и отправить АТ в Jenkins", [.rebase, .bootstrap, .push, .jenkins]),
            ("preview-2", "Отправить АТ в Jenkins", [.jenkins]),
            ("preview-3", "Rebase → Bootstrap iOS", [.rebase, .bootstrap]),
            ("preview-4", "Bootstrap iOS", [.bootstrap])
        ]
        let appearances = examples().prefix(templates.count).map(\.appearance)
        return zip(templates, appearances).map { template, appearance in
            let (id, title, steps) = template
            let nodes = steps.map { Node(step: $0, value: $0 == .jenkins ? UITestPlan.smoke.rawValue : $0.detail, askAtLaunch: $0 == .jenkins) }
            return Entry(id: id, revision: 2, title: title, author: "Mimic", editable: false,
                         appearance: appearance, nodes: nodes, stars: 0, weekly: 0)
        }
    }

    private func finishStep(jenkins: (url: URL, request: UUID)? = nil) throws {
        guard var run = state.run else { return }
        if let jenkins {
            run.acceptedURL = jenkins.url
            run.jenkinsRequestID = jenkins.request
        } else if run.nodes[run.step].step == .jenkins, run.live != true {
            run.acceptedURL = MacroPreviewFixture.simulatedJenkinsURL
        }
        // The next durable step takes over the checkpoint after a verified rebase or Bootstrap.
        let stage = self.checkpoint?.stage
        let next = run.nodes.dropFirst(run.step + 1).first?.step
        run.conflictHandoff = nil
        if next == nil {
            run.phase = run.nodes[run.step].step == .jenkins ? .accepted : .completed
            setRun(run)
            try clearCheckpoint()
        } else {
            if !(stage == .bootstrap && next == .push) && !(stage == .resolvingRebase && next == .bootstrap) {
                try clearCheckpoint()
            }
            run.step += 1
            run.phase = .working
            setRun(run)
            advance()
        }
    }

    private static func examples() -> [Entry] {
        let titles = [
            "Подготовить ветку, восстановить ресурсы и отправить UI Smoke в Jenkins", "Повторить UI Smoke в CI",
            "Подготовить ветку для ревью", "Восстановить ресурсы iOS", "Сгенерировать проект",
            "Подготовить зависимости", "Проверить изменения", "Обновить локализацию", "Подготовить релиз", "Прогнать набор локализации",
            "Обновить тестовые данные", "Собрать ресурсы", "Проверить тестовый стенд", "Настроить рабочее окружение", "Обновить инструменты",
            "Подготовить iOS Smoke", "Проверить конфигурацию", "Восстановить кеш сборки", "Обновить документацию", "Подготовить демо"
        ]
        let emojis = ["🚀", "🧪", "🔀", "🧰", "🛠️", "📦", "🔍", "📝", "🧑🏽‍💻", "🇰🇿",
                      "📋", "🎨", "📡", "⚙️", "🔧", "📱", "🔎", "♻️", "📚", "🎬"]
        let tones = MacroLauncherAppearance.Tone.allCases
        let actions: [[Step]] = [[.rebase, .bootstrap, .push, .jenkins], [.jenkins], [.rebase, .bootstrap], [.bootstrap], [.bootstrap]]
        return titles.enumerated().map { index, title in
            let steps = actions.indices.contains(index) ? actions[index] : [.bootstrap]
            let nodes = steps.map { Node(step: $0, value: $0 == .jenkins ? "UI Smoke" : $0.detail, askAtLaunch: $0 == .jenkins) }
            let appearance = (try? MacroLauncherAppearance(emoji: emojis[index], tone: tones[index % tones.count])) ?? .standard
            return Entry(id: "preview-" + String(index + 1), revision: 1, title: title, author: index == 4 ? Self.user : ["Анна", "Илья", "Елена"][index % 3],
                         editable: index == 4, appearance: appearance, nodes: nodes, stars: max(0, 24 - index * 5), weekly: max(0, 8 - index * 2))
        }
    }
}
