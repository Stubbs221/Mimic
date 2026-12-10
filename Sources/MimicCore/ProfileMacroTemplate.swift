//
//  ProfileMacroTemplate.swift
//  MimicCore
//
//  Created by Василий Маслов on 17.11.2026.
import Foundation

/// A team-owned sequence of native steps and explicitly enabled profile actions.
public struct ProfileMacroTemplate: Codable, Equatable, Sendable, Identifiable {
    public struct Step: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
            case rebase, bootstrap, buildIOS, profileAction, push, jenkins
            case buildForTesting, selectedTests, openSimulator, buildWarnings
            case swiftFormat, localizationCheck, agentReview, waitJenkins, gitLabPipeline, mergeRequestSummary

            public var id: Self { self }

            /// New nodes use saved settings exclusively.
            public var usesSavedSettings: Bool {
                switch self {
                case .rebase, .bootstrap, .buildIOS, .profileAction, .push, .jenkins: false
                default: true
                }
            }

            public var needsIOSPreset: Bool {
                [.buildIOS, .buildForTesting, .selectedTests, .openSimulator].contains(self)
            }

            public var usesReviewBase: Bool {
                [.swiftFormat, .localizationCheck, .agentReview, .mergeRequestSummary].contains(self)
            }
        }
        public let kind: Kind
        public let base: String?
        public let actionID: String?
        public let parameters: [String: String]?
        public var settings: MacroStepSettings? = nil
    }

    public let id: String
    public let title: String
    public let appearance: MacroLauncherAppearance?
    public let steps: [Step]

    public static let defaultRebaseBase = "origin/develop"

    /// Accept a local remote-tracking ref. Git resolves the full ref to a commit before rebase.
    public static func validRebaseBase(_ value: String) -> Bool {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        return value.utf8.count <= 240 && parts.count >= 2 && !value.contains("..") && parts[1] != "HEAD"
            && parts.allSatisfy { part in
                part.range(of: #"^[A-Za-z0-9_-][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil
                    && !part.hasSuffix(".lock") && !part.hasSuffix(".")
            }
    }

    func validate(in profile: MimicProfile) throws {
        guard id.range(of: #"^[A-Za-z][A-Za-z0-9._-]{0,79}$"#, options: .regularExpression) != nil,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 240,
              !title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              (1...32).contains(steps.count) else { throw ProfileError.parameter }
        for (index, step) in steps.enumerated() {
            guard step.kind == .profileAction || (step.actionID == nil && step.parameters == nil),
                  step.kind == .rebase || step.base == nil else { throw ProfileError.parameter }
            try (step.settings ?? .init()).validate(kind: step.kind, preceding: steps.prefix(index).map(\.kind),
                                                    profile: profile, savedJenkins: true)
            switch step.kind {
            case .rebase:
                guard Self.validRebaseBase(step.base ?? Self.defaultRebaseBase) else { throw ProfileError.parameter }
            case .bootstrap:
                guard profile.interface?.binding(.bootstrap) != nil else { throw ProfileError.action }
            case .buildIOS:
                guard profile.macroIOSBuild != nil else { throw ProfileError.action }
            case .profileAction:
                guard let id = step.actionID, let action = profile.macroActions.first(where: { $0.id == id }) else { throw ProfileError.action }
                guard !action.isReviewedMacroCheck || steps.count == 1 else { throw ProfileError.action }
                _ = try ProfileValidation.parameters(step.parameters ?? [:], action: action)
            case .push: throw ProfileError.action
            case .jenkins:
                guard let id = profile.interface?.binding(.uiTests)?.actionID,
                      profile.actions.first(where: { $0.id == id })?.remote != nil else { throw ProfileError.action }
            default: break
            }
        }
    }
}

extension MimicProfile {
    /// Macro permission is separate from agent permission. Specialized operations retain their own admission.
    public var macroActions: [ActionDefinition] {
        let allowed = Set(macroActionIDs ?? [])
        return actions.filter { action in
            allowed.contains(action.id) && action.presentation == .regular && action.remote == nil
                && action.logPolicy != nil && !action.requiresXcodeQuit && !action.steps.contains { $0.cleanup != nil }
                && panel(forAction: action.id) == nil
        }
    }
}
