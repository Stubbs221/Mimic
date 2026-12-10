//
//  AIUsageCoordinatorTests.swift
//  MimicAppTests
//
//  Created by Василий Маслов on 05.10.2026.
import AppKit
import ApplicationServices
import Foundation
import SwiftUI
import Testing
import MimicCore
import Combine
import Observation
@testable import Mimic

@MainActor
private final class UsageClock {
    var date = Date(timeIntervalSince1970: 1000)
}
@MainActor private final class UsageObservationCount {
    var value = 0
}
@MainActor
private final class UsageAdapterFixture: AIUsageFetching {
    let provider: AIProvider
    var generation = "account-1"
    var requests = 0
    var result: Result<AIUsageSnapshot, AIUsageError>?
    var acquiredRevision: String?
    var pendingGenerations: [String] = []
    var pending: [CheckedContinuation<AIUsageFetchResult, any Error>] = []
    init(_ provider: AIProvider) { self.provider = provider }
    func revision() -> String { self.generation }
    func fetch(manual: Bool) async throws -> AIUsageFetchResult {
        self.requests += 1
        if let acquiredRevision { self.generation = acquiredRevision }
        if let result { return AIUsageFetchResult(snapshot: try result.get(), revision: self.generation) }
        return try await withCheckedThrowingContinuation { self.pendingGenerations.append(self.generation); self.pending.append($0) }
    }
    func complete(_ value: AIUsageSnapshot) { self.pending.removeFirst().resume(returning: AIUsageFetchResult(snapshot: value, revision: self.pendingGenerations.removeFirst())) }
    func fail(_ error: AIUsageError) {
        self.pendingGenerations.removeFirst()
        self.pending.removeFirst().resume(throwing: error)
    }
}
@MainActor
private struct UsageCoordinatorFixture {
    let suite = "AIUsage-" + UUID().uuidString
    let defaults: UserDefaults
    let clock = UsageClock()
    let codex = UsageAdapterFixture(.codex), claude = UsageAdapterFixture(.claude)
    let coordinator: AIUsageCoordinator
    init(scanUsage: (() async -> AIUsageScanResult)? = nil) throws {
        self.defaults = try #require(UserDefaults(suiteName: self.suite))
        let clock = self.clock
        self.coordinator = AIUsageCoordinator(defaults: self.defaults, adapters: [self.codex, self.claude], scanUsage: scanUsage, clock: { clock.date })
    }
    func snapshot(_ provider: AIProvider = .codex, account: String = "account-1", reset: Date? = nil) -> AIUsageSnapshot {
        AIUsageSnapshot(provider: provider, accountID: account, plan: provider == .codex ? "pro" : "pro", windows: [.init(period: .session, usedPercent: 10, resetsAt: reset), .init(period: .weekly, usedPercent: 25, resetsAt: reset)], fetchedAt: self.clock.date)
    }
    func cleanup() { self.coordinator.stop(); self.defaults.removePersistentDomain(forName: self.suite) }
}

@Suite(.serialized, .timeLimit(.minutes(1))) @MainActor
struct AIUsageCoordinatorTests {
    @Test func panelSnapshotPreservesMeasuredBalanceAndDropsExpiredForecast() async throws {
        let date = Date(timeIntervalSince1970: 1000)
        let f = try UsageCoordinatorFixture(scanUsage: {
            .init(activity: nil, histories: [.codex: [.init(date: date, tokens: 0)]])
        })
        defer { f.cleanup() }
        let reset = date.addingTimeInterval(360)
        f.codex.result = .success(.init(provider: .codex, accountID: "private-account-fixture", plan: "Pro",
                                       windows: [.init(period: .weekly, usedPercent: 60, resetsAt: reset, duration: 600)], fetchedAt: date))
        await f.coordinator.tick()
        try await self.wait { f.coordinator.refreshing.isEmpty }
        let ready = try #require(f.coordinator.panelUsage["providers"].array?.first)
        let window = try #require(ready["windows"].array?.first)
        #expect(ready["showsTrend"] == .bool(true))
        #expect(ready["today"] == .number(0))
        #expect(window["tick"] == .number(0.6))
        #expect(window["fraction"] == .number(0.4))
        #expect(!String(decoding: try JSONEncoder().encode(f.coordinator.panelUsage), as: UTF8.self).contains("private-account-fixture"))

        f.clock.date = reset
        f.codex.result = .failure(.network)
        await f.coordinator.tick()
        try await self.wait { f.coordinator.refreshing.isEmpty }
        let stale = try #require(f.coordinator.panelUsage["providers"].array?.first?["windows"].array?.first)
        #expect(stale["stale"] == .bool(true) && stale["tick"] == .null)
        #expect(stale["fraction"] == .number(0.4) && stale["symbol"] == .null)
    }

    @Test func unknownSessionDoesNotTurnTwoWindowsIntoAWeeklyChart() {
        let now = Date(timeIntervalSince1970: 1000)
        let snapshot = AIUsageSnapshot(provider: .codex, accountID: "fixture", plan: nil,
                                       windows: [.init(period: .session, usedPercent: nil), .init(period: .weekly, usedPercent: 10)],
                                       fetchedAt: now)
        let summary = AICompactProviderSummary(provider: .codex, snapshot: snapshot, error: nil, refreshing: false, now: now)
        #expect(summary.windows.count == 1 && !summary.showsTrend)
    }

    @Test func identicalScanDoesNotPublishHistoriesAgain() async throws {
        let points = [AIUsageDailyPoint(date: Date(timeIntervalSince1970: 1000), tokens: 1234)]
        let f = try UsageCoordinatorFixture(scanUsage: { .init(activity: nil, histories: [.codex: points], unknownModels: [.codex: ["fixture-model"]]) }); defer { f.cleanup() }
        f.codex.result = .success(f.snapshot())
        await f.coordinator.tick(); try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.coordinator.histories[.codex] == points && f.coordinator.unknownModels[.codex] == ["fixture-model"])
        let histories = UsageObservationCount(), unknown = UsageObservationCount()
        withObservationTracking { _ = f.coordinator.histories } onChange: { MainActor.assumeIsolated { histories.value += 1 } }
        withObservationTracking { _ = f.coordinator.unknownModels } onChange: { MainActor.assumeIsolated { unknown.value += 1 } }
        await f.coordinator.tick()
        #expect(histories.value == 0 && unknown.value == 0)
    }
    @Test func timeTickDoesNotInvalidateSettingsOrHistoryReaders() async throws {
        let points = [AIUsageDailyPoint(date: Date(timeIntervalSince1970: 1000), tokens: 1234)]
        let f = try UsageCoordinatorFixture(scanUsage: { .init(activity: nil, histories: [.codex: points]) }); defer { f.cleanup() }
        f.codex.result = .success(f.snapshot())
        await f.coordinator.tick(); try await self.wait { f.coordinator.refreshing.isEmpty }
        let time = UsageObservationCount(), settings = UsageObservationCount(), history = UsageObservationCount()
        withObservationTracking { _ = f.coordinator.currentDate } onChange: { MainActor.assumeIsolated { time.value += 1 } }
        withObservationTracking { _ = f.coordinator.settings } onChange: { MainActor.assumeIsolated { settings.value += 1 } }
        withObservationTracking { _ = f.coordinator.histories } onChange: { MainActor.assumeIsolated { history.value += 1 } }
        f.clock.date.addTimeInterval(10); await f.coordinator.tick()
        #expect(time.value == 1 && settings.value == 0 && history.value == 0)
    }
    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 1000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        Issue.record("Usage fixture did not settle")
    }
    @Test
    func coalescingFreshnessAndPersistence() async throws {
        let f = try UsageCoordinatorFixture(); defer { f.cleanup() }
        f.coordinator.refresh(provider: .codex)
        f.coordinator.refresh(provider: .codex, manual: true)
        try await self.wait { f.codex.pending.count == 1 }
        #expect(f.codex.requests == 1)
        f.codex.complete(f.snapshot())
        try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.coordinator.percentage == "75%")
        f.coordinator.setPreference(.session, for: .codex)
        #expect(f.coordinator.percentage == "90%")
        f.coordinator.record(.init(provider: .codex, date: f.clock.date))
        let restart = AIUsageCoordinator(defaults: f.defaults, adapters: [], clock: { f.clock.date })
        #expect(restart.settings.codex == .session && restart.activeProvider == .codex)
        #expect(restart.snapshots.isEmpty && restart.percentage == "—")
        let saved = try #require(f.defaults.data(forKey: "ai.usage.settings"))
        let json = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        #expect(Set(json.keys) == ["lastProvider", "lastActivity", "codex", "claude"])
        f.clock.date = f.clock.date.addingTimeInterval(300)
        f.codex.result = .failure(.network); f.claude.result = .failure(.authentication)
        await f.coordinator.tick()
        try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.coordinator.percentage == "—" && f.coordinator.snapshots[.codex] != nil)
    }
    @Test func acceptsRevisionAcquiredDuringFetchAndReplacesAccount() async throws {
        let fixture = try UsageCoordinatorFixture(); defer { fixture.cleanup() }
        fixture.codex.acquiredRevision = "account-2"
        fixture.codex.result = .success(fixture.snapshot(account: "account-2"))
        fixture.coordinator.refresh(provider: .codex)
        try await self.wait { !fixture.coordinator.refreshing.contains(.codex) }
        #expect(fixture.coordinator.snapshots[.codex]?.accountID == "account-2")
        #expect(fixture.codex.requests == 1)
    }

    @Test
    func accountChangeRejectsLateResponsesAndSameRevisionCancellation() async throws {
        let f = try UsageCoordinatorFixture(); defer { f.cleanup() }
        f.coordinator.refresh(provider: .codex)
        try await self.wait { f.codex.pending.count == 1 }
        f.codex.generation = "account-2"
        f.coordinator.refresh(provider: .codex)
        try await self.wait { f.codex.pending.count == 2 }
        f.codex.complete(f.snapshot(account: "account-1"))
        await Task.yield()
        #expect(f.coordinator.snapshots[.codex] == nil && f.coordinator.refreshing.contains(.codex))
        f.codex.complete(f.snapshot(account: "account-2"))
        try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.coordinator.snapshots[.codex]?.accountID == "account-2")
        f.coordinator.refresh(provider: .codex, manual: true)
        try await self.wait { f.codex.pending.count == 1 }
        f.coordinator.sleep(); f.coordinator.wake()
        f.claude.result = .failure(.authentication)
        await f.coordinator.tick()
        try await self.wait { f.codex.pending.count == 2 }
        f.codex.complete(f.snapshot(account: "old-after-sleep"))
        await Task.yield()
        #expect(f.coordinator.refreshing.contains(.codex))
        f.codex.complete(f.snapshot(account: "account-2"))
        try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.coordinator.snapshots[.codex]?.accountID == "account-2")
    }
    @Test
    func loginReplacementImmediatelyClearsPreviousValues() async throws {
        let f = try UsageCoordinatorFixture(); defer { f.cleanup() }
        f.codex.result = .success(f.snapshot()); f.claude.result = .failure(.authentication)
        await f.coordinator.tick(); try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.coordinator.percentage == "75%")
        f.codex.generation = "signed-out"; f.codex.result = .failure(.authentication)
        await f.coordinator.tick()
        #expect(f.coordinator.snapshots[.codex] == nil && f.coordinator.percentage == "—")
        try await self.wait { f.coordinator.refreshing.isEmpty }
    }
    @Test
    func accountReplacedDuringSleepClearsValuesBeforeWakeRefresh() async throws {
        let f = try UsageCoordinatorFixture(); defer { f.cleanup() }
        f.codex.result = .success(f.snapshot()); f.claude.result = .failure(.authentication)
        await f.coordinator.tick(); try await self.wait { f.coordinator.refreshing.isEmpty }
        f.coordinator.sleep(); f.codex.generation = "account-2"
        f.codex.result = .success(f.snapshot(account: "account-2"))
        f.coordinator.wake()
        #expect(f.coordinator.percentage == "—" && f.coordinator.snapshots[.codex] == nil)
        try await self.wait { f.coordinator.snapshots[.codex]?.accountID == "account-2" }
    }
    @Test
    func retryAfterSurvivesManualRefreshAndWake() async throws {
        let f = try UsageCoordinatorFixture(); defer { f.cleanup() }
        let retry = f.clock.date.addingTimeInterval(600)
        f.codex.result = .failure(.rateLimited(retryAt: retry)); f.claude.result = .failure(.authentication)
        await f.coordinator.tick(); try await self.wait { f.coordinator.refreshing.isEmpty }
        f.coordinator.refreshAll(); f.coordinator.sleep(); f.coordinator.wake()
        await f.coordinator.tick(); await Task.yield()
        #expect(f.codex.requests == 1 && f.coordinator.nextRefresh[.codex] == retry)
        f.clock.date = retry
        await f.coordinator.tick(); try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.codex.requests == 2)
    }
    @Test
    func networkBackoffAndResetRefetchWithoutInventingFullQuota() async throws {
        let f = try UsageCoordinatorFixture(); defer { f.cleanup() }
        f.codex.result = .failure(.timeout); f.claude.result = .failure(.authentication)
        await f.coordinator.tick(); try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.coordinator.nextRefresh[.codex] == f.clock.date.addingTimeInterval(300))
        f.clock.date = f.clock.date.addingTimeInterval(300)
        f.codex.result = .failure(.network)
        await f.coordinator.tick(); try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.coordinator.nextRefresh[.codex] == f.clock.date.addingTimeInterval(600))
        let reset = f.clock.date.addingTimeInterval(5)
        f.codex.result = .success(f.snapshot(reset: reset)); f.coordinator.refresh(provider: .codex, manual: true)
        try await self.wait { f.coordinator.refreshing.isEmpty }
        f.clock.date = reset; f.codex.result = .failure(.network)
        await f.coordinator.tick()
        #expect(f.coordinator.percentage == "—")
        try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.coordinator.snapshots[.codex]?.window(.weekly)?.remainingPercent == 75)
    }
    @Test
    func alreadyElapsedResetInSuccessfulResponseDoesNotPollEveryTick() async throws {
        let f = try UsageCoordinatorFixture(); defer { f.cleanup() }
        f.codex.result = .success(f.snapshot(reset: f.clock.date.addingTimeInterval(-1)))
        f.claude.result = .failure(.authentication)
        await f.coordinator.tick(); try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.coordinator.percentage == "—")
        f.clock.date.addTimeInterval(10)
        await f.coordinator.tick()
        #expect(f.codex.requests == 1)
    }
    @Test
    func globalAndEphemeralActivitySelectTheLastAgent() async throws {
        let f = try UsageCoordinatorFixture(); defer { f.cleanup() }
        f.codex.result = .success(f.snapshot()); f.claude.result = .success(f.snapshot(.claude))
        await f.coordinator.tick(); try await self.wait { f.coordinator.refreshing.isEmpty }
        f.coordinator.record(.init(provider: .claude, date: f.clock.date))
        try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.coordinator.activeProvider == .claude && f.coordinator.percentage == "90%")
        f.coordinator.record(.init(provider: .codex, date: f.clock.date.addingTimeInterval(-1)))
        #expect(f.coordinator.activeProvider == .claude)
        f.clock.date = f.clock.date.addingTimeInterval(1)
        f.coordinator.record(.init(provider: .codex, date: f.clock.date))
        #expect(f.coordinator.activeProvider == .codex && f.coordinator.percentage == "75%")
        f.coordinator.setFallback(.claude)
        #expect(f.coordinator.activeProvider == .codex)
    }
    @Test
    func inactiveInstalledProviderIsCompactAndNeverPeriodicallyFetched() async throws {
        let f = try UsageCoordinatorFixture(); defer { f.cleanup() }
        f.codex.result = .success(f.snapshot()); f.claude.result = .success(f.snapshot(.claude))
        #expect(f.coordinator.isExpanded(.codex) && !f.coordinator.isExpanded(.claude))
        await f.coordinator.tick(); try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.codex.requests == 1 && f.claude.requests == 0)
        f.clock.date.addTimeInterval(300)
        await f.coordinator.tick(); try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.codex.requests == 2 && f.claude.requests == 0)
        f.coordinator.toggleProvider(.claude)
        #expect(f.coordinator.isExpanded(.claude))
        try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.claude.requests == 1)
        f.clock.date.addTimeInterval(300)
        await f.coordinator.tick(); try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.claude.requests == 1)
        f.coordinator.refreshVisible(); try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.claude.requests == 2)
        f.coordinator.panelDidClose()
        #expect(f.coordinator.isExpanded(.codex) && !f.coordinator.isExpanded(.claude))
        f.coordinator.refreshVisible(); try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.claude.requests == 2)
    }
    @Test
    func newInferenceOverridesDisclosureAndRestartsWithLastAgent() async throws {
        let f = try UsageCoordinatorFixture(); defer { f.cleanup() }
        f.codex.result = .success(f.snapshot()); f.claude.result = .success(f.snapshot(.claude))
        f.coordinator.toggleProvider(.codex)
        #expect(!f.coordinator.isExpanded(.codex))
        f.coordinator.record(.init(provider: .claude, date: f.clock.date))
        try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.coordinator.isExpanded(.claude) && !f.coordinator.isExpanded(.codex) && f.claude.requests == 1)
        let restart = AIUsageCoordinator(defaults: f.defaults, adapters: [], clock: { f.clock.date })
        #expect(restart.activeProvider == .claude && restart.isExpanded(.claude) && !restart.isExpanded(.codex))
        f.clock.date.addTimeInterval(300)
        await f.coordinator.tick(); try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.claude.requests == 2 && f.codex.requests == 0)
        f.coordinator.sleep(); f.coordinator.wake()
        try await self.wait { f.coordinator.refreshing.isEmpty && f.claude.requests == 3 }
        #expect(f.codex.requests == 0)
    }
    @Test
    func disclosureAndRepeatedTicksRespectNetworkBackoff() async throws {
        let f = try UsageCoordinatorFixture(); defer { f.cleanup() }
        f.codex.result = .failure(.network)
        await f.coordinator.tick(); try await self.wait { f.coordinator.refreshing.isEmpty }
        f.coordinator.toggleProvider(.codex); f.coordinator.toggleProvider(.codex)
        f.coordinator.detailsOpened()
        await f.coordinator.tick()
        #expect(f.codex.requests == 1 && f.claude.requests == 0)
        f.clock.date.addTimeInterval(30)
        await f.coordinator.tick(); try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.codex.requests == 1 && f.claude.requests == 0)
        f.clock.date.addTimeInterval(270)
        await f.coordinator.tick(); try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.codex.requests == 2 && f.claude.requests == 0)
    }
    @Test
    func renderForecastAndTrendWithInactiveClaude() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AIUsageForecastRender-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = try #require(AIUsageDecoder.date("2026-10-05T08:32:00Z"))
        let daily = (0...30).map { AIUsageDailyPoint(date: now.addingTimeInterval(Double(-30 + $0) * 86400), tokens: $0.isMultiple(of: 4) ? 0 : ($0 * $0 + 20) * 10000) }
        let points = AIUsageHistory.points(daily: daily, now: now)
        let f = try UsageCoordinatorFixture(scanUsage: { AIUsageScanResult(activity: nil, histories: [.codex: points]) }); defer { f.cleanup() }
        f.clock.date = now
        f.codex.result = .success(AIUsageSnapshot(provider: .codex, accountID: "fixture", plan: "pro", windows: [
            .init(period: .session, usedPercent: 10, resetsAt: now.addingTimeInterval(14400), duration: 18000),
            .init(period: .weekly, usedPercent: 38, resetsAt: now.addingTimeInterval(420000), duration: 604800)
        ], fetchedAt: now))
        await f.coordinator.tick(); try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.claude.requests == 0 && f.coordinator.histories[.codex]?.count == 31)
        let model = TaskCoordinator(directory: directory, defaults: f.defaults)
        model.toggleSection(.usage)
        let output = ProcessInfo.processInfo.environment["MIMIC_USAGE_PREVIEW_DIR"].map { URL(fileURLWithPath: $0) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let view = NSHostingView(rootView: AIUsageSection(model: model, usage: f.coordinator).padding().frame(width: 440).background(Color(nsColor: .windowBackgroundColor)))
            view.appearance = NSAppearance(named: name)
            view.frame = NSRect(x: 0, y: 0, width: 440, height: view.fittingSize.height)
            view.layoutSubtreeIfNeeded()
            #expect(view.fittingSize.width <= 440 && view.fittingSize.height < 660)
            #expect(f.coordinator.isExpanded(.codex) && !f.coordinator.isExpanded(.claude))
            if let output {
                let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try #require(bitmap.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent("forecast-" + name.rawValue + ".png"))
            }
        }
    }
    @Test
    func statusButtonPreservesIconMarkersAndFullAccessibility() async throws {
        let f = try UsageCoordinatorFixture(); defer { f.cleanup() }
        f.codex.result = .success(f.snapshot(reset: f.clock.date.addingTimeInterval(900)))
        f.coordinator.refresh(provider: .codex); try await self.wait { f.coordinator.refreshing.isEmpty }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        defer { NSStatusBar.system.removeStatusItem(item) }
        let button = try #require(item.button)
        for marker in StatusIcon.Marker.allCases {
            AIUsageStatusPresentation.apply(button: button, usage: f.coordinator, marker: marker, health: "fixture-status")
            #expect(button.title == " 75%" && button.imagePosition == .imageLeading)
            #expect(button.image?.isTemplate == true && button.image?.size.width == 20)
            #expect(button.toolTip?.contains("Codex") == true && button.toolTip?.contains("pro") == true)
            #expect((button.accessibilityValue() as? String)?.contains("75%") == true)
        }
        #expect(item.length == NSStatusItem.variableLength)
    }
    @Test
    func usageSectionUsesExistingSingleExpansionAndSettingsPersist() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AIUsagePanel-" + UUID().uuidString)
        let f = try UsageCoordinatorFixture(); defer { f.cleanup(); try? FileManager.default.removeItem(at: directory) }
        let model = TaskCoordinator(directory: directory, defaults: f.defaults)
        model.toggleSection(.usage)
        #expect(model.expandedSection == .usage && model.panelScrollTarget == "section.usage")
        model.toggleSettings()
        #expect(model.panelPage == .settings)
        model.toggleSection(.usage); model.toggleSection(.usage)
        #expect(model.expandedSection == nil)
        #expect(model.aiUsage.refreshing.isEmpty) // Constructing views/models never starts live queries.
    }
    @Test
    func renderUsageDetailsWithMissingDataAndStaleValuesInEveryTheme() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AIUsageRender-" + UUID().uuidString)
        let f = try UsageCoordinatorFixture(); defer { f.cleanup(); try? FileManager.default.removeItem(at: directory) }
        let model = TaskCoordinator(directory: directory, defaults: f.defaults)
        f.codex.result = .success(f.snapshot()); f.claude.result = .failure(.authentication)
        await f.coordinator.tick(); try await self.wait { f.coordinator.refreshing.isEmpty }
        model.toggleSection(.usage)
        let output = ProcessInfo.processInfo.environment["MIMIC_USAGE_PREVIEW_DIR"].map { URL(fileURLWithPath: $0) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        for state in ["fresh", "stale"] {
            if state == "stale" {
                f.clock.date.addTimeInterval(301); f.codex.result = .failure(.network)
                await f.coordinator.tick(); try await self.wait { f.coordinator.refreshing.isEmpty }
                #expect(f.coordinator.percentage == "—" && f.coordinator.snapshots[.codex] != nil)
            }
            let themes: [(PanelAppearance, ColorScheme)] = [(.tileGrid, .light), (.tileGrid, .dark), (.windows95, .light), (.windowsXP, .light)]
            for (appearance, scheme) in themes {
                let root = AIUsageSection(model: model, usage: f.coordinator, showsHeader: false)
                    .padding(12).frame(width: 440)
                    .modifier(PanelCardBackground(block: .ai, usesUsageCardFrame: true))
                    .environment(\.mimicPanelAppearance, appearance).environment(\.colorScheme, scheme)
                let view = NSHostingView(rootView: root)
                view.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                view.frame = NSRect(x: 0, y: 0, width: 440, height: view.fittingSize.height)
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(2))
                #expect(view.fittingSize.width <= 440)
                #expect(view.fittingSize.height > 100 && view.fittingSize.height < 660)
                if let output {
                    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    try #require(bitmap.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent(state + "-\(appearance.rawValue)-\(scheme).png"))
                }
            }
        }
    }
    @Test func usageWithoutMeasurementsRendersEmptyLoadingAndErrorInEveryTheme() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AIUsageEmpty-" + UUID().uuidString)
        let f = try UsageCoordinatorFixture(scanUsage: { .init(activity: nil, histories: [:]) })
        let model = TaskCoordinator(directory: directory, defaults: f.defaults, usageCoordinator: f.coordinator)
        defer { f.cleanup(); try? FileManager.default.removeItem(at: directory) }
        let output = ProcessInfo.processInfo.environment["MIMIC_AI_STATE_RENDER_DIR"].map { URL(fileURLWithPath: $0) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        let themes: [(String, PanelAppearance, ColorScheme)] = [("bLight", .tileGrid, .light), ("bDark", .tileGrid, .dark),
                                                               ("windows95", .windows95, .light), ("windowsXP", .windowsXP, .light)]
        func render(_ state: String, compactText: String) throws {
            let summary = f.coordinator.compactSummary(for: .codex)
            #expect(summary.emptyStatus == compactText && summary.windows.isEmpty && !summary.showsTrend)
            for (name, appearance, scheme) in themes {
                for (size, width) in [("Mini", CGFloat(258)), ("Full", 528), ("Extended", 420)] {
                    let isExtended = size == "Extended"
                    let content = isExtended
                        ? AnyView(AIUsageSection(model: model, usage: f.coordinator, showsHeader: false))
                        : AnyView(AICompactProviders(usage: f.coordinator, full: size == "Full", open: {}))
                    let root = content.padding(12).frame(width: width, height: isExtended ? nil : 160, alignment: .topLeading)
                        .modifier(PanelCardBackground(block: .ai, usesUsageCardFrame: true))
                        .environment(\.mimicPanelAppearance, appearance).environment(\.colorScheme, scheme).environment(\.mimicTextScale, 1)
                    let view = NSHostingView(rootView: root)
                    view.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                    let measured = view.fittingSize
                    #expect(measured.width == width)
                    #expect(isExtended ? (100...660).contains(measured.height) : measured.height == 160)
                    view.frame = CGRect(origin: .zero, size: measured)
                    view.layoutSubtreeIfNeeded()
                    if let output {
                        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        let png = try #require(bitmap.representation(using: .png, properties: [:]))
                        try png.write(to: output.appendingPathComponent("\(name)-\(size)-\(state).png"))
                    }
                    print("PASS AI macOS \(name) \(size) at 100% \(state)")
                }
            }
        }
        try render("empty", compactText: text("usage.unavailable"))
        await f.coordinator.tick()
        try await self.wait { f.codex.pending.count == 1 }
        defer { if !f.codex.pending.isEmpty { f.codex.fail(.network) } }
        #expect(f.coordinator.refreshing.contains(.codex))
        try render("loading", compactText: text("usage.refreshing"))
        f.codex.fail(.network)
        try await self.wait { f.coordinator.refreshing.isEmpty }
        #expect(f.coordinator.errors[.codex] == .network)
        try render("error", compactText: text("usage.compact.error.network"))
    }

    // MARK: - Native chart activation

    /// One AppKit process owns one scenario, so it can run the native window/AX lifecycle in isolation.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIMIC_TREND_AX_FIXTURE"] != nil))
    func trendButtonOpensThroughAXAndKeyboard() async throws {
        let variant = try #require(ProcessInfo.processInfo.environment["MIMIC_TREND_AX_FIXTURE"])
        let fields = variant.split(separator: ":").map(String.init)
        let themes: [String: (name: String, appearance: PanelAppearance, scheme: ColorScheme)] = [
            "bLight": ("B Light", .tileGrid, .light), "bDark": ("B Dark", .tileGrid, .dark),
            "windows95": ("Win95", .windows95, .light), "windowsXP": ("XP", .windowsXP, .light)
        ]
        try #require(fields.count == 2, "Expected theme:layout, for example bLight:Mini")
        let (name, appearance, scheme) = try #require(themes[fields[0]])
        let layout = fields[1]
        try #require(["Mini", "Full", "Extended"].contains(layout))
        _ = NSApplication.shared
        let activation = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        NSApp.finishLaunching()
        defer { NSApp.setActivationPolicy(activation) }

        let now = Date(timeIntervalSince1970: 1000)
        let points = AIUsageHistory.points(daily: [.init(date: now, tokens: 779300000)], now: now)
        var scans = 0
        let fixture = try UsageCoordinatorFixture(scanUsage: {
            scans += 1
            return .init(activity: nil, histories: [.codex: points])
        })
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AIUsageTrendAccessibility-" + UUID().uuidString)
        defer { fixture.cleanup(); try? FileManager.default.removeItem(at: directory) }
        fixture.codex.result = .success(.init(provider: .codex, accountID: "fixture", plan: "pro",
                                             windows: [.init(period: .weekly, usedPercent: 25)], fetchedAt: now))
        await fixture.coordinator.tick()
        try await self.wait { fixture.coordinator.refreshing.isEmpty }
        try #require(fixture.coordinator.histories[.codex]?.count == 31)
        let model = TaskCoordinator(directory: directory, defaults: fixture.defaults, usageCoordinator: fixture.coordinator)
        let size = layout == "Mini" ? CGSize(width: 258, height: 160)
            : layout == "Full" ? CGSize(width: 528, height: 160) : CGSize(width: 420, height: 490)
        let content: AnyView = layout == "Extended"
            ? AnyView(AIUsageSection(model: model, usage: fixture.coordinator, showsHeader: false))
            : AnyView(AICompactProviders(usage: fixture.coordinator, full: layout == "Full", open: {}))
        let host = NSHostingView(rootView: content.padding(12).frame(width: size.width, height: size.height, alignment: .topLeading)
            .environment(\.mimicTextScale, 1).environment(\.mimicPanelAppearance, appearance).environment(\.colorScheme, scheme))
        let window = MimicPopover(contentRect: NSRect(origin: CGPoint(x: 300, y: 300), size: size),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = host
        defer { AIUsageTrendPopoverController.dismissAll(); window.orderOut(nil) }

        // Publish a key window and give SwiftUI a turn to expose its accessibility tree.
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        try #require(window.isKeyWindow)
        let app = AXUIElementCreateApplication(getpid())
        let identifier = layout == "Extended" ? "usage.trend.open.codex" : "usage.compact.trend.codex"
        let button = try #require(self.findTrendAX(app, identifier: identifier), "\(name) \(layout)")
        #expect(self.trendAXValue(button, kAXRoleAttribute) as? String == kAXButtonRole)
        let label = self.trendAXValue(button, kAXTitleAttribute) as? String ?? self.trendAXValue(button, kAXDescriptionAttribute) as? String
        #expect(label == text("usage.trend.open"))
        let readout = self.trendAXValue(button, kAXValueAttribute) as? String
        #expect(readout?.contains(779300000.formatted()) == true)

        for key in [TrendActivationKey.return, .space] {
            window.makeKeyAndOrderFront(nil)
            try #require(AXUIElementSetAttributeValue(button, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success)
            // SwiftUI reconciles its key view on the run loop after AX focus changes.
            try await Task.sleep(for: .milliseconds(45))
            #expect((self.trendAXValue(button, kAXFocusedAttribute) as? Bool) == true)
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                window.sendEvent(try self.trendKey(type, code: key.code, characters: key.characters, window: window))
            }
            try await self.checkTrendOpenedAndDismiss(window: window, path: "\(name) \(layout) \(key.rawValue)")
        }
        #expect(AXUIElementPerformAction(button, kAXPressAction as CFString) == .success)
        try await self.checkTrendOpenedAndDismiss(window: window, path: "\(name) \(layout) AXPress")
        #expect(fixture.codex.requests == 1 && fixture.claude.requests == 0 && scans == 1)

    }

    private enum TrendActivationKey: String {
        case `return` = "Return"
        case space = "Space"

        var code: UInt16 { self == .return ? 36 : 49 }
        var characters: String { self == .return ? "\r" : " " }
    }

    private func checkTrendOpenedAndDismiss(window: NSWindow, path: String) async throws {
        try await self.wait { NSApp.windows.contains { AIUsageTrendPopoverController.owns($0) && $0.isVisible } }
        let detail = try #require(NSApp.windows.first { AIUsageTrendPopoverController.owns($0) && $0.isVisible }, Comment(rawValue: path))
        #expect(window.isVisible)
        AIUsageTrendPopoverController.dismissAll()
        #expect(!AIUsageTrendPopoverController.owns(detail) && window.isVisible)
        print("PASS \(path) at 100%")
    }

    private func trendKey(_ type: NSEvent.EventType, code: UInt16, characters: String, window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                     context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                     isARepeat: false, keyCode: code))
    }

    private func trendAXValue(_ node: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func findTrendAX(_ node: AXUIElement, identifier: String, depth: Int = 0) -> AXUIElement? {
        guard depth < 30 else { return nil }
        if self.trendAXValue(node, kAXIdentifierAttribute) as? String == identifier { return node }
        let attribute = depth == 0 ? kAXWindowsAttribute : kAXChildrenAttribute
        for child in self.trendAXValue(node, attribute) as? [AXUIElement] ?? [] {
            if let match = self.findTrendAX(child, identifier: identifier, depth: depth + 1) { return match }
        }
        return nil
    }

}
