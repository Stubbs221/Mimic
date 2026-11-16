// Created by Василий Маслов on 29.10.2026.
import Foundation
import Testing
@testable import MimicCore

@MainActor struct DesignSystemMigrationTests {
    @Test func removedPreferenceMovesToBWithoutTouchingLayouts() throws {
        let name = "DesignSystemMigration-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("legacy", forKey: "panelAppearance")
        let layouts = PanelLayoutStore(defaults: defaults)
        let before = layouts.load(.desktop)
        #expect(PanelAppearanceStore(defaults: defaults).selection == .tileGrid)
        #expect(defaults.string(forKey: "panelAppearance") == "tileGrid")
        #expect(layouts.load(.desktop) == before)
        #expect(PanelAppearance.allCases.map(\.rawValue) == ["tileGrid", "windows95", "windowsXP"])
    }

    @Test func oldSnapshotRewritesOnceAndRejectsAnOldWriter() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("codex-appearance.json")
        try Data(#"{"version":1,"selection":"legacy","revision":7}"#.utf8).write(to: url)
        let store = CodexPanelAppearanceStore(directory: dir, previous: .windowsXP)
        #expect(store.value.selection == .tileGrid && store.value.revision == 8 && !store.persistenceFailed)
        #expect(throws: CodexAppearanceError.self) { try store.select(.windows95, expectedRevision: 7) }
        #expect(CodexPanelAppearanceStore(directory: dir, previous: .windows95).value == store.value)
        #expect(!String(decoding: try Data(contentsOf: url), as: UTF8.self).contains("legacy"))
    }

    @Test func failedRewriteKeepsDiskAndRevisionAndAllowsRetry() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("codex-appearance.json")
        let old = Data(#"{"version":1,"selection":"legacy","revision":4}"#.utf8)
        try old.write(to: url)
        var fail = true
        let store = CodexPanelAppearanceStore(directory: dir, previous: .windowsXP) { data, destination in
            if fail { throw CocoaError(.fileWriteNoPermission) }
            try data.write(to: destination, options: .atomic)
        }
        #expect(store.persistenceFailed && store.value.selection == .tileGrid && store.value.revision == 4)
        #expect(try Data(contentsOf: url) == old)
        fail = false
        #expect(try store.select(.tileGrid, expectedRevision: 4).revision == 5)
        #expect(!store.persistenceFailed)
    }

    @Test func everySkinResolvesAllTypedRoles() {
        let tokens = PanelDesignTokens.shared
        for appearance in PanelAppearance.allCases {
            for role in PanelColorRole.allCases {
                let light = tokens.color(role, appearance: appearance)
                #expect(light.wholeMatch(of: /#[0-9a-fA-F]{6}/) != nil)
                if appearance.isRetro { #expect(tokens.color(role, appearance: appearance, dark: true) == light) }
            }
        }
        #expect(PanelMetric.allCases.allSatisfy { tokens.metric($0).isFinite })
        #expect(tokens.metric(.collapsedHeight) == 160)
    }

    @Test func exhaustedMigrationRevisionNeverResetsToZero() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("codex-appearance.json")
        let revision = Int.max - 1
        let old = Data("{\"version\":1,\"selection\":\"legacy\",\"revision\":\(revision)}".utf8)
        try old.write(to: url)
        let store = CodexPanelAppearanceStore(directory: dir, previous: .windowsXP)
        #expect(store.value.selection == .tileGrid && store.value.revision == revision)
        #expect(store.persistenceFailed)
        #expect(try Data(contentsOf: url) == old)
        #expect(throws: CodexAppearanceError.self) { try store.select(.windows95, expectedRevision: revision) }
    }
}
