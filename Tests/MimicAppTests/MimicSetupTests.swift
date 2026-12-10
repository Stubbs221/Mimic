//
//  MimicSetupTests.swift
//  MimicAppTests
//
//  Created by Василий Маслов on 04.10.2026.
import AppKit
import Foundation
import SwiftUI
import Testing
import MimicCore
@testable import Mimic

@MainActor private final class SetupSystemFixture: MimicSetupSystem {
    var loginStatus = "setup.disabled"
    var rejectLogin = false
    var notificationResult = "setup.denied"
    var loginRequests: [Bool] = []
    func setLogin(enabled: Bool) async throws {
        self.loginRequests.append(enabled)
        if self.rejectLogin { throw MimicBridgeError.unavailable }
        self.loginStatus = enabled ? "setup.approval" : "setup.disabled"
    }
    func notifications(enabled: Bool) async -> String { enabled ? self.notificationResult : "setup.disabled" }
}
@MainActor struct MimicSetupTests {
    @Test func defaultsSkipAndDeniedPermissionsDoNotBlockCompletion() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "MimicSetupTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let model = TaskCoordinator(directory: root, defaults: defaults)
        let system = SetupSystemFixture()
        let setup = MimicSetupModel(model: model, defaults: defaults, home: root.appendingPathComponent("codex"), system: system, codex: nil)
        #expect(setup.autoOpen && setup.login && setup.notify)
        #expect(!setup.canContinue)
        let project = ProjectContext(path: "/tmp/setup project", branch: "branch", commit: "sha")
        model.projects = [project]; model.selectedProjectPath = project.path
        #expect(!setup.canContinue)
        model.activeProfile = try Profile11Fixture.snapshot(directory: root)
        #expect(setup.canContinue)
        setup.next(); await setup.connect()
        #expect(setup.statuses["setup.codex"] == "setup.codex.missing")
        setup.next(skip: true); #expect(setup.step == .ci && !setup.canContinue)
        setup.next(skip: true)
        #expect(setup.step == .options)
        await setup.apply()
        #expect(setup.finished && setup.step == .result)
        #expect(setup.statuses["setup.login"] == "setup.approval")
        #expect(setup.statuses["setup.notify"] == "setup.denied")
        #expect(setup.statuses["setup.claude"] == "setup.skipped" && setup.statuses["setup.openCode"] == "setup.skipped")
        #expect(!defaults.bool(forKey: "setupNotifications"))
        #expect(defaults.bool(forKey: "setupNotificationChoice"))
        #expect(try MimicSetupRules.contains(project: project.path, home: root.appendingPathComponent("codex")))
        #expect(model.records.isEmpty)
        #expect(!setup.report.contains(project.path))
        await setup.uninstall()
        #expect(try !MimicSetupRules.contains(project: project.path, home: root.appendingPathComponent("codex")))
        #expect(system.loginRequests == [true, false])
    }
    @Test func loginFailureAndRuleFailureAreIndependentAndRetryable() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "MimicSetupTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let model = TaskCoordinator(directory: root, defaults: defaults)
        let project = ProjectContext(path: "/tmp/unsafe\nproject", branch: "branch", commit: "sha")
        model.projects = [project]; model.selectedProjectPath = project.path
        let system = SetupSystemFixture(); system.rejectLogin = true; system.notificationResult = "setup.enabled"
        let setup = MimicSetupModel(model: model, defaults: defaults, home: root.appendingPathComponent("codex"), system: system, codex: nil)
        await setup.apply()
        #expect(setup.finished)
        #expect(setup.statuses["setup.autoOpen"] == "setup.rules.failed")
        #expect(setup.statuses["setup.login"] == "setup.login.failed")
        #expect(setup.statuses["setup.notify"] == "setup.enabled")
        #expect(defaults.bool(forKey: "setupNotifications"))
        #expect(model.records.isEmpty)
    }
    @Test func serviceTabsPreserveDraftsAndContinueAfterOneSavedConnection() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "MimicSetupTabs-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let connection = JenkinsConnection(id: UUID(), baseURL: URL(string: "https://jenkins.example.com")!, username: "fixture")
        defaults.set(try JSONEncoder().encode(connection), forKey: "jenkinsConnection")
        let model = TaskCoordinator(directory: root, defaults: defaults)
        let setup = MimicSetupModel(model: model, defaults: defaults, home: root, system: SetupSystemFixture(), codex: nil)
        setup.step = .agents
        setup.agent = .glm
        setup.openCodeStatus = "opencode.settings.copied"
        setup.agent = .claude
        model.aiSettings.settings.claudeModel = "fixture-model"
        setup.next()
        #expect(setup.step == .ci && setup.canContinue)
        model.ciSettings.enteredToken = "unsaved-fixture"
        setup.ciService = .jenkins
        #expect(model.ciSettings.enteredToken == "unsaved-fixture" && !setup.canContinue)
        setup.back()
        #expect(setup.agent == .claude && setup.openCodeStatus == "opencode.settings.copied")
        #expect(model.aiSettings.settings.claudeModel == "fixture-model")
        setup.next()
        #expect(setup.ciService == .jenkins)
        setup.next(skip: true)
        #expect(setup.step == .options && model.ciSettings.enteredToken.isEmpty)
        #expect(setup.statuses["setup.gitlab"] == "setup.skipped" && setup.statuses["setup.jenkins"] == "setup.connected")
        #expect(!setup.report.contains("unsaved-fixture"))
    }

    @Test func wizardRendersAllStepsAndServiceTabsInFourThemes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "MimicSetupArtwork-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let model = TaskCoordinator(directory: root, defaults: defaults)
        model.aiUsage.stop()
        model.motionSettings.reduceMotionOverride = true
        let project = ProjectContext(path: root.appendingPathComponent("Mobile Application Infrastructure and Development Checkout").path)
        model.projects = [project]; model.selectedProjectPath = project.path
        model.activeProfile = try Profile11Fixture.snapshot(directory: root)
        let setup = MimicSetupModel(model: model, defaults: defaults, home: root, system: SetupSystemFixture(), codex: nil)
        let themes: [(String, PanelAppearance, ColorScheme)] = [
            ("b-light", .tileGrid, .light), ("b-dark", .tileGrid, .dark), ("win95", .windows95, .light), ("xp", .windowsXP, .light)
        ]
        let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MIMIC_SETUP_OUTPUT"] ?? "/private/tmp/mimic-onboarding-native")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        setup.step = .agents
        await setup.connect()
        setup.openCodeStatus = "opencode.settings.missingApp"
        setup.next(skip: true); setup.next(skip: true)
        await setup.apply()
        for (name, appearance, scheme) in themes {
            model.appearance.select(appearance)
            let views: [(String, MimicSetupModel.Step, AIProvider, MimicSetupModel.CIService)] = [
                ("project", .project, .codex, .gitlab), ("codex", .agents, .codex, .gitlab),
                ("claude", .agents, .claude, .gitlab), ("opencode", .agents, .glm, .gitlab),
                ("gitlab", .ci, .codex, .gitlab), ("jenkins", .ci, .codex, .jenkins),
                ("options", .options, .codex, .gitlab), ("result", .result, .codex, .gitlab)
            ]
            for (screen, step, agent, service) in views {
                setup.step = step; setup.agent = agent; setup.ciService = service
                let size = CGSize(width: 560, height: screen == "result" ? 520 : 600)
                let view = MimicSetupView(setup: setup, model: model, uninstallMode: false, close: {})
                    .environment(\.mimicTextScale, 1).environment(\.colorScheme, scheme)
                    .frame(width: size.width, height: size.height)
                let host = NSHostingView(rootView: view)
                let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.contentView = host
                defer { window.contentView = nil; window.close() }
                window.orderFront(nil)
                try await Task.sleep(for: .milliseconds(90))
                host.layoutSubtreeIfNeeded()
                #expect(host.fittingSize.width <= size.width + 1)
                let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                bitmap.size = size
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try #require(bitmap.representation(using: .png, properties: [:]))
                    .write(to: output.appendingPathComponent("\(name)-\(screen).png"))
            }
        }
        #expect(model.records.isEmpty && model.builds.records.isEmpty)
    }

    @Test func notificationsIgnoreHistoryAndOnlyReportNewSuccessOrFailure() throws {
        let suite = "MimicSetupNotifications-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "setupNotifications")
        var deliveries: [Bool] = []
        let notifications = MimicTaskNotifications(defaults: defaults, deliver: { _, success in deliveries.append(success) })
        var record = TaskRecord(action: .format, project: ProjectContext(path: "/tmp/fixture", branch: "branch", commit: "sha"))
        record.status = .failed
        notifications.update(records: [record], runs: [])
        #expect(deliveries.isEmpty)
        record.status = .running; notifications.update(records: [record], runs: [])
        record.status = .succeeded; notifications.update(records: [record], runs: [])
        notifications.update(records: [record], runs: [])
        #expect(deliveries == [true])
        record.status = .running; notifications.update(records: [record], runs: [])
        record.status = .cancelled; notifications.update(records: [record], runs: [])
        #expect(deliveries == [true])
        defaults.set(false, forKey: "setupNotifications")
        record.status = .failed; notifications.update(records: [record], runs: [])
        #expect(deliveries == [true])
    }

}
