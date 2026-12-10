//
//  MacroStepSettings.swift
//  MimicCore
//
//  Created by Василий Маслов on 03.12.2026.
import Foundation

/// Portable input shared by local drafts and profile templates. Device UUIDs belong to attempts.
public struct MacroStepSettings: Codable, Equatable, Sendable {
    public var testPlan: String?
    public var testIdentifiers: [String]?
    public var simulatorName: String?
    public var simulatorRuntime: String?
    public var bundleIdentifier: String?
    public var deeplink: String?
    public var reviewBase: String?
    public var jenkinsPlan: UITestPlan?

    public init() {}

    public var base: String { reviewBase ?? ProfileMacroTemplate.defaultRebaseBase }

    /// A single validation path protects imports, draft saves, and restored entries.
    public func validate(kind: ProfileMacroTemplate.Step.Kind, preceding: [ProfileMacroTemplate.Step.Kind],
                         profile: MimicProfile?, savedJenkins: Bool = false) throws {
        func valid(_ value: String?, limit: Int = 240) -> Bool {
            guard let value else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && value.utf8.count <= limit && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        }
        let test = kind == .selectedTests || kind == .buildForTesting
        let simulator = test || kind == .openSimulator
        guard (test || testPlan == nil), (kind == .selectedTests || testIdentifiers == nil),
              (simulator || (simulatorName == nil && simulatorRuntime == nil)),
              (kind == .openSimulator || (bundleIdentifier == nil && deeplink == nil)),
              (kind.usesReviewBase || reviewBase == nil),
              (kind == .jenkins || jenkinsPlan == nil) else { throw ProfileError.parameter }
        if simulator {
            guard valid(simulatorName), valid(simulatorRuntime) else { throw MacroSettingsError.simulator }
        }
        if test {
            guard valid(testPlan) else { throw MacroSettingsError.testPlan }
        }
        if kind == .selectedTests {
            guard let ids = testIdentifiers, (1...10_000).contains(ids.count), Set(ids).count == ids.count,
                  ids.allSatisfy({ valid($0, limit: 512) && (2...3).contains($0.split(separator: "/").count) }) else {
                throw MacroSettingsError.tests
            }
        }
        if kind.usesReviewBase, !ProfileMacroTemplate.validRebaseBase(base) { throw MacroSettingsError.base }
        if kind == .jenkins, savedJenkins, jenkinsPlan == nil { throw MacroSettingsError.testPlan }
        if kind == .openSimulator {
            guard preceding.contains(.buildIOS) else { throw MacroSettingsError.previousBuild }
            if let bundleIdentifier,
               bundleIdentifier.range(of: #"^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$"#, options: .regularExpression) == nil {
                throw ProfileError.parameter
            }
            if let deeplink {
                guard valid(deeplink, limit: 2048), let url = URLComponents(string: deeplink),
                      url.user == nil, url.password == nil, let scheme = url.scheme?.lowercased(),
                      profile?.macroSimulatorDeeplinkSchemes?.contains(scheme) == true
                        || profile?.simulatorScenarios?.contains(where: { $0.deeplinkSchemes.contains(scheme) }) == true else {
                    throw MacroSettingsError.deeplink
                }
            }
        }
        if kind == .buildWarnings, !preceding.contains(where: { [.buildIOS, .buildForTesting, .selectedTests].contains($0) }) {
            throw MacroSettingsError.previousBuild
        }
        if kind == .waitJenkins, !preceding.contains(.jenkins) { throw MacroSettingsError.previousJenkins }
        if kind.needsIOSPreset, profile?.macroIOSBuild == nil { throw MacroSettingsError.iosPreset }
        if kind == .swiftFormat || kind == .localizationCheck {
            guard profile?.macroReviewAdapter != nil else { throw MacroSettingsError.reviewAdapter }
        }
        if kind == .gitLabPipeline || kind == .waitJenkins {
            guard profile?.services?.gitLabURL != nil, profile?.services?.gitLabProject != nil else {
                throw MacroSettingsError.ci
            }
        }
    }
}

public enum MacroSettingsError: String, LocalizedError, Sendable {
    case simulator, testPlan, tests, base, deeplink, previousBuild, previousJenkins, iosPreset, reviewAdapter, ci

    public var errorDescription: String? { rawValue }
}
