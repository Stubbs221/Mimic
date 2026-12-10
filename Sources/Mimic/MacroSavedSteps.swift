//
//  MacroSavedSteps.swift
//  Mimic
//
//  Created by Василий Маслов on 03.12.2026.
import Foundation
import MimicCore

extension ProfileMacroTemplate.Step.Kind {
    var title: String {
        switch self {
        case .rebase: "Rebase"
        case .bootstrap: "Bootstrap"
        case .buildIOS: "Собрать iOS"
        case .push: "Push"
        case .jenkins: "АТ в Jenkins"
        case .profileAction: "Действие профиля"
        default: text("macro.step." + rawValue)
        }
    }

    var detail: String {
        switch self {
        case .rebase: ProfileMacroTemplate.defaultRebaseBase
        case .bootstrap: "iOS"
        case .buildIOS: "iOS Simulator"
        case .push: "Подтверждение"
        case .jenkins: "ios-ui-tests"
        default: ""
        }
    }

    var observesCI: Bool { self == .waitJenkins || self == .gitLabPipeline }
}

/// A checkpoint is saved before submitting work. CI rechecks retain the selected pipeline.
struct SavedMacroStepAttempt: Codable {
    var id = UUID()
    var catalogueID = UUID()
    let nodeID: UUID
    var pipelineID: Int?
    var connectionID: UUID?
    var buildProject: ProjectContext?
    var buildRevision: SourceRevision?
    var deadline: Date = Date().addingTimeInterval(30 * 60)

    func failure(_ error: Error) -> SavedMacroStepResult {
        let message: String
        if let error = error as? BuildError { message = text("build.error." + error.rawValue) }
        else if let error = error as? AIError { message = text(error.localizationKey) }
        else { message = MacroPreviewModel.savedStepFailure(error) }
        return .init(id: id, status: .failed, message: message)
    }
}

struct SavedMacroStepResult: Codable, Equatable {
    enum Status: String, Codable {
        case succeeded, failed, cancelled, unknown

        var canRetry: Bool { self == .failed || self == .cancelled }
    }
    let id: UUID
    let status: Status
    var message: String
    var activityID: UUID?
    var activityStatus: BuildStatus?
    var exitCode: Int?
    var url: URL?
    var findings: Int?
    var artifacts: [MacroReleaseDiagnostics.Artifact]?
    var reviewRange: MacroReleaseDiagnostics.ReviewBase?
    var sourceSHA: String?
}

typealias SavedMacroStepDriver = @MainActor (SavedMacroStepContext, Bool, (SavedMacroStepAttempt) throws -> Void) async throws -> SavedMacroStepResult

struct SavedMacroStepContext {
    let attempt: SavedMacroStepAttempt
    let node: MacroPreviewModel.Node
    let run: MacroPreviewModel.Run
    let profile: ProfileSnapshot
    let source: ProjectContext
    let isolated: ProjectContext
    let fixture: MacroPreviewFixture

    var kind: MacroPreviewModel.Step { node.step }
    var settings: MacroStepSettings { node.settings ?? .init() }

    func preceding(_ kinds: Set<MacroPreviewModel.Step>) -> MacroPreviewModel.StepResult? {
        run.nodes.prefix(run.step).indices.reversed().first { kinds.contains(run.nodes[$0].step) }
            .flatMap { run.stepResults?[$0] }
    }

    func result(_ status: SavedMacroStepResult.Status, _ key: String) -> SavedMacroStepResult {
        .init(id: attempt.id, status: status, message: text("macro.saved." + key))
    }
}
