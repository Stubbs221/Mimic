//
//  MacroPreviewModel.swift
//  Mimic
//
//  Created by Василий Маслов on 15.11.2026.
import Combine
import CryptoKit
import Foundation
import MimicCore

enum MacroBootstrapFailure: LocalizedError {
    case unavailable, checkout, admission, unknownResult, unknownJenkins, rejectedJenkins, failed(TaskStatus)
    case invalidProfileAction

    var errorDescription: String? {
        switch self {
        case .unavailable: "Импортируйте доверенный профиль с действием Bootstrap для iOS."
        case .invalidProfileAction: "Проверьте доступность и параметры действия в текущем профиле."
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

extension BuildParameters {
    /// Macro inputs are a fixed CLI build for iOS, with no test or run intent.
    func isMacroIOSBuild(from profile: MimicProfile) -> Bool {
        guard let preset = profile.macroIOSBuild else { return false }
        return operation == .build && backend == .cli && intent == nil && platform == .ios
            && scheme == preset.scheme && configuration == preset.configuration && (try? validate()) != nil
    }
}

/// Coordinates the opt-in catalogue and its isolated Git runs.
@MainActor
final class MacroPreviewModel: ObservableObject {
    typealias Step = ProfileMacroTemplate.Step.Kind

    struct Node: Codable, Equatable, Identifiable, Sendable {
        var id = UUID()
        var step: Step
        var value = ""
        var askAtLaunch = false
        var x: Double = 0
        var y: Double = 0
        var rebaseBase: String?
        var actionID: String?
        var actionParameters: [String: String]?
        var actionTitle: String?
        var settings: MacroStepSettings?

        var title: String { actionTitle ?? step.title }
        var base: String { rebaseBase ?? ProfileMacroTemplate.defaultRebaseBase }
        var detail: String { step == .rebase ? base : step.detail }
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
        /// Missing on editions whose editor displayed Y offsets within a fixed height.
        var canvasLayoutVersion: Int?
        var templateProfileRevision: String?

        var isProfileTemplate: Bool { id.hasPrefix("profile:") }
        var canEditInPlace: Bool { editable || isProfileTemplate }

        func editingCopy() -> Self {
            var copy = self
            copy.id = UUID().uuidString
            copy.revision = 0
            copy.templateProfileRevision = nil
            return copy
        }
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
        var buildIssue: BuildIssue?
        var restoringResource: String?
        var live: Bool? = nil
        var acceptedURL: URL? = nil
        var jenkinsRequestID: UUID? = nil
        var startedAt: Double? = nil
        var diagnosticsStage: String? = nil
        var diagnosticsTaskID: UUID? = nil
        var stepResults: [Int: StepResult]? = nil
        var stopsAfterReconciliation: Bool? = nil
        var canCancel: Bool { phase.active && stopsAfterReconciliation != true }
        var jenkinsURL: URL? { acceptedURL ?? (phase == .accepted && live != true ? MacroPreviewFixture.simulatedJenkinsURL : nil) }
        var completedStages: Int {
            if phase == .accepted || phase == .completed { return nodes.count }
            let verified = stepResults?[step]?.remoteOutcome == .completed ? 1 : 0
            return min(max(0, step + verified), nodes.count)
        }
        var actionTitle: String {
            switch phase {
            case .push: "Подтвердить push"
            case .conflict: "Конфликт rebase"
            case .interrupted: stopsAfterReconciliation == true ? "Сверить отправку" : buildIssue?.short ?? "Продолжить"
            case .working: diagnosticsStage ?? restoringResource ?? (nodes.indices.contains(step) ? nodes[step].title : "Ход запуска")
            default: "Результат"
            }
        }
        /// Short tooltip copy keeps the current action readable in the compact launcher.
        var stageHelp: String {
            switch phase {
            case .working: diagnosticsTaskID != nil || !nodes.indices.contains(step) ? actionTitle : actionTitle + " · \(step + 1)/\(nodes.count)"
            case .conflict: "Разрешить конфликт rebase"
            case .push: "Подтвердить push"
            case .interrupted: stopsAfterReconciliation == true ? "Оставшиеся шаги отменены. Сверьте отправку." : buildIssue?.short ?? "Продолжить макрос"
            default: actionTitle
            }
        }
        var checkoutBlocker: String? {
            phase.active ? "Checkout занят макросом «\(title)». \(stageHelp)." : nil
        }
        var message: String {
            switch phase {
            case .working: stageHelp
            case .conflict: "Конфликт rebase"
            case .push:
                pushConfirmation?.remoteChanged == true
                    ? "Удалённая ветка изменилась. Сверьте SHA и подтвердите push заново."
                    : "Требуется подтверждение push"
            case .interrupted: buildIssue?.cause ?? failure ?? "Макрос прерван. Его можно продолжить."
            case .accepted: "Jenkins принял запуск"
            case .completed: "Выполнено"
            case .failed: failure ?? "Запуск остановлен"
            case .cancelled: "Отменено"
            }
        }
        enum CodingKeys: String, CodingKey {
            case id, macroID, title, revision, nodes, answers, checkout, branch, step, phase, conflictHandoff, pushConfirmation, failure, buildIssue, restoringResource, live, acceptedURL, jenkinsRequestID, startedAt, diagnosticsStage, diagnosticsTaskID, stepResults, stopsAfterReconciliation
        }
    }

    struct StepResult: Codable, Equatable {
        var sha: String?
        var previousSHA: String?
        var jenkinsURL: URL?
        var jenkinsRequestID: UUID?
        var message: String?
        var builds: [BuildStepResult]?
        var buildIssue: BuildIssue?
        var resourceRecoveries: [ResourceRecoveryResult]?
        var profileActions: [ProfileActionResult]?
        var remoteOutcome: StepStatus?
        var extended: [SavedMacroStepResult]?
    }

    struct ProfileActionResult: Codable, Equatable, Identifiable {
        enum Status: String, Codable { case succeeded, failed, unknown }
        let id: UUID
        let status: Status
        let message: String
        var diagnosticsArtifacts: [MacroReleaseDiagnostics.Artifact]? = nil
        var reviewOutcome: MacroReleaseDiagnostics.ReviewOutcome? = nil
        var agentReviewFailed: Bool? = nil

        var reviewTitle: String? {
            switch agentReviewFailed {
            case true?: "ИИ-ревью не завершено"
            case false?: "ИИ-ревью готово"
            case nil: reviewOutcome?.title
            }
        }
    }

    struct ResourceRecoveryResult: Codable, Equatable, Identifiable {
        enum Status: String, Codable { case restored, failed, unknown }
        let id: UUID
        let resourceID: String
        let name: String
        let status: Status
        let message: String
    }

    /// A bounded explanation suitable for the tile, paused run and durable history.
    struct BuildIssue: Codable, Equatable {
        enum Outcome: String, Codable {
            case notStarted, failed, resultUnavailable

            var title: String {
                switch self {
                case .notStarted: "Сборка не началась"
                case .failed: "Сборка завершилась с ошибкой"
                case .resultUnavailable: "Результат сборки недоступен"
                }
            }
        }

        let outcome: Outcome
        let short: String
        let cause: String
        let nextStep: String
        var resourceID: String? = nil
        var resourceName: String? = nil

        static func resourceName(_ title: String) -> String {
            String(title.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(64))
        }

        /// Older checkpoints recorded the resource in the explanation alone. Resolve it against the pinned profile.
        func withResource(from profile: ProfileSnapshot?) -> Self {
            guard outcome == .notStarted, resourceID == nil, let requirements = profile?.profile.buildResources else { return self }
            let matches = requirements.filter { resource in
                let name = Self.resourceName(resource.title)
                return resource.platform == .ios && !name.isEmpty
                    && (cause == "В копии макроса нет обязательных ресурсов: \(name)."
                        || cause == "Версия ресурсов \(name) не подходит."
                        || cause.hasPrefix("Версия ресурсов \(name) не подходит. Нужна версия "))
            }
            guard matches.count == 1, let resource = matches.first else { return self }
            var issue = self
            issue.resourceID = resource.id
            issue.resourceName = Self.resourceName(resource.title)
            return issue
        }

        static func beforeStart(_ code: String, resource: BuildResourceCheck? = nil) -> Self {
            switch code {
            case "resourcesRequired":
                let name = resource.map { resourceName($0.title) } ?? ""
                let label = name.isEmpty ? "ресурсы проекта" : name
                let shortName = String(label.prefix(24))
                let recoverableID = resource?.canRecover == true && !name.isEmpty ? resource?.id : nil
                switch resource?.status {
                case .missing:
                    return .init(outcome: .notStarted, short: "Нет " + shortName, cause: "В копии макроса нет обязательных ресурсов: \(label).",
                                 nextStep: "Восстановите ресурсы в копии макроса. Mimic сверит их и повторит сборку.",
                                 resourceID: recoverableID, resourceName: name)
                case .stale:
                    let version = resource?.expectedVersion.map { " Нужна версия \($0)." } ?? ""
                    return .init(outcome: .notStarted, short: "Устарели ресурсы", cause: "Версия ресурсов \(label) не подходит." + version,
                                 nextStep: "Восстановите нужную версию в копии макроса. Mimic сверит её и повторит сборку.",
                                 resourceID: recoverableID, resourceName: name)
                case .modified:
                    return .init(outcome: .notStarted, short: "Ресурсы изменены", cause: "В ресурсах \(label) есть локальные изменения.",
                                 nextStep: "Проверьте изменения в копии макроса перед восстановлением ресурсов.")
                default:
                    return .init(outcome: .notStarted, short: "Проверьте ресурсы", cause: "Mimic не смог подтвердить готовность ресурсов: \(label).",
                                 nextStep: "Проверьте ресурсы в копии макроса и повторите сборку.")
                }
            case "preparationRequired":
                return .init(outcome: .notStarted, short: "Нужна подготовка", cause: "Mimic не подтвердил подготовку проекта.",
                             nextStep: "Проверьте требования Bootstrap в доверенном профиле и подготовку копии макроса.")
            case "configuration", "catalogue", "catalogueResponse", "catalogueProcess", "catalogueTimeout":
                return .init(outcome: .notStarted, short: "Проверьте Xcode", cause: "Xcode не подтвердил параметры сборки для копии макроса.",
                             nextStep: "Проверьте схему, конфигурацию и доступность симулятора iOS, затем повторите сборку.")
            case "context", "sourceChanged", "sourceUnavailable":
                return .init(outcome: .notStarted, short: "Проверьте checkout", cause: "Mimic не подтвердил сохранённый checkout, SHA или выбранный Xcode.",
                             nextStep: "Проверьте checkout и Xcode. Если исходники изменились, запустите новый прогон.")
            default:
                return .init(outcome: .notStarted, short: "Сборка не началась", cause: "Mimic не смог подготовить или запустить сборку.",
                             nextStep: "Проверьте подготовку проекта и выбранный Xcode, затем повторите сборку.")
            }
        }

        static func compilerExit(_ code: Int?, signal: Int?) -> Self {
            let cause: String
            if let signal, signal > 0 { cause = "Процесс Xcode завершился по сигналу \(signal)." }
            else if let code, code > 0 { cause = "Xcode вернул код выхода \(code)." }
            else { cause = "Mimic не смог сохранить итоговый результат сборки." }
            return .init(outcome: code == 0 ? .resultUnavailable : .failed,
                         short: code == 0 ? "Нет результата сборки" : "Ошибка Xcode", cause: cause,
                         nextStep: "Откройте сборку в Mimic и проверьте вывод Xcode. После изменения исходников запустите новый прогон.")
        }
    }

    struct BuildStepResult: Codable, Equatable, Identifiable {
        let id: UUID
        let status: BuildStatus
        let exitCode: Int?
        var message: String? = nil
        var issue: BuildIssue? = nil
        var canRetry: Bool { status == .failed || status == .cancelled || status == .interrupted }
        var canOpenBuild: Bool { exitCode != nil || issue?.outcome == .failed || issue?.outcome == .resultUnavailable }

        var title: String {
            if let issue { return issue.outcome.title }
            switch status {
            case .succeeded: return "Сборка прошла"
            case .failed: return exitCode.map { $0 > 0 } == true ? BuildIssue.Outcome.failed.title : "Ошибка сборки"
            case .cancelled: return "Отменено"
            case .interrupted: return "Прервано"
            case .unknown: return "Исход неизвестен"
            default: return "В работе"
            }
        }
    }

    enum StepStatus: String, Codable {
        case pending, working, completed, conflict, push, interrupted, unknown, failed, cancelled

        var title: String {
            switch self {
            case .pending: "Ожидает"
            case .working: "В работе"
            case .completed: "Выполнено"
            case .conflict: "Конфликт rebase"
            case .push: "Ожидает подтверждения"
            case .interrupted: "Прервано"
            case .unknown: "Исход неизвестен"
            case .failed: "Ошибка"
            case .cancelled: "Отменено"
            }
        }

        init(_ phase: Phase) {
            switch phase {
            case .working: self = .working
            case .conflict: self = .conflict
            case .push: self = .push
            case .interrupted: self = .interrupted
            case .accepted, .completed: self = .completed
            case .failed: self = .failed
            case .cancelled: self = .cancelled
            }
        }
    }

    struct StepDetail: Codable, Equatable, Identifiable {
        let id: UUID
        let step: Step
        var status: StepStatus
        var result: StepResult?
        var actionTitle: String?
    }

    enum RecoveryAction: String, Encodable {
        case continueRun, checkPush, checkJenkins, checkBuild, retryBuild, restoreBuildResource, checkBuildResource
        case checkProfileAction, retryProfileAction, retryAgentReview
        case checkSavedStep, retrySavedStep

        func title(for run: Run) -> String {
            switch self {
            case .continueRun: "Продолжить"
            case .checkPush: "Сверить SHA"
            case .checkJenkins: "Проверить запрос Jenkins"
            case .checkBuild: "Проверить сборку"
            case .retryBuild: "Повторить сборку"
            case .restoreBuildResource: "Восстановить " + (run.buildIssue?.resourceName ?? "ресурсы")
            case .checkBuildResource: "Проверить восстановление"
            case .checkProfileAction: "Проверить действие"
            case .retryProfileAction: "Повторить действие"
            case .retryAgentReview: "Повторить ИИ-ревью"
            case .checkSavedStep: text("macro.saved.check")
            case .retrySavedStep: text("macro.saved.retry")
            }
        }
    }

    /// Records the pinned sequence and verified results without retaining paths, inputs or diagnostic output.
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
        let revision: Int?
        var steps: [StepDetail]?
        let checkoutKey: String?

        init(run: Run, pendingPush: StepResult?, recovery: RecoveryAction?, checkoutKey: String?) {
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
            revision = run.revision
            self.checkoutKey = checkoutKey
            steps = run.nodes.enumerated().map { index, node in
                let status: StepStatus
                if let remoteOutcome = run.stepResults?[index]?.remoteOutcome { status = remoteOutcome }
                else if index < run.completedStages { status = .completed }
                else if index > run.step, run.stopsAfterReconciliation == true { status = .cancelled }
                else if index > run.step { status = .pending }
                else if node.step == .buildIOS, let build = run.stepResults?[index]?.builds?.last,
                        recovery == .retryBuild || recovery == .restoreBuildResource {
                    status = build.status == .failed ? .failed : build.status == .cancelled ? .cancelled : .interrupted
                } else if recovery == .retrySavedStep {
                    let result = run.stepResults?[index]?.extended?.last
                    if result?.activityStatus == .interrupted { status = .interrupted }
                    else { status = result?.status == .cancelled ? .cancelled : .failed }
                } else if recovery == .retryProfileAction || recovery == .retryAgentReview { status = .failed }
                else if [.checkJenkins, .checkBuild, .checkBuildResource, .checkProfileAction, .checkSavedStep].contains(recovery) { status = .unknown }
                else { status = StepStatus(run.phase) }
                let result = run.stepResults?[index] ?? (index == run.step ? pendingPush : nil)
                return StepDetail(id: node.id, step: node.step, status: status, result: result, actionTitle: node.actionTitle)
            }
        }
    }

    struct Snapshot: Encodable {
        var entries: [Entry]
        var pins: MacroLauncherPins
        var run: Run?
        var message: String?
        var history: [HistoryItem] = []
        var historyNotice: String?
        var alwaysOnMacroIDs: [String] = []
        var recoveryAction: RecoveryAction?
        var profileActionAttemptID: UUID?
        var checkoutBlocker: String?
        var profileBootstrap = false
        var live = false
        var recoveryOnly = false
        var jenkinsJob: String?
        var iosBuildPreset: ProfileMacroIOSBuild?
        var diagnosticsActionIDs: [String] = []
        var reviewCheckActionIDs: [String] = []
        var agentReviewActionIDs: [String] = []
        var diagnosticsReview: DiagnosticsReview?
        let checkout = "Новый временный репозиторий"
        let branch = MacroPreviewFixture.branch
        let colors = Dictionary(uniqueKeysWithValues: MacroLauncherAppearance.Tone.allCases.map {
            ($0.rawValue, String(format: "#%06x", $0.previewRGB))
        })

        enum CodingKeys: String, CodingKey {
            case entries, pins, run, message, history, historyNotice, alwaysOnMacroIDs, recoveryAction, profileActionAttemptID, checkoutBlocker, profileBootstrap, live, recoveryOnly, jenkinsJob, iosBuildPreset, diagnosticsActionIDs, reviewCheckActionIDs, agentReviewActionIDs, diagnosticsReview, checkout, branch, colors
        }

        // Summaries follow the configured workflow, including copies with a different title.
        func catalogueDescription(for entry: Entry) -> String? {
            let actions = Set(entry.nodes.compactMap(\.actionID))
            if !actions.isDisjoint(with: agentReviewActionIDs) { return text("macro.catalogue.agentReview") }
            if !actions.isDisjoint(with: reviewCheckActionIDs) { return text("macro.catalogue.reviewChecks") }
            if !actions.isDisjoint(with: diagnosticsActionIDs) { return text("macro.catalogue.releaseDiagnostics") }

            switch entry.nodes.map(\.step) {
            case [.rebase, .bootstrap, .push, .jenkins]:
                if let launch = entry.nodes.last, !launch.askAtLaunch, launch.value == UITestPlan.functional.rawValue {
                    return text("macro.catalogue.functionalCI")
                }
                return text("macro.catalogue.prepareCI")
            case [.rebase, .bootstrap, .buildIOS]:
                return text("macro.catalogue.buildIOS")
            case [.swiftFormat, .localizationCheck, .mergeRequestSummary]:
                return text("macro.catalogue.reviewReport")
            case [.mergeRequestSummary]:
                return text("macro.catalogue.commitSummary")
            default:
                return nil
            }
        }

        /// Carry the same summaries on both the initial panel snapshot and command replies.
        func panelPayload() throws -> BridgeValue {
            let payload = try BridgeValue.encode(self)
            guard var fields = payload.object else { return payload }
            fields["descriptions"] = .object(entries.reduce(into: [:]) { descriptions, entry in
                if let summary = catalogueDescription(for: entry) { descriptions[entry.id] = .string(summary) }
            })
            return .object(fields)
        }
    }

    struct DiagnosticsReview: Encodable {
        let id: UUID
        let macroID: String
        var tag: String?
        var sha: String?
        var baseSHA: String?
        var ancestor: String?
        var error: String?
        var ready: Bool { sha != nil && (tag != nil || baseSHA != nil) }
    }

    struct Command: Codable {
        enum Operation: String, Codable {
            case pin, unpin, reorder, star, launch, resolve, checkRebase, confirmPush, resume, cancel, alwaysOn, openBuild
            case reviewDiagnostics, openDiagnosticsArtifact, openDiagnosticsLog, copyMacroReport
        }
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
        var alwaysOn: Bool?
        var buildID: UUID?
        var profileActionAttemptID: UUID?
        var diagnosticsConfirmationID: UUID?
        var reviewBase: String?
        var diagnosticsArtifact: MacroReleaseDiagnostics.Artifact?
    }

    struct BootstrapPlan: Codable {
        let source: ProjectContext
        let execution: ProfileExecution?
        /// The selected branch runs in the fixture. Source still owns admission and recovery.
        var selectedBranch: String? = nil
        var branch: String { selectedBranch ?? source.branch }
        var remote: String? = nil
        var jenkins: [String: ProfileExecution]? = nil
        var iosBuildProfile: ProfileSnapshot? = nil
        var actions: [String: ProfileExecution]? = nil
        var stepProfile: ProfileSnapshot? = nil
    }

    /// The queue record and the checkpoint share this identity before the adapter is allowed to start.
    struct BootstrapAttempt: Codable {
        var taskID: UUID
        let project: ProjectContext
        let execution: ProfileExecution
    }

    struct BootstrapDriver {
        let capture: (ProjectContext?, Entry, [String: String], String?) throws -> BootstrapPlan
        let wait: (BootstrapAttempt, UUID, Bool) async throws -> Void
        let cancel: (UUID) -> Void
        let ownsActiveCheckout: (URL) -> Bool
        let submitJenkins: (ProjectContext, ProfileExecution, UUID, MacroPreviewFixture) async throws -> URL
        let reconcileJenkins: (UUID) throws -> URL
        var build: MacroBuildDriver? = nil
        var waitForAction: ((BootstrapAttempt, UUID, Bool) async throws -> ProfileActionResult)? = nil
        var runSavedStep: SavedMacroStepDriver?
    }

    /// The native build ledger is authoritative. A retry gets a new ID but keeps the exact reviewed inputs.
    struct BuildAttempt: Codable {
        var id: UUID
        let project: ProjectContext
        let parameters: BuildParameters
        let sourceRevision: SourceRevision
        var preserveProducts: Bool? = nil
    }

    struct MacroBuildDriver {
        let prepare: (ProjectContext, ProjectContext, ProfileSnapshot) async throws -> BuildAttempt
        let wait: (BuildAttempt, ProfileSnapshot, Bool) async throws -> BuildStepResult
        let recoverResource: (ResourceRecoveryAttempt, BuildAttempt, ProfileSnapshot, UUID, Bool) async throws -> ResourceRecoveryResult
        let cancel: (UUID) -> Void
        var prepareForSimulator: ((ProjectContext, ProjectContext, ProfileSnapshot, MacroStepSettings) async throws -> BuildAttempt)?
    }

    /// The durable intent identifies one native profile task inside the pinned build checkout.
    struct ResourceRecoveryAttempt: Codable {
        let id: UUID
        let resourceID: String

        func requirement(in profile: ProfileSnapshot) -> BuildResourceRequirement? {
            profile.profile.buildResources?.first { $0.id == resourceID && $0.platform == .ios }
        }
    }

    /// The push intent is saved before starting Git. Approvals never survive a restart.
    private struct Checkpoint: Codable {
        enum Stage: String, Codable { case resolvingRebase, bootstrap, profileAction, buildIOS, awaitingPush, sendingPush, afterPush, submittingJenkins, nextStep, savedStep }
        let run: Run
        let review: MacroPreviewFixture.PushReview?
        let stage: Stage
        let bootstrap: BootstrapAttempt?
        let plan: BootstrapPlan?
        var jenkinsRequest: UUID? = nil
        var build: BuildAttempt? = nil
        var resourceRecovery: ResourceRecoveryAttempt? = nil
        var savedStep: SavedMacroStepAttempt? = nil
    }

    /// Definitions and votes belong to the catalogue. Launch parameters and checkouts live in the run checkpoint.
    fileprivate struct Catalog: Codable {
        struct Vote: Codable {
            let firstStarAt: Date
            var starred: Bool
        }

        struct TemplateEdit: Codable, Equatable {
            var edition = UUID()
            let draft: Entry?
        }

        var entries: [Entry]
        var votes: [String: Vote] = [:]
        var templateEdits: [String: TemplateEdit]?

        /// A reset also records an edition, so an old review cannot be reused after a save or reset.
        func effectiveTemplate(_ original: Entry) -> Entry {
            guard let edit = templateEdits?[original.id] else { return original }
            var entry = edit.draft ?? original
            entry.author = original.author
            entry.templateProfileRevision = original.templateProfileRevision
            let digest = SHA256.hash(data: Data("\(original.revision):\(edit.edition)".utf8))
            entry.revision = max(1, digest.prefix(6).reduce(0) { ($0 << 8) | Int($1) })
            return entry
        }

        mutating func setTemplateEdit(_ id: String, draft: Entry?) {
            var edits = templateEdits ?? [:]
            edits[id] = TemplateEdit(draft: draft)
            templateEdits = edits
        }

        func definitions(templates: [Entry]) -> [Entry] {
            templates.map(effectiveTemplate) + entries
        }

        func snapshot(now: Date, templates: [Entry]) -> [Entry] {
            definitions(templates: templates).map { entry in
                guard let vote = votes[entry.id], vote.starred else { return entry }
                var counted = entry
                counted.starred = true
                counted.stars += 1
                if now.timeIntervalSince(vote.firstStarAt) < 7 * 24 * 60 * 60 { counted.weekly += 1 }
                return counted
            }
        }
    }

    struct AgentCatalogue {
        struct Macro {
            let id: String
            let title: String
            let revision: Int
            let steps: [Node]
            var run: HistoryItem?
        }

        let profileID: String
        let recoveryOnly: Bool
        let historyAvailable: Bool
        let activeRunID: UUID?
        let macros: [Macro]
    }

    /// A profile has one catalogue, one set of preferences and one history writer, even when runs overlap.
    @MainActor final class Library {
        fileprivate let directory: URL
        fileprivate let catalogURL: URL
        fileprivate let historyURL: URL
        fileprivate let pilotProfileID: String?
        fileprivate let storage: MacroLauncherPreferences
        fileprivate let scope: MacroLauncherScope
        fileprivate let changes = PassthroughSubject<Void, Never>()
        fileprivate var catalog: Catalog
        fileprivate var history: [HistoryItem] = []
        fileprivate var historyNotice: String?
        fileprivate var historyReadable = true
        fileprivate var admittedRuns: Set<UUID> = []
        fileprivate var profile: ProfileSnapshot?
        fileprivate var templates: [Entry] = []
        private(set) var catalogueMarker = UUID()

        func updateProfile(_ snapshot: ProfileSnapshot) {
            guard profile != snapshot else { return }
            profile = snapshot
            templates = MacroPreviewModel.templateEntries(from: snapshot)
            catalogueMarker = UUID()
            changes.send()
        }

        fileprivate func replaceCatalogue(_ next: Catalog) {
            let definitionsChanged = catalog.entries != next.entries || catalog.templateEdits != next.templateEdits
            catalog = next
            if definitionsChanged { catalogueMarker = UUID() }
            changes.send()
        }

        /// Exact runs are observed only within the bound checkout, even when another run is newer.
        func historyItem(runID: UUID, macroID: String, checkoutPath: String) -> HistoryItem? {
            let key = MacroPreviewModel.checkoutKey(checkoutPath)
            return history.first { $0.id == runID && $0.macroID == macroID && $0.checkoutKey == key }
        }

        /// Catalogue reads use the existing library without initializing or recovering a checkout model.
        func agentCatalogue(checkoutPath: String, preview: MacroPreviewModel?, recoveryOnly: Bool) -> AgentCatalogue? {
            guard let pilotProfileID else { return nil }
            let key = MacroPreviewModel.checkoutKey(checkoutPath)
            let activeRun = preview?.state.run.flatMap { $0.phase.active ? $0 : nil }
            if recoveryOnly && activeRun == nil { return nil }

            var runs: [String: HistoryItem] = [:]
            if !recoveryOnly {
                // History is newest first. Legacy entries without a checkout key cannot be assigned to this chat.
                for item in history where item.checkoutKey == key && runs[item.macroID] == nil {
                    runs[item.macroID] = item
                }
            }
            if let activeRun {
                runs[activeRun.macroID] = HistoryItem(run: activeRun, pendingPush: nil,
                    recovery: preview?.state.recoveryAction, checkoutKey: key)
            }

            var macros: [AgentCatalogue.Macro] = recoveryOnly ? [] : catalog.definitions(templates: templates).map { entry in
                .init(id: entry.id, title: entry.title, revision: entry.revision, steps: entry.nodes, run: runs[entry.id])
            }
            // Recovery and deleted definitions still have the live run's pinned sequence.
            if let activeRun, !macros.contains(where: { $0.id == activeRun.macroID }) {
                macros.append(.init(id: activeRun.macroID, title: activeRun.title, revision: activeRun.revision,
                                    steps: activeRun.nodes, run: runs[activeRun.macroID]))
            }
            return .init(profileID: pilotProfileID, recoveryOnly: recoveryOnly, historyAvailable: historyReadable, activeRunID: activeRun?.id,
                         macros: macros.sorted { $0.id < $1.id })
        }

        init(directory: URL, defaults: UserDefaults, pilotProfileID: String?) throws {
            guard let base = MacroPreviewModel.previewURL else { throw MacroLauncherError.invalidScope }
            self.directory = directory
            self.pilotProfileID = pilotProfileID
            catalogURL = directory.appendingPathComponent("catalog.json")
            historyURL = directory.appendingPathComponent("run-history.json")
            do {
                catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: catalogURL))
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                catalog = Catalog(entries: pilotProfileID == nil ? MacroPreviewModel.examples() : [])
            }
            scope = try MacroLauncherScope(profileID: pilotProfileID.map { "pilot:" + $0 } ?? "macro-preview", gitLabBase: base, userID: 1)
            storage = MacroLauncherPreferences(defaults: defaults)
            var pins = try storage.load(for: scope)
            if pilotProfileID != nil {
                // Early pilot versions also saved the preview-only fifth pin. Keep history and checkpoints
                // by removing only the seeded definitions and their launcher preferences.
                let retiredIDs: Set<String> = [MacroPreviewModel.profileMacroID, "preview-2", "preview-3", "preview-4", "preview-5"]
                catalog.entries.removeAll { retiredIDs.contains($0.id) }
                for id in pins.ids where retiredIDs.contains(id) {
                    pins = try storage.apply(.unpin(id), to: scope, expectedRevision: pins.revision)
                }
                for id in storage.alwaysOnMacroIDs(for: scope).intersection(retiredIDs) {
                    try storage.setAlwaysOn(false, macroID: id, for: scope)
                }
            } else if !defaults.bool(forKey: "initialized") {
                for entry in catalog.entries.prefix(5) where !pins.ids.contains(entry.id) {
                    pins = try storage.apply(.pin(entry.id), to: scope, expectedRevision: pins.revision)
                }
                defaults.set(true, forKey: "initialized")
            }
            do {
                history = try JSONDecoder().decode([HistoryItem].self, from: Data(contentsOf: historyURL))
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                // No runs were recorded before this launch.
            } catch {
                historyReadable = false
                historyNotice = "Не удалось прочитать сохранённую историю."
            }
        }
    }

    static let user = "Василий"
    static let profileMacroID = "preview-1"
    static let previewURL = URL(string: "https://gitlab.example.invalid")
    static let directoryName = "MacroPreview"
    @Published private(set) var state: Snapshot
    var setAlwaysOnWindow: ((String, ProjectContext?, Bool) -> Void)?
    var showBuild: ((UUID) -> Void)?
    var showDiagnosticsOutput: ((UUID, MacroReleaseDiagnostics.Artifact?) -> Void)?
    var copyMacroReport: ((UUID) -> Bool)?
    var cachedTestOptions: ((String) -> [BuildTest])?

    func offersSavedStep(_ kind: Step) -> Bool {
        guard state.live, let profile = library.profile?.profile else { return false }
        if kind.needsIOSPreset, profile.macroIOSBuild == nil { return false }
        if [.swiftFormat, .localizationCheck].contains(kind), profile.macroReviewAdapter == nil { return false }
        if kind.observesCI, profile.services?.gitLabURL == nil { return false }
        return kind.usesSavedSettings
    }
    private var reviewedDiagnostics: MacroReleaseDiagnostics?
    var allowsLaunch: ((ProjectContext?) -> Bool)?
    var allowsExecution: (() -> Bool)?
    /// A cancelled step still owns its Git process until the worker has returned.
    var isExecuting: Bool { executingWorkers > 0 }
    private let library: Library
    var pilotProfileID: String? { library.pilotProfileID }
    private var libraryObservation: AnyCancellable?
    private let checkoutKey: String?
    private var storage: MacroLauncherPreferences { library.storage }
    private var scope: MacroLauncherScope { library.scope }
    private let directory: URL
    private let runsDirectory: URL
    private let bootstrapDriver: BootstrapDriver?
    private var bootstrapPlan: BootstrapPlan?
    private var checkpoint: Checkpoint?
    private var worker: Task<Void, Never>?
    private var executingWorkers = 0
    private var conflictWatcher: Task<Void, Never>?
    private var fixture: MacroPreviewFixture?

    convenience init(directory: URL, runsDirectory: URL? = nil, defaults: UserDefaults? = UserDefaults(suiteName: "local.vmaslov.Mimic.MacroPreview"),
                     pilotProfileID: String? = nil, bootstrapDriver: BootstrapDriver? = nil) throws {
        guard let defaults else { throw MacroLauncherError.invalidScope }
        let library = try Library(directory: directory, defaults: defaults, pilotProfileID: pilotProfileID)
        try self.init(library: library, runsDirectory: runsDirectory, checkoutPath: nil, bootstrapDriver: bootstrapDriver)
    }

    init(library: Library, runsDirectory: URL?, checkoutPath: String?, bootstrapDriver: BootstrapDriver?) throws {
        self.library = library
        let checkoutKey = checkoutPath.map(Self.checkoutKey)
        self.checkoutKey = checkoutKey
        let directory = checkoutKey.map { Self.checkoutDirectory(in: library.directory, key: $0) } ?? library.directory
        self.directory = directory
        let runsRoot = runsDirectory ?? library.directory
        self.runsDirectory = checkoutKey.map { Self.checkoutDirectory(in: runsRoot, key: $0) } ?? runsRoot
        self.bootstrapDriver = bootstrapDriver
        state = Snapshot(entries: library.catalog.snapshot(now: Date(), templates: library.templates), pins: try library.storage.load(for: library.scope),
                         history: library.history, historyNotice: library.historyNotice,
                         alwaysOnMacroIDs: library.storage.alwaysOnMacroIDs(for: library.scope).sorted(),
                         profileBootstrap: bootstrapDriver != nil, live: library.pilotProfileID != nil,
                         diagnosticsActionIDs: Self.diagnosticsActionIDs(in: library.profile),
                         reviewCheckActionIDs: Self.reviewCheckActionIDs(in: library.profile),
                         agentReviewActionIDs: Self.agentReviewActionIDs(in: library.profile))
        libraryObservation = library.changes.sink { [weak self] in self?.refreshLibrarySnapshot() }
        if let checkoutKey { try migrateCheckpoint(for: checkoutKey) }
        do {
            let saved = try JSONDecoder().decode(Checkpoint.self, from: Data(contentsOf: Self.checkpointURL(in: directory)))
            if state.history.contains(where: { $0.id == saved.run.id && !$0.phase.active }) {
                try FileManager.default.removeItem(at: Self.checkpointURL(in: directory))
                restoreHistory(excluding: nil)
                return
            }
            let candidates = [self.fixtureRoot(saved.run.id), runsRoot.appendingPathComponent(saved.run.id.uuidString),
                              library.directory.appendingPathComponent(saved.run.id.uuidString)]
            guard saved.run.nodes.indices.contains(saved.run.step),
                  checkoutKey == nil || saved.plan.map({ Self.checkoutKey($0.source.path) }) == checkoutKey,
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
                      let plan = saved.plan, plan.branch == saved.run.branch else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                bootstrapPlan = plan
            case .bootstrap:
                guard step == .bootstrap, let attempt = saved.bootstrap, attempt.project.path == ProjectContext(path: saved.run.checkout.path).path,
                      attempt.project.branch == saved.run.branch else { throw CocoaError(.fileReadCorruptFile) }
            case .profileAction:
                let node = saved.run.nodes[saved.run.step]
                guard step == .profileAction, let attempt = saved.bootstrap,
                      attempt.project.path == ProjectContext(path: saved.run.checkout.path).path,
                      attempt.project.branch == saved.run.branch,
                      attempt.execution == saved.plan?.actions?[node.id.uuidString] else { throw CocoaError(.fileReadCorruptFile) }
            case .buildIOS:
                guard step == .buildIOS, let attempt = saved.build, let profile = saved.plan?.iosBuildProfile,
                      attempt.project.path == ProjectContext(path: saved.run.checkout.path).path,
                      attempt.project.branch == saved.run.branch,
                      attempt.parameters.isMacroIOSBuild(from: profile.profile) else { throw CocoaError(.fileReadCorruptFile) }
                if let recovery = saved.resourceRecovery {
                    guard recovery.requirement(in: profile) != nil,
                          saved.run.stepResults?[saved.run.step]?.builds?.last?.issue?.withResource(from: profile).resourceID == recovery.resourceID else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                }
            case .awaitingPush, .sendingPush:
                guard [.push, .jenkins].contains(step), saved.review != nil else { throw CocoaError(.fileReadCorruptFile) }
            case .afterPush:
                guard step == .jenkins, saved.review != nil else { throw CocoaError(.fileReadCorruptFile) }
            case .submittingJenkins:
                let node = saved.run.nodes[saved.run.step]
                guard step == .jenkins, saved.jenkinsRequest != nil, saved.plan?.jenkins?[node.id.uuidString] != nil else { throw CocoaError(.fileReadCorruptFile) }
            case .nextStep:
                guard saved.run.step == 0 && ([.jenkins, .buildIOS, .profileAction].contains(step) || step.usesSavedSettings)
                        || saved.run.stepResults?[saved.run.step - 1] != nil else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            case .savedStep:
                guard step.usesSavedSettings, saved.plan?.stepProfile != nil,
                      saved.savedStep?.nodeID == saved.run.nodes[saved.run.step].id else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            }
            bootstrapPlan = saved.plan
            checkpoint = saved
            fixture = MacroPreviewFixture(root: root, branch: saved.run.branch ?? MacroPreviewFixture.branch,
                                          pushedSHA: saved.stage == .afterPush ? saved.review?.newSHA : nil, publishingRemote: saved.plan?.remote)
            library.admittedRuns.insert(saved.run.id)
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

    func hasAdmittedRun(_ id: UUID) -> Bool {
        library.admittedRuns.contains(id) || library.history.contains { $0.id == id }
    }

    func sharesPreferences(with other: MacroPreviewModel) -> Bool { library === other.library }

    // MARK: - Run history

    private func restoreHistory(excluding restoredID: UUID?) {
        var items = library.history
        let hasLegacyCheckpoint = Self.hasCheckpoint(in: library.directory)
        for index in items.indices where items[index].id != restoredID && items[index].phase.active {
            let owner = items[index].checkoutKey
            guard owner == checkoutKey || owner == nil && !hasLegacyCheckpoint else { continue }
            items[index].phase = .interrupted
            if let step = items[index].steps?.firstIndex(where: { $0.status == .working || $0.status == .push || $0.status == .conflict }) {
                items[index].steps?[step].status = .interrupted
            }
        }
        saveHistory(items)
        refreshHistoryLinks()
    }

    func refreshHistoryLinks() {
        guard let driver = bootstrapDriver else { return }
        var items = library.history
        for index in items.indices {
            if let request = items[index].jenkinsRequestID, let url = try? driver.reconcileJenkins(request) {
                items[index].jenkinsURL = url
            }
            if var steps = items[index].steps {
                for step in steps.indices {
                    if let request = steps[step].result?.jenkinsRequestID, let url = try? driver.reconcileJenkins(request) {
                        steps[step].result?.jenkinsURL = url
                    }
                }
                items[index].steps = steps
            }
        }
        saveHistory(items)
    }

    private func setRun(_ run: Run) {
        var items = library.history
        let saved = checkpoint.flatMap { $0.run.id == run.id && $0.run.step == run.step ? $0 : nil }
        let recovery: RecoveryAction?
        if run.phase != .interrupted { recovery = nil }
        else if saved?.stage == .submittingJenkins { recovery = .checkJenkins }
        else if let attempt = saved?.savedStep {
            let last = run.stepResults?[run.step]?.extended?.last
            recovery = last?.id == attempt.id && last?.status.canRetry == true && !run.nodes[run.step].step.observesCI
                ? .retrySavedStep : .checkSavedStep
        }
        else if saved?.stage == .profileAction {
            let last = run.stepResults?[run.step]?.profileActions?.last
            if last?.id == saved?.bootstrap?.taskID, last?.status == .failed {
                recovery = last?.agentReviewFailed == true ? .retryAgentReview : .retryProfileAction
            } else {
                recovery = .checkProfileAction
            }
        }
        else if saved?.resourceRecovery != nil { recovery = .checkBuildResource }
        else if saved?.build != nil, run.buildIssue?.resourceID != nil { recovery = .restoreBuildResource }
        else if let attempt = saved?.build {
            let last = run.stepResults?[run.step]?.builds?.last
            recovery = last?.id == attempt.id && last?.canRetry == true ? .retryBuild : .checkBuild
        }
        else if saved?.stage == .awaitingPush || saved?.stage == .sendingPush { recovery = .checkPush }
        else if saved?.stage == .nextStep, run.buildIssue != nil { recovery = .retryBuild }
        else { recovery = saved == nil ? nil : .continueRun }
        let pendingPush = saved?.review.flatMap { review in
            run.nodes[run.step].step == .push ? StepResult(sha: review.newSHA, previousSHA: review.oldSHA) : nil
        }
        var item = HistoryItem(run: run, pendingPush: pendingPush, recovery: recovery, checkoutKey: checkoutKey)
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
            return perMacro[item.macroID, default: 0] <= 5 || item.phase.active
        }
        if state.message == state.checkoutBlocker, state.message != nil { state.message = nil }
        state.run = run
        state.recoveryAction = recovery
        state.profileActionAttemptID = saved?.stage == .profileAction && run.phase == .interrupted ? saved?.bootstrap?.taskID : nil
        state.checkoutBlocker = run.checkoutBlocker
        saveHistory(items)
    }

    private func saveHistory(_ items: [HistoryItem]) {
        let changed = items != library.history
        let previousNotice = library.historyNotice
        if library.historyReadable, changed || previousNotice != nil {
            do {
                try JSONEncoder().encode(items).write(to: library.historyURL, options: .atomic)
                library.historyNotice = nil
            } catch {
                library.historyNotice = "Не удалось сохранить историю запусков."
            }
        }
        if changed { library.history = items }
        if changed || previousNotice != library.historyNotice { library.changes.send() }
    }

    // MARK: - Catalogue

    func updateJenkinsJob(_ job: String?) {
        if state.jenkinsJob != job { state.jenkinsJob = job }
    }

    func updateIOSBuildPreset(_ preset: ProfileMacroIOSBuild?) {
        if state.iosBuildPreset != preset { state.iosBuildPreset = preset }
    }

    var profileActions: [ActionDefinition] { library.profile?.profile.macroActions ?? [] }

    private static func diagnosticsActionIDs(in profile: ProfileSnapshot?) -> [String] {
        profile?.profile.macroActions.filter(\.isReviewedMacroCheck).map(\.id) ?? []
    }

    private static func reviewCheckActionIDs(in profile: ProfileSnapshot?) -> [String] {
        profile?.profile.macroActions.filter { $0.macroReviewChecks == true }.map(\.id) ?? []
    }

    private static func agentReviewActionIDs(in profile: ProfileSnapshot?) -> [String] {
        profile?.profile.macroActions.filter { $0.macroAgentReview == true }.map(\.id) ?? []
    }

    func hasReleaseDiagnostics(_ entry: Entry) -> Bool {
        hasReviewedCheck(entry) && !hasReviewChecks(entry)
    }

    func hasReviewedCheck(_ entry: Entry) -> Bool {
        entry.nodes.contains { $0.actionID.map(state.diagnosticsActionIDs.contains) == true }
    }

    func hasReviewChecks(_ entry: Entry) -> Bool {
        entry.nodes.contains { $0.actionID.map(state.reviewCheckActionIDs.contains) == true }
    }

    func hasAgentReview(_ entry: Entry) -> Bool {
        entry.nodes.contains { $0.actionID.map(state.agentReviewActionIDs.contains) == true }
    }

    enum PinActivation { case launched, review, unavailable }

    /// All native launchers keep the same one-click and confirmation behavior.
    func activatePin(_ entry: Entry, source: ProjectContext?) -> PinActivation {
        let needsReview = hasReviewedCheck(entry) || entry.nodes.contains { node in
            node.askAtLaunch || node.step == .jenkins || node.step == .buildIOS && state.iosBuildPreset == nil
        }
        if !state.live || needsReview || state.run?.phase.active == true || state.checkoutBlocker != nil { return .review }
        let id = UUID()
        apply(.init(operation: .launch, macroID: entry.id, revision: UInt64(entry.revision), runID: id), source: source)
        if state.run?.id == id { return .launched }
        if entry.nodes.contains(where: { $0.step.usesSavedSettings }) { return .unavailable }
        return state.message == nil ? .unavailable : .review
    }

    func islandNeedsLaunchInput(_ entry: Entry) -> Bool {
        entry.nodes.contains { $0.askAtLaunch || $0.step == .jenkins }
    }

    /// This shortcut keeps the existing push approval in front of every Jenkins submission.
    func canChooseIslandBranch(_ entry: Entry) -> Bool {
        guard state.live, !state.recoveryOnly, let push = entry.nodes.firstIndex(where: { $0.step == .push }),
              let jenkins = entry.nodes.firstIndex(where: { $0.step == .jenkins }), push < jenkins else { return false }
        let supported: Set<Step> = [.rebase, .bootstrap, .push, .jenkins]
        return entry.nodes.allSatisfy { node in
            !node.askAtLaunch && supported.contains(node.step) && (node.step != .jenkins || !node.value.isEmpty)
        }
    }

    /// A direct click on a pin authorizes its saved local steps. Push still pauses at its own step.
    func launchFromIsland(_ entry: Entry, source: ProjectContext, branch: LocalBranch? = nil) -> String? {
        if let blocker = state.checkoutBlocker { return blocker }
        guard state.live, !state.recoveryOnly else { return "Макрос недоступен для выбранного checkout." }
        guard branch != nil ? canChooseIslandBranch(entry) : !islandNeedsLaunchInput(entry) else {
            return "Откройте «Параметры запуска» в контекстном меню макроса."
        }
        let id = UUID()
        apply(.init(operation: .launch, macroID: entry.id, revision: UInt64(entry.revision), runID: id),
              source: source, fromIsland: true, selectedBranch: branch)
        return state.run?.id == id ? nil : state.message ?? "Не удалось запустить макрос."
    }

    func pinDescription(_ entry: Entry) -> String {
        if let summary = state.catalogueDescription(for: entry) { return summary }
        let steps = entry.nodes.prefix(3).map(\.title).joined(separator: " → ")
        let remaining = entry.nodes.count - min(entry.nodes.count, 3)
        return remaining > 0 ? steps + " · +\(remaining)" : steps
    }

    /// Bind confirmation to the exact preview and context, including when the user changes checkout.
    private func reviewDiagnostics(_ entry: Entry, confirmationID: UUID, source: ProjectContext, base: String?) {
        reviewedDiagnostics = nil
        state.diagnosticsReview = DiagnosticsReview(id: confirmationID, macroID: entry.id)
        let reviewChecks = hasReviewChecks(entry)
        let read = Task.detached {
            Result {
                if reviewChecks { return try MacroReleaseDiagnostics.inspectReview(source, base: base ?? ProfileMacroTemplate.defaultRebaseBase) }
                return try MacroReleaseDiagnostics.inspect(source)
            }
        }
        Task { [weak self] in
            let result = await read.value
            guard let self, state.diagnosticsReview?.id == confirmationID, self.entry(entry.id)?.revision == entry.revision else { return }
            switch result {
            case .success(let review):
                reviewedDiagnostics = review
                state.diagnosticsReview?.tag = review.tag
                state.diagnosticsReview?.sha = review.source.commit
                state.diagnosticsReview?.baseSHA = review.reviewBase?.sha
                state.diagnosticsReview?.ancestor = review.reviewBase?.ancestor
            case .failure(let error):
                state.diagnosticsReview?.error = error.localizedDescription
            }
        }
    }

    func updateDiagnosticsStage(attemptID: UUID, stage: String?) {
        guard state.run?.phase == .working, state.run?.diagnosticsTaskID == attemptID,
              state.run?.diagnosticsStage != stage else { return }
        state.run?.diagnosticsStage = stage
    }

    /// Cancellation stops the waiter. The retiring native task can still finish writing its artifacts.
    func attachCancelledDiagnostics(attemptID: UUID, artifacts: [MacroReleaseDiagnostics.Artifact]) {
        guard !artifacts.isEmpty else { return }
        var items = library.history
        guard let runIndex = items.firstIndex(where: { item in
            item.phase == .cancelled && item.steps?.contains { detail in
                detail.result?.profileActions?.contains { $0.id == attemptID && $0.diagnosticsArtifacts != nil } == true
            } == true
        }), let stepIndex = items[runIndex].steps?.firstIndex(where: { detail in
            detail.result?.profileActions?.contains { $0.id == attemptID } == true
        }), let attemptIndex = items[runIndex].steps?[stepIndex].result?.profileActions?.firstIndex(where: { $0.id == attemptID }),
            items[runIndex].steps?[stepIndex].result?.profileActions?[attemptIndex].diagnosticsArtifacts != artifacts else { return }
        items[runIndex].steps?[stepIndex].result?.profileActions?[attemptIndex].diagnosticsArtifacts = artifacts
        saveHistory(items)
    }

    func refreshCatalog() {
        var entries = library.catalog.snapshot(now: Date(), templates: library.templates)
        if state.recoveryOnly { entries = entries.filter { $0.id == state.run?.macroID } }
        if entries != state.entries { state.entries = entries }
    }

    /// Keep the saved run manageable across a profile switch without opening its old catalogue.
    func setRecoveryOnly(_ recoveryOnly: Bool) {
        guard state.recoveryOnly != recoveryOnly else { return }
        state.recoveryOnly = recoveryOnly
        state.message = nil
        refreshLibrarySnapshot()
    }

    private func refreshLibrarySnapshot() {
        refreshCatalog()
        let diagnostics = Self.diagnosticsActionIDs(in: library.profile)
        if diagnostics != state.diagnosticsActionIDs { state.diagnosticsActionIDs = diagnostics }
        let reviewChecks = Self.reviewCheckActionIDs(in: library.profile)
        if reviewChecks != state.reviewCheckActionIDs { state.reviewCheckActionIDs = reviewChecks }
        let agentReview = Self.agentReviewActionIDs(in: library.profile)
        if agentReview != state.agentReviewActionIDs { state.agentReviewActionIDs = agentReview }
        if let pins = try? storage.load(for: scope) {
            let visible = state.recoveryOnly ? pins.retaining(state.run?.macroID ?? "") : pins
            if visible != state.pins { state.pins = visible }
        }
        let alwaysOn = storage.alwaysOnMacroIDs(for: scope).filter { !state.recoveryOnly || $0 == state.run?.macroID }.sorted()
        if alwaysOn != state.alwaysOnMacroIDs { state.alwaysOnMacroIDs = alwaysOn }
        let history = state.recoveryOnly ? library.history.filter { $0.id == state.run?.id } : library.history
        if history != state.history { state.history = history }
        if library.historyNotice != state.historyNotice { state.historyNotice = library.historyNotice }
    }

    private func saveCatalog(_ next: Catalog) throws {
        try FileManager.default.createDirectory(at: library.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(next).write(to: library.catalogURL, options: .atomic)
        library.replaceCatalogue(next)
    }

    /// Revision zero creates an entry. A previously saved draft may only update its own revision.
    @discardableResult func publish(_ draft: Entry) -> Bool {
        guard !state.recoveryOnly else {
            state.message = "Каталог недоступен в режиме восстановления."
            return false
        }
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !draft.nodes.isEmpty else { state.message = "Добавьте название и хотя бы один шаг."; return false }
        guard !draft.nodes.contains(where: { $0.step == .buildIOS }) || state.iosBuildPreset != nil else {
            state.message = "Доверенный профиль не задаёт сборку iOS."
            return false
        }
        guard draft.nodes.filter({ $0.step == .rebase }).allSatisfy({ ProfileMacroTemplate.validRebaseBase($0.base) }) else {
            state.message = "Укажите локальную ссылку для Rebase, например origin/main."
            return false
        }
        var next = draft
        do { try Self.validateSavedSteps(draft.nodes, profile: library.profile?.profile) }
        catch {
            state.message = Self.savedStepFailure(error)
            return false
        }
        for index in next.nodes.indices where next.nodes[index].step == .profileAction {
            guard let id = next.nodes[index].actionID, let action = profileActions.first(where: { $0.id == id }),
                  (try? ProfileValidation.parameters(next.nodes[index].actionParameters ?? [:], action: action)) != nil else {
                state.message = "Проверьте доступность и параметры действия профиля."
                return false
            }
            next.nodes[index].actionTitle = action.title
        }
        next.title = title
        var updated = library.catalog
        if draft.isProfileTemplate {
            guard let original = library.templates.first(where: { $0.id == draft.id }) else {
                state.message = "Исходный шаблон удалён из профиля."
                return false
            }
            guard draft.revision == updated.effectiveTemplate(original).revision else {
                state.message = "Шаблон изменился. Откройте его снова."
                return false
            }
            next.editable = false
            next.stars = original.stars; next.weekly = original.weekly; next.starred = original.starred
            updated.setTemplateEdit(draft.id, draft: next)
        } else if let index = updated.entries.firstIndex(where: { $0.id == draft.id }) {
            let current = updated.entries[index]
            guard draft.revision > 0, current.editable, current.revision == draft.revision else {
                state.message = "Макрос изменился. Откройте его снова."
                return false
            }
            next.revision = current.revision + 1
            next.stars = current.stars; next.weekly = current.weekly; next.starred = current.starred
            updated.entries[index] = next
        } else {
            guard draft.revision == 0 else {
                state.message = "Исходный макрос удалён."
                return false
            }
            next.revision = 1; next.author = Self.user; next.editable = true
            next.stars = 0; next.weekly = 0; next.starred = false
            updated.entries.append(next)
        }
        do {
            try saveCatalog(updated)
            state.message = nil
            return true
        } catch {
            state.message = "Не удалось сохранить каталог макросов."
            return false
        }
    }

    func isTemplateCustomized(_ id: String) -> Bool { library.catalog.templateEdits?[id]?.draft != nil }

    /// Restore the current profile definition under the same macro ID.
    func resetTemplate(_ entry: Entry) {
        guard !state.recoveryOnly, isTemplateCustomized(entry.id) else { return }
        guard let original = library.templates.first(where: { $0.id == entry.id }),
              library.catalog.effectiveTemplate(original).revision == entry.revision else {
            state.message = "Шаблон изменился. Откройте его снова."
            return
        }
        var updated = library.catalog
        updated.setTemplateEdit(entry.id, draft: nil)
        do {
            try saveCatalog(updated)
            state.message = nil
        } catch {
            state.message = "Не удалось сохранить каталог макросов."
        }
    }

    func archive(_ entry: Entry) {
        guard !state.recoveryOnly else { return }
        guard let current = self.entry(entry.id), current.editable, current.revision == entry.revision else {
            state.message = "Макрос изменился. Откройте его снова."; return
        }
        var updated = library.catalog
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
        apply(command, source: source, fromIsland: false)
    }

    private func apply(_ command: Command, source: ProjectContext?, fromIsland: Bool, selectedBranch: LocalBranch? = nil) {
        if [.launch, .resolve, .checkRebase, .confirmPush, .resume].contains(command.operation),
           allowsExecution?() == false {
            state.message = text("mcp.error.updating")
            return
        }
        if state.recoveryOnly {
            guard [.resolve, .checkRebase, .confirmPush, .resume, .cancel, .openBuild, .openDiagnosticsArtifact, .openDiagnosticsLog].contains(command.operation),
                  command.runID == state.run?.id else { return }
        }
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
                try storage.apply(edit, to: scope, expectedRevision: revision)
                library.changes.send()
            case .star:
                guard let starred = command.starred, let id = command.macroID, let entry = entry(id), entry.starred != starred else { return }
                var updated = library.catalog
                updated.votes[id] = .init(firstStarAt: updated.votes[id]?.firstStarAt ?? Date(), starred: starred)
                try saveCatalog(updated)
            case .openBuild:
                guard let id = command.buildID, let runID = command.runID,
                      library.history.first(where: { $0.id == runID })?.steps?.contains(where: { step in
                          step.result?.builds?.contains(where: { $0.id == id }) == true
                      }) == true else { return }
                showBuild?(id)
            case .reviewDiagnostics:
                guard let id = command.macroID, let entry = entry(id), hasReviewedCheck(entry),
                      let confirmationID = command.diagnosticsConfirmationID, let source,
                      allowsLaunch?(source) != false else { return }
                reviewDiagnostics(entry, confirmationID: confirmationID, source: source, base: command.reviewBase)
            case .openDiagnosticsArtifact, .openDiagnosticsLog:
                guard let runID = command.runID, let id = command.profileActionAttemptID else { return }
                let activeAttempt = state.run?.id == runID && state.run?.diagnosticsTaskID == id
                let recordedAttempt = library.history.first(where: { $0.id == runID })?.steps?.contains { step in
                    step.result?.profileActions?.contains { $0.id == id && $0.diagnosticsArtifacts != nil } == true
                } == true
                guard activeAttempt || recordedAttempt,
                      command.operation == .openDiagnosticsLog || command.diagnosticsArtifact != nil else { return }
                showDiagnosticsOutput?(id, command.operation == .openDiagnosticsArtifact ? command.diagnosticsArtifact : nil)
            case .copyMacroReport:
                guard let runID = command.runID, let id = command.profileActionAttemptID,
                      library.history.first(where: { $0.id == runID })?.steps?.contains(where: { step in
                          step.step == .mergeRequestSummary
                            && step.result?.extended?.contains(where: { $0.id == id && $0.artifacts?.contains(.report) == true }) == true
                      }) == true else { return }
                state.message = text(copyMacroReport?(id) == true ? "macro.saved.copied" : "macro.saved.copyUnavailable")
            case .alwaysOn:
                guard let id = command.macroID, entry(id) != nil || state.run?.macroID == id else { return }
                guard let enabled = command.alwaysOn else {
                    // A panel loaded before the toggle was added still sends a one-shot show command.
                    self.setAlwaysOnWindow?(id, source, true)
                    return
                }
                try storage.setAlwaysOn(enabled, macroID: id, for: scope)
                library.changes.send()
                if !enabled {
                    self.setAlwaysOnWindow?(id, source, false)
                } else if state.run?.macroID == id, state.run?.phase.active == true {
                    self.setAlwaysOnWindow?(id, self.bootstrapPlan?.source ?? source, true)
                }
            case .launch:
                guard let id = command.macroID, let entry = entry(id), let runID = command.runID else { return }
                guard self.allowsLaunch?(source) != false else { throw MacroBootstrapFailure.checkout }
                guard !library.admittedRuns.contains(runID), !library.history.contains(where: { $0.id == runID }) else { return }
                if let blocker = state.run?.checkoutBlocker { state.message = blocker; return }
                guard command.revision == UInt64(entry.revision) else { throw MacroLauncherError.conflict }
                let answers = command.answers ?? [:]
                let requested = entry.nodes.filter(\.askAtLaunch).map { $0.id.uuidString }
                guard Set(answers.keys).isSubset(of: Set(requested)),
                      requested.allSatisfy({ answers[$0]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false })
                else { state.message = "Укажите параметры запуска."; return }
                var plan: BootstrapPlan?
                var islandCheck: String?
                do {
                    if state.live || id == Self.profileMacroID && self.bootstrapDriver != nil {
                        guard let driver = self.bootstrapDriver else { throw MacroBootstrapFailure.unavailable }
                        plan = try driver.capture(source, entry, answers, selectedBranch?.name)
                        if let jobs = plan?.jenkins?.values, !jobs.allSatisfy({ $0.action?.remote?.job == state.jenkinsJob }) {
                            throw ProfileError.revision
                        }
                        if let action = plan?.actions?.first(where: { $0.value.action?.isReviewedMacroCheck == true }) {
                            guard entry.nodes.count == 1 else { throw MacroReleaseDiagnostics.Failure.reviewRequired }
                            if fromIsland {
                                islandCheck = action.key
                            } else if state.diagnosticsReview?.macroID == id,
                                      let confirmationID = command.diagnosticsConfirmationID, state.diagnosticsReview?.id == confirmationID,
                                      let review = reviewedDiagnostics, review.source == plan?.source,
                                      review.isReviewCheck == (action.value.action?.macroReviewChecks == true) {
                                plan?.actions?[action.key]?.releaseDiagnostics = review
                                reviewedDiagnostics = nil
                                state.diagnosticsReview = nil
                            } else {
                                throw MacroReleaseDiagnostics.Failure.reviewRequired
                            }
                        }
                    } else { plan = nil }
                } catch {
                    state.message = Self.savedStepFailure(error)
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
                library.admittedRuns.insert(runID)
                self.bootstrapPlan = plan
                let fixture = MacroPreviewFixture(root: self.fixtureRoot(runID), branch: plan?.branch ?? MacroPreviewFixture.branch, publishingRemote: plan?.remote)
                self.fixture = fixture
                let run = Run(id: runID, macroID: id, title: entry.title, revision: entry.revision,
                              nodes: entry.nodes, answers: answers, checkout: fixture.checkout, branch: plan?.branch,
                              live: state.live, startedAt: Date().timeIntervalSince1970)
                let conflict = command.conflict == true
                let bases = Self.requiredBases(run.nodes)
                let capturedPlan = plan
                let check = islandCheck
                execute(run) {
                    var preparedPlan = capturedPlan
                    if let check, let source = capturedPlan?.source, let action = capturedPlan?.actions?[check]?.action {
                        let reviewChecks = action.macroReviewChecks == true
                        let inspection = Task.detached {
                            if reviewChecks {
                                return try MacroReleaseDiagnostics.inspectReview(source, base: ProfileMacroTemplate.defaultRebaseBase)
                            }
                            return try MacroReleaseDiagnostics.inspect(source)
                        }
                        let diagnostics = try await withTaskCancellationHandler {
                            try await inspection.value
                        } onCancel: { inspection.cancel() }
                        try Task.checkCancellation()
                        preparedPlan?.actions?[check]?.releaseDiagnostics = diagnostics
                    }
                    let diagnostics = preparedPlan?.actions?.values.compactMap(\.releaseDiagnostics).first
                    try await fixture.prepare(conflict: conflict, source: preparedPlan?.source, rebaseBases: bases,
                                              diagnostics: diagnostics, selectedBranch: selectedBranch)
                    return .ready(preparedPlan)
                }
                if !fromIsland, state.alwaysOnMacroIDs.contains(id) {
                    self.setAlwaysOnWindow?(id, plan?.source ?? source, true)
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
                        return .finished(.init(sha: try await fixture.head()))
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
                } else if var attempt = saved.bootstrap, saved.stage == .profileAction {
                    guard command.profileActionAttemptID == attempt.taskID else { return }
                    let retry = state.recoveryAction == .retryProfileAction
                    if retry {
                        attempt.taskID = UUID()
                        try saveCheckpoint(run, stage: .profileAction, bootstrap: attempt)
                    }
                    waitForProfileAction(run, attempt: attempt, admit: retry || state.recoveryAction == .retryAgentReview)
                } else if var attempt = saved.build, saved.stage == .buildIOS {
                    if let recovery = saved.resourceRecovery {
                        waitForResourceRecovery(run, attempt: attempt, recovery: recovery, admit: false)
                    } else if let resourceID = run.buildIssue?.resourceID, state.recoveryAction == .restoreBuildResource {
                        let recovery = ResourceRecoveryAttempt(id: UUID(), resourceID: resourceID)
                        guard let profile = bootstrapPlan?.iosBuildProfile, recovery.requirement(in: profile) != nil else { return }
                        try saveCheckpoint(run, stage: .buildIOS, build: attempt, resourceRecovery: recovery)
                        waitForResourceRecovery(run, attempt: attempt, recovery: recovery, admit: true)
                    } else {
                        let retry = state.recoveryAction == .retryBuild
                        if retry {
                            attempt.id = UUID()
                            try saveCheckpoint(run, stage: .buildIOS, build: attempt)
                        }
                        waitForIOSBuild(run, attempt: attempt, admit: retry)
                    }
                } else if saved.stage == .savedStep, let attempt = saved.savedStep {
                    if state.recoveryAction == .retrySavedStep {
                        self.advanceSavedStep(run)
                    } else {
                        self.advanceSavedStep(run, resuming: attempt)
                    }
                } else if saved.stage == .afterPush || saved.stage == .nextStep {
                    self.advance()
                } else if let previous = saved.review {
                    execute(run) {
                        if run.stopsAfterReconciliation == true {
                            let observation = try await fixture.observeCancelledPush(previous)
                            let message = observation.matches ? "Удалённая ветка на подтверждённом SHA."
                                : observation.sha.isEmpty ? "Отправка не подтверждена. Удалённая ветка отсутствует."
                                : "Отправка не подтверждена. Удалённый SHA при проверке: " + observation.sha
                            return .cancelledRemote(.init(sha: previous.newSHA, previousSHA: previous.oldSHA, message: message,
                                                          remoteOutcome: observation.matches ? .completed : .unknown))
                        }
                        let review = try await fixture.reconcilePush(previous, wasSent: saved.stage == .sendingPush)
                        guard let review else { return .pushed }
                        return .push(review, remoteChanged: review.oldSHA != previous.oldSHA)
                    }
                }
            case .cancel:
                guard var run = state.run, run.id == command.runID, run.canCancel else { return }
                if let saved = checkpoint, saved.stage == .sendingPush || saved.stage == .submittingJenkins {
                    // Stop the worker, retain the exact send intent, and permit only read-only reconciliation.
                    run.stopsAfterReconciliation = true
                    try saveCheckpoint(run, review: saved.review, stage: saved.stage, jenkinsRequest: saved.jenkinsRequest)
                    worker?.cancel()
                    if let saved = checkpoint { interrupt(saved) }
                    return
                }
                let taskID = self.checkpoint?.bootstrap?.taskID ?? self.checkpoint?.resourceRecovery?.id
                let buildID = self.checkpoint?.build?.id
                let savedOperation = self.checkpoint?.savedStep
                if let attempt = self.checkpoint?.bootstrap, attempt.execution.releaseDiagnostics != nil {
                    var results = run.stepResults ?? [:]
                    var step = results[run.step] ?? StepResult(sha: attempt.project.commit)
                    var attempts = step.profileActions ?? []
                    if attempts.last?.id != attempt.taskID {
                        attempts.append(.init(id: attempt.taskID, status: .unknown, message: "Прогон отменён.", diagnosticsArtifacts: []))
                    }
                    step.profileActions = attempts
                    results[run.step] = step
                    run.stepResults = results
                }
                try self.clearCheckpoint()
                if let taskID { self.bootstrapDriver?.cancel(taskID) }
                if let buildID { self.bootstrapDriver?.build?.cancel(buildID) }
                if let attempt = savedOperation {
                    self.bootstrapDriver?.build?.cancel(attempt.id)
                    self.bootstrapDriver?.build?.cancel(attempt.catalogueID)
                }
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
        guard state.run?.id == runID, state.run?.phase == .working, checkpoint?.stage == .bootstrap,
              let attempt = checkpoint?.bootstrap else { return false }
        return attempt.taskID == taskID && attempt.project == project && attempt.execution == execution
    }

    /// An ordinary profile action may enter a macro checkout only through its saved attempt.
    func awaitsProfileAction(_ taskID: UUID, runID: UUID, project: ProjectContext, execution: ProfileExecution) -> Bool {
        guard state.run?.id == runID, state.run?.phase == .working, checkpoint?.stage == .profileAction,
              let attempt = checkpoint?.bootstrap else { return false }
        return attempt.taskID == taskID && attempt.project == project && attempt.execution == execution
    }

    /// Only the action declared by the pinned profile may enter the isolated checkout for this intent.
    func awaitsResourceRecovery(_ taskID: UUID, runID: UUID, project: ProjectContext, execution: ProfileExecution) -> Bool {
        guard state.run?.id == runID, state.run?.phase == .working, let saved = checkpoint,
              saved.build?.project == project, let recovery = saved.resourceRecovery, recovery.id == taskID,
              let profile = saved.plan?.iosBuildProfile, profile == execution.snapshot,
              let requirement = recovery.requirement(in: profile) else { return false }
        return execution.actionID == requirement.recoveryActionID && execution.parameters == requirement.recoveryParameters
    }

    func awaitsIOSBuild(_ id: UUID, project: ProjectContext) -> Bool {
        if state.run?.phase == .working, checkpoint?.stage == .savedStep,
           let saved = checkpoint?.savedStep, saved.buildProject == project,
           id == saved.id || id == saved.catalogueID {
            return true
        }
        return state.run?.phase == .working && checkpoint?.resourceRecovery == nil
            && checkpoint?.build?.id == id && checkpoint?.build?.project == project
    }

    // MARK: - Recovery checkpoint

    /// Use the physical checkout path. Changing branches or entering through a symlink must keep the same reservation.
    private static func checkoutKey(_ path: String) -> String {
        let canonical = ProjectContext(path: path).path
        return SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func checkoutStateDirectory(in root: URL, checkoutPath: String) -> URL {
        checkoutDirectory(in: root, key: checkoutKey(checkoutPath))
    }

    private static func checkoutDirectory(in root: URL, key: String) -> URL {
        root.appendingPathComponent("Checkouts", isDirectory: true).appendingPathComponent(key, isDirectory: true)
    }

    /// Claim a legacy checkpoint only for its recorded source. Keep its Git fixture at the original path.
    private func migrateCheckpoint(for key: String) throws {
        let legacy = Self.checkpointURL(in: library.directory)
        guard !Self.hasCheckpoint(in: directory),
              let bytes = try? Data(contentsOf: legacy),
              let saved = try? JSONDecoder().decode(Checkpoint.self, from: bytes),
              let source = saved.plan?.source,
              Self.checkoutKey(source.path) == key else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.moveItem(at: legacy, to: Self.checkpointURL(in: directory))
    }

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
                                stage: Checkpoint.Stage, bootstrap: BootstrapAttempt? = nil, plan: BootstrapPlan? = nil,
                                jenkinsRequest: UUID? = nil, build: BuildAttempt? = nil,
                                resourceRecovery: ResourceRecoveryAttempt? = nil, savedStep: SavedMacroStepAttempt? = nil) throws {
        var run = run
        run.pushConfirmation = nil
        run.failure = nil
        run.buildIssue = nil
        run.restoringResource = nil
        run.phase = stage == .resolvingRebase ? .conflict : .interrupted
        let saved = Checkpoint(run: run, review: review, stage: stage, bootstrap: bootstrap, plan: plan ?? self.bootstrapPlan,
                               jenkinsRequest: jenkinsRequest, build: build, resourceRecovery: resourceRecovery, savedStep: savedStep)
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
        run.failure = reason ?? (saved.stage == .submittingJenkins ? MacroBootstrapFailure.unknownJenkins.errorDescription : nil)
        if run.stopsAfterReconciliation == true {
            run.failure = ["Оставшиеся шаги отменены. Сверьте исход отправки.", reason].compactMap { $0 }.joined(separator: " ")
        }
        if saved.stage == .profileAction {
            let result = run.stepResults?[run.step]?.profileActions?.last
            if result?.id == saved.bootstrap?.taskID { run.failure = result?.message }
            else { run.failure = reason ?? "Результат действия нужно сверить." }
        } else if saved.stage == .savedStep {
            run.failure = reason ?? run.stepResults?[run.step]?.extended?.last?.message
        } else if saved.stage == .nextStep {
            run.buildIssue = run.stepResults?[run.step]?.buildIssue
        } else if let attempt = saved.build, let last = run.stepResults?[run.step]?.builds?.last, last.id == attempt.id {
            run.buildIssue = last.issue?.withResource(from: saved.plan?.iosBuildProfile)
            run.failure = reason ?? last.message ?? last.title
            if let resourceID = run.buildIssue?.resourceID,
               let recovery = run.stepResults?[run.step]?.resourceRecoveries?.last, recovery.resourceID == resourceID,
               recovery.status != .restored {
                let unknown = recovery.status == .unknown
                run.buildIssue = .init(outcome: .notStarted, short: unknown ? "Проверьте восстановление" : "Сбой восстановления",
                                       cause: recovery.message,
                                       nextStep: unknown ? "Проверьте результат восстановления перед продолжением." : "Устраните причину и повторите восстановление.",
                                       resourceID: resourceID, resourceName: recovery.name)
            }
        }
        setRun(run)
    }

    // MARK: - Fixture execution

    nonisolated static func requiredBases(_ nodes: [Node]) -> [String] {
        nodes.compactMap { node in
            if node.step == .rebase { return node.base }
            return node.step.usesReviewBase ? (node.settings ?? .init()).base : nil
        }
    }

    nonisolated static func validateSavedSteps(_ nodes: [Node], profile: MimicProfile?) throws {
        for (index, node) in nodes.enumerated() where node.step.usesSavedSettings {
            guard !node.askAtLaunch else { throw ProfileError.parameter }
            try (node.settings ?? .init()).validate(kind: node.step, preceding: nodes.prefix(index).map(\.step), profile: profile)
        }
    }

    nonisolated static func savedStepFailure(_ error: Error) -> String {
        if let failure = error as? MacroSettingsError { return text("macro.settings." + failure.rawValue) }
        return error.localizedDescription
    }

    private func advanceSavedStep(_ run: Run, resuming previous: SavedMacroStepAttempt? = nil) {
        let node = run.nodes[run.step]
        var attempt = previous ?? SavedMacroStepAttempt(nodeID: node.id)
        if node.step.observesCI, attempt.deadline < Date() {
            attempt.deadline = Date().addingTimeInterval(30 * 60)
        }
        execute(run) {
            guard let plan = self.bootstrapPlan, let fixture = self.fixture, let profile = plan.stepProfile,
                  let driver = self.bootstrapDriver?.runSavedStep else { throw MacroBootstrapFailure.unavailable }
            try self.saveCheckpoint(run, stage: .savedStep, savedStep: attempt)
            let isolated: ProjectContext
            do {
                isolated = try await fixture.bootstrapProject(source: plan.source)
                let previousSHA = (run.stepResults ?? [:]).filter { $0.key < run.step && $0.value.sha != nil }
                    .max { $0.key < $1.key }?.value.sha ?? plan.source.commit
                guard isolated.commit == previousSHA else { throw BuildError.sourceChanged }
            } catch where previous == nil {
                try Task.checkCancellation()
                return .savedStep(attempt.failure(error))
            }
            let context = SavedMacroStepContext(attempt: attempt, node: node, run: run, profile: profile,
                                                source: plan.source, isolated: isolated, fixture: fixture)
            return .savedStep(try await driver(context, previous == nil) { updated in
                guard self.isCurrent(run) else { throw CancellationError() }
                try self.saveCheckpoint(run, stage: .savedStep, savedStep: updated)
            })
        }
    }

    private func recordSavedStep(_ run: Run, result: SavedMacroStepResult) throws {
        guard let attempt = checkpoint?.savedStep, result.id == attempt.id else { return }
        var run = run
        var results = run.stepResults ?? [:]
        var summary = results[run.step] ?? StepResult()
        summary.extended = Array(((summary.extended ?? []).filter { $0.id != result.id } + [result]).suffix(5))
        summary.message = result.message
        if let activity = result.activityID {
            let fallbackStatus: BuildStatus = switch result.status {
            case .succeeded: .succeeded
            case .failed: .failed
            case .cancelled: .cancelled
            case .unknown: .unknown
            }
            summary.builds = Array(((summary.builds ?? []).filter { $0.id != activity } + [
                BuildStepResult(id: activity, status: result.activityStatus ?? fallbackStatus, exitCode: result.exitCode, message: result.message)
            ]).suffix(5))
        }
        if let artifacts = result.artifacts {
            let status: ProfileActionResult.Status = switch result.status {
            case .succeeded: .succeeded
            case .failed, .cancelled: .failed
            case .unknown: .unknown
            }
            summary.profileActions = Array(((summary.profileActions ?? []).filter { $0.id != result.id } + [
                ProfileActionResult(id: result.id, status: status, message: result.message, diagnosticsArtifacts: artifacts)
            ]).suffix(5))
        }
        if result.status == .succeeded {
            try finishStep(summary)
        } else {
            results[run.step] = summary
            run.stepResults = results
            try saveCheckpoint(run, stage: .savedStep, savedStep: attempt)
            if let checkpoint { interrupt(checkpoint, reason: result.message) }
        }
    }

    private enum Outcome {
        case ready(BootstrapPlan?), conflict(ConflictHandoff?), bootstrap(BootstrapAttempt), push(MacroPreviewFixture.PushReview, remoteChanged: Bool), pushed
        case finished(StepResult), jenkinsAccepted(URL, UUID), buildPrepared(BuildAttempt), buildObserved(BuildStepResult)
        case resourceRecoveryObserved(ResourceRecoveryResult)
        case profileActionPrepared(BootstrapAttempt), profileActionObserved(ProfileActionResult)
        case cancelledRemote(StepResult)
        case savedStep(SavedMacroStepResult)
    }

    private func advance() {
        guard let run = state.run, let fixture else { return }
        let node = run.nodes[run.step]
        if node.step.usesSavedSettings {
            advanceSavedStep(run)
            return
        }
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
                do {
                    return .jenkinsAccepted(try await driver.submitJenkins(bootstrapPlan.source, execution, request, fixture), request)
                } catch MacroPreviewFixture.Failure.remoteBeforeJenkins {
                    // This preflight failure precedes the request, so continuing can check the remote again.
                    if self.isCurrent(run) { try self.saveCheckpoint(run, stage: .nextStep) }
                    throw MacroPreviewFixture.Failure.remoteBeforeJenkins
                }
            }
            return
        }
        execute(run) {
            switch node.step {
            case .rebase:
                switch try await fixture.rebase(onto: node.base) {
                case .completed: return .finished(.init(sha: try await fixture.head()))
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
                return .finished(.init(sha: try await fixture.head()))
            case .profileAction:
                guard let bootstrapPlan, let execution = bootstrapPlan.actions?[node.id.uuidString] else { throw MacroBootstrapFailure.invalidProfileAction }
                if run.step == 0 { try self.saveCheckpoint(run, stage: .nextStep) }
                let project = try await fixture.bootstrapProject(source: bootstrapPlan.source)
                let lastSHA = run.stepResults?.filter { $0.key < run.step && $0.value.sha != nil }
                    .max { $0.key < $1.key }?.value.sha
                let expectedSHA = lastSHA ?? bootstrapPlan.source.commit
                guard project.commit == expectedSHA else { throw BuildError.sourceChanged }
                return .profileActionPrepared(.init(taskID: UUID(), project: project, execution: execution))
            case .buildIOS:
                guard let bootstrapPlan, let profile = bootstrapPlan.iosBuildProfile, let driver = self.bootstrapDriver?.build else {
                    throw BuildError.configuration
                }
                if run.step == 0 { try self.saveCheckpoint(run, stage: .nextStep) }
                let isolated = try await fixture.bootstrapProject(source: bootstrapPlan.source)
                let previousSHA = (run.stepResults ?? [:]).filter { $0.key < run.step && $0.value.sha != nil }
                    .max { $0.key < $1.key }?.value.sha ?? bootstrapPlan.source.commit
                guard isolated.commit == previousSHA else { throw BuildError.sourceChanged }
                if let destination = self.simulatorSettings(afterBuildIn: run), let prepare = driver.prepareForSimulator {
                    return .buildPrepared(try await prepare(bootstrapPlan.source, isolated, profile, destination))
                }
                return .buildPrepared(try await driver.prepare(bootstrapPlan.source, isolated, profile))
            case .push:
                return .push(try await fixture.reviewPush(), remoteChanged: false)
            case .jenkins:
                try await fixture.jenkins(plan: plan, step: run.step)
                return .finished(.init(jenkinsURL: MacroPreviewFixture.simulatedJenkinsURL))
            default: throw ProfileError.action
            }
        }
    }

    /// Only the current run may publish a result or schedule the next step after an async Git operation.
    private func execute(_ run: Run, restoringResource: String? = nil, operation: @escaping () async throws -> Outcome) {
        var working = run
        working.phase = .working
        working.pushConfirmation = nil
        working.failure = nil
        working.buildIssue = nil
        working.restoringResource = restoringResource
        executingWorkers += 1
        setRun(working)
        worker = Task { [weak self] in
            defer { self?.executingWorkers -= 1 }
            do {
                try Task.checkCancellation()
                let result: Outcome
                do {
                    result = try await operation()
                } catch MacroPreviewFixture.Failure.remoteChanged(let review) {
                    result = .push(review, remoteChanged: true)
                }
                guard let self, self.isCurrent(run) else { return }
                switch result {
                case .ready(let plan):
                    self.bootstrapPlan = plan
                    self.advance()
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
                case .profileActionPrepared(let attempt):
                    try self.saveCheckpoint(run, stage: .profileAction, bootstrap: attempt)
                    self.waitForProfileAction(run, attempt: attempt, admit: true)
                case .profileActionObserved(let result):
                    try self.recordProfileAction(result)
                case .buildPrepared(let attempt):
                    try self.saveCheckpoint(run, stage: .buildIOS, build: attempt)
                    self.waitForIOSBuild(run, attempt: attempt, admit: true)
                case .buildObserved(let result):
                    try self.recordIOSBuild(result)
                case .resourceRecoveryObserved(let result):
                    try self.recordResourceRecovery(result)
                case .push(let review, let remoteChanged):
                    try self.pauseForPush(run, review: review, remoteChanged: remoteChanged)
                case .pushed: try self.completePush()
                case .finished(let stepResult): try self.finishStep(stepResult)
                case .jenkinsAccepted(let url, let request):
                    if run.stopsAfterReconciliation == true {
                        try self.finishCancelledRemote(.init(jenkinsURL: url, jenkinsRequestID: request, remoteOutcome: .completed))
                    } else {
                        try self.finishStep(.init(jenkinsURL: url, jenkinsRequestID: request))
                    }
                case .cancelledRemote(let result):
                    try self.finishCancelledRemote(result)
                case .savedStep(let result):
                    try self.recordSavedStep(run, result: result)
                }
            } catch MacroBootstrapFailure.rejectedJenkins {
                guard let self, self.isCurrent(run) else { return }
                if run.stopsAfterReconciliation == true {
                    try? self.finishCancelledRemote(.init(jenkinsRequestID: self.checkpoint?.jenkinsRequest,
                        message: MacroBootstrapFailure.rejectedJenkins.errorDescription, remoteOutcome: .failed))
                    return
                }
                var failed = run
                failed.phase = .failed
                failed.failure = MacroBootstrapFailure.rejectedJenkins.errorDescription
                var results = run.stepResults ?? [:]
                results[run.step] = .init(message: failed.failure)
                failed.stepResults = results
                self.setRun(failed)
                try? self.clearCheckpoint()
            } catch {
                guard let self, self.isCurrent(run) else { return }
                if let saved = self.checkpoint {
                    if saved.stage == .nextStep, run.nodes[run.step].step == .buildIOS {
                        var paused = saved.run
                        var results = paused.stepResults ?? [:]
                        results[run.step] = .init(buildIssue: .beforeStart((error as? BuildError)?.rawValue ?? "unavailable"))
                        paused.stepResults = results
                        do { try self.saveCheckpoint(paused, stage: .nextStep) }
                        catch { self.state.message = "Не удалось сохранить причину остановки." }
                        self.interrupt(self.checkpoint ?? saved)
                        return
                    }
                    let description = (error as? BuildError).map { text("build.error." + $0.rawValue) } ?? error.localizedDescription
                    self.interrupt(saved, reason: description)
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
                var resultSHA = try await fixture.checkConflictResolution(baseSHA: handoff.baseSHA)
                while resultSHA == nil {
                    try await Task.sleep(for: .seconds(2))
                    resultSHA = try await fixture.checkConflictResolution(baseSHA: handoff.baseSHA)
                }
                guard !Task.isCancelled, let self, self.allowsExecution?() != false,
                      self.state.run?.id == run.id, self.state.run?.phase == .conflict else { return }
                try self.finishStep(.init(sha: resultSHA))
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
            return .finished(.init(sha: attempt.project.commit))
        }
    }

    private func waitForProfileAction(_ run: Run, attempt: BootstrapAttempt, admit: Bool) {
        let wait = bootstrapDriver?.waitForAction
        let fixture = self.fixture
        var run = run
        if attempt.execution.releaseDiagnostics != nil {
            run.diagnosticsTaskID = attempt.taskID
            run.diagnosticsStage = nil
        }
        execute(run) {
            guard let wait, let fixture else { throw ProfileError.action }
            if admit, (try? await fixture.bootstrapProject(source: attempt.project)) != attempt.project {
                return .profileActionObserved(.init(id: attempt.taskID, status: .failed,
                    message: "Ветка или SHA копии изменились. Запустите новый прогон."))
            }
            let result = try await wait(attempt, run.id, admit)
            if result.status == .succeeded, (try? await fixture.bootstrapProject(source: attempt.project)) != attempt.project {
                return .profileActionObserved(.init(id: attempt.taskID, status: .unknown,
                    message: "Действие изменило ветку или SHA. Проверьте копию перед новым прогоном."))
            }
            return .profileActionObserved(result)
        }
    }

    private func recordProfileAction(_ result: ProfileActionResult) throws {
        guard var run = state.run, let attempt = checkpoint?.bootstrap, result.id == attempt.taskID else { return }
        var results = run.stepResults ?? [:]
        var attempts = results[run.step]?.profileActions ?? []
        if attempts.last?.id == result.id { attempts.removeLast() }
        attempts.append(result)
        let summary = StepResult(sha: attempt.project.commit, profileActions: Array(attempts.suffix(5)))
        if result.status == .succeeded {
            try finishStep(summary)
        } else {
            results[run.step] = summary
            run.stepResults = results
            try saveCheckpoint(run, stage: .profileAction, bootstrap: attempt)
            if let saved = checkpoint { interrupt(saved) }
        }
    }

    private func simulatorSettings(afterBuildIn run: Run) -> MacroStepSettings? {
        run.nodes.dropFirst(run.step + 1).prefix { $0.step != .buildIOS }
            .first { $0.step == .openSimulator }?.settings
    }

    private func waitForIOSBuild(_ run: Run, attempt: BuildAttempt, admit: Bool) {
        var attempt = attempt
        if admit, attempt.preserveProducts == nil, simulatorSettings(afterBuildIn: run) != nil {
            attempt.preserveProducts = true
        }
        let driver = bootstrapDriver?.build
        let profile = bootstrapPlan?.iosBuildProfile
        let fixture = self.fixture
        execute(run) {
            guard let driver, let profile, let fixture else { throw BuildError.context }
            let result = try await driver.wait(attempt, profile, admit)
            if result.status == .succeeded,
               try await fixture.bootstrapProject(source: attempt.project) != attempt.project {
                throw BuildError.sourceChanged
            }
            return .buildObserved(result)
        }
    }

    private func waitForResourceRecovery(_ run: Run, attempt: BuildAttempt, recovery: ResourceRecoveryAttempt, admit: Bool) {
        let driver = bootstrapDriver?.build
        let profile = bootstrapPlan?.iosBuildProfile
        let fixture = self.fixture
        let name = run.buildIssue?.resourceName ?? "ресурсы проекта"
        execute(run, restoringResource: "Восстанавливаем " + name) {
            guard let driver, let profile, let fixture else { throw BuildError.context }
            let result: ResourceRecoveryResult
            if (try? await fixture.bootstrapProject(source: attempt.project)) != attempt.project {
                result = .init(id: recovery.id, resourceID: recovery.resourceID, name: name, status: .failed,
                               message: "Сохранённая копия или её SHA изменились. Запустите новый прогон.")
            } else {
                result = try await driver.recoverResource(recovery, attempt, profile, run.id, admit)
            }
            return .resourceRecoveryObserved(result)
        }
    }

    /// Commit the verification to the current step before allocating a fresh build attempt.
    private func recordResourceRecovery(_ result: ResourceRecoveryResult) throws {
        guard var run = state.run, let saved = checkpoint, var attempt = saved.build, saved.resourceRecovery?.id == result.id,
              var step = run.stepResults?[run.step] else { return }
        var recoveries = step.resourceRecoveries ?? []
        if recoveries.last?.id == result.id { recoveries.removeLast() }
        recoveries.append(result)
        step.resourceRecoveries = Array(recoveries.suffix(5))
        run.stepResults?[run.step] = step
        run.restoringResource = nil
        if result.status == .restored {
            attempt.id = UUID()
            try saveCheckpoint(run, stage: .buildIOS, build: attempt)
            waitForIOSBuild(run, attempt: attempt, admit: true)
        } else {
            try saveCheckpoint(run, stage: .buildIOS, build: attempt, resourceRecovery: result.status == .unknown ? saved.resourceRecovery : nil)
            if let saved = checkpoint { interrupt(saved) }
        }
    }

    private func recordIOSBuild(_ result: BuildStepResult) throws {
        guard var run = state.run, let attempt = checkpoint?.build, result.id == attempt.id else { return }
        var results = run.stepResults ?? [:]
        var attempts = results[run.step]?.builds ?? []
        if attempts.last?.id == result.id { attempts.removeLast() }
        attempts.append(result)
        let summary = StepResult(sha: attempt.project.commit, builds: Array(attempts.suffix(5)),
                                 resourceRecoveries: results[run.step]?.resourceRecoveries)
        if result.status == .succeeded {
            try finishStep(summary)
        } else {
            results[run.step] = summary
            run.stepResults = results
            try saveCheckpoint(run, stage: .buildIOS, build: attempt)
            if let saved = checkpoint { interrupt(saved, reason: result.message ?? result.title) }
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
        guard let run = state.run, let review = checkpoint?.review else { return }
        if run.nodes[run.step].step == .push {
            try finishStep(.init(sha: review.newSHA, previousSHA: review.oldSHA))
        } else {
            // Legacy checkpoints could hold the push intent on the following Jenkins step.
            try saveCheckpoint(run, review: review, stage: .afterPush)
            advance()
        }
    }

    static func templateRevision(_ snapshot: ProfileSnapshot) -> Int {
        // Profile digests fit in JavaScript's exact integer range after shortening to 48 bits.
        Int(snapshot.revision.prefix(12), radix: 16) ?? 0
    }

    private static func templateEntries(from snapshot: ProfileSnapshot) -> [Entry] {
        let revision = templateRevision(snapshot)
        let diagnostics = Set(diagnosticsActionIDs(in: snapshot))
        let diagnosticsAppearance = (try? MacroLauncherAppearance(emoji: "🔍", tone: .teal)) ?? .standard
        let titles = Dictionary(uniqueKeysWithValues: snapshot.profile.macroActions.map { ($0.id, $0.title) })
        return (snapshot.profile.macroTemplates ?? []).map { template in
            let nodes = template.steps.map { step -> Node in
                Node(step: step.kind, value: step.settings?.jenkinsPlan?.rawValue ?? "",
                     rebaseBase: step.base, actionID: step.actionID,
                     actionParameters: step.parameters, actionTitle: step.actionID.flatMap { titles[$0] },
                     settings: step.settings)
            }
            let isDiagnostics = nodes.contains { $0.actionID.map(diagnostics.contains) == true }
            let appearance = template.appearance ?? (isDiagnostics ? diagnosticsAppearance : .standard)
            return Entry(id: "profile:" + template.id, revision: revision, title: template.title,
                         author: snapshot.profile.title, editable: false, appearance: appearance,
                         nodes: nodes, stars: 0, weekly: 0, templateProfileRevision: snapshot.revision)
        }
    }

    private func finishStep(_ result: StepResult) throws {
        guard var run = state.run else { return }
        if let url = result.jenkinsURL {
            run.acceptedURL = url
            run.jenkinsRequestID = result.jenkinsRequestID
        }
        var results = run.stepResults ?? [:]
        results[run.step] = result
        run.stepResults = results
        run.conflictHandoff = nil
        if !run.nodes.indices.contains(run.step + 1) {
            run.phase = run.nodes[run.step].step == .jenkins ? .accepted : .completed
            setRun(run)
            try clearCheckpoint()
        } else {
            run.step += 1
            run.phase = .working
            // Publish the verified step and its successor before the next action may start.
            try saveCheckpoint(run, stage: .nextStep)
            setRun(run)
            advance()
        }
    }

    /// Record the in-flight result without advancing into any of the cancelled steps.
    private func finishCancelledRemote(_ result: StepResult) throws {
        guard var run = state.run else { return }
        run.stepResults = (run.stepResults ?? [:]).merging([run.step: result]) { _, latest in latest }
        run.acceptedURL = result.jenkinsURL
        run.jenkinsRequestID = result.jenkinsRequestID
        run.phase = .cancelled
        setRun(run)
        try clearCheckpoint()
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
