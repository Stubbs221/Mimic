//
//  MacroLauncherTests.swift
//  MimicCoreTests
//
//  Created by Василий Маслов on 15.11.2026.
import Foundation
import Testing
@testable import MimicCore

@MainActor
struct MacroLauncherTests {
    @Test(arguments: ["🚀", "🧑🏽‍💻", "🇰🇿", "1️⃣", "🏳️‍🌈", "⚡"])
    func acceptsOneEmojiIncludingComposedSequences(_ emoji: String) throws {
        let appearance = try MacroLauncherAppearance(emoji: emoji, tone: .teal)
        let copy = try JSONDecoder().decode(MacroLauncherAppearance.self, from: JSONEncoder().encode(appearance))
        #expect(copy == appearance)
    }

    @Test(arguments: ["", "a", "1", "🚀🧪", " 🇰🇿", "🏽", "🇰"])
    func rejectsNonEmojiAndMultipleGraphemes(_ value: String) {
        #expect(throws: MacroLauncherError.invalidEmoji) {
            _ = try MacroLauncherAppearance(emoji: value, tone: .teal)
        }
    }

    @Test func olderRecordsAndUnknownTonesHaveStableDefaults() throws {
        let decoder = JSONDecoder()
        let empty = try decoder.decode(MacroLauncherAppearance.self, from: Data("{}".utf8))
        let future = try decoder.decode(MacroLauncherAppearance.self, from: Data(#"{"emoji":"🧪","tone":"future"}"#.utf8))
        #expect(empty == .standard)
        #expect(future.emoji == "🧪" && future.tone == MacroLauncherAppearance.standard.tone)
    }

    @Test func pinsSurviveReloadAndAreIsolatedByAccountProfileAndGitLab() throws {
        try withStore { store, defaults in
            let primary = try scope()
            let equivalent = try scope(url: "https://GITLAB.example:443/")
            let otherUser = try scope(userID: 2)
            let otherProfile = try scope(profileID: "tools")
            let otherHost = try scope(url: "https://other.example")
            let local = try store.apply(.pin("first"), to: primary, expectedRevision: 0)
            try store.setAlwaysOn(true, macroID: "first", for: primary)
            let reloaded = MacroLauncherPreferences(defaults: defaults)
            #expect(try reloaded.load(for: equivalent) == local)
            #expect(reloaded.alwaysOnMacroIDs(for: equivalent) == ["first"])
            for newScope in [otherUser, otherProfile, otherHost] {
                #expect(try reloaded.load(for: newScope).ids.isEmpty)
                #expect(reloaded.alwaysOnMacroIDs(for: newScope).isEmpty)
            }
        }
    }

    @Test func mutationPreservesStableOrderAndRejectsStalePanels() throws {
        try withStore { store, _ in
            let scope = try scope()
            let a = try store.apply(.pin("A"), to: scope, expectedRevision: 0)
            let b = try store.apply(.pin("B"), to: scope, expectedRevision: a.revision)
            #expect(b.ids == ["A", "B"])
            #expect(try store.apply(.pin("A"), to: scope, expectedRevision: b.revision) == b)
            #expect(throws: MacroLauncherError.conflict) {
                try store.apply(.reorder(["B", "A"]), to: scope, expectedRevision: a.revision)
            }
            #expect(throws: MacroLauncherError.invalidPins) {
                try store.apply(.reorder(["B", "B"]), to: scope, expectedRevision: b.revision)
            }
            let reordered = try store.apply(.reorder(["B", "A"]), to: scope, expectedRevision: b.revision)
            let removed = try store.apply(.unpin("A"), to: scope, expectedRevision: reordered.revision)
            #expect(removed.ids == ["B"])
        }
    }

    @Test func twoRowsPreserveOrderAndExposeAnActiveMacroOutsideTheVisibleSlots() throws {
        try withStore { store, _ in
            let scope = try scope()
            var pins = try store.load(for: scope)
            #expect(MacroLauncherTile(size: .mini, pins: pins, availableIDs: []).slots == [.add])
            for index in 1...20 {
                pins = try store.apply(.pin("macro-\(index)"), to: scope, expectedRevision: pins.revision)
                if index == 7 || index == 8 || index == 9 {
                    let mini = MacroLauncherTile(size: .mini, pins: pins, availableIDs: Set(pins.ids))
                    let wide = MacroLauncherTile(size: .wide, pins: pins, availableIDs: Set(pins.ids))
                    #expect(mini.slots.count == 8 && mini.slots.contains(.add) == (index == 7))
                    #expect(wide.slots.count == index + 1 && wide.slots.last == .add)
                }
            }
            let active = MacroLauncherTile.ActiveRun(macroID: "macro-9", runID: UUID())
            let available = Set(pins.ids).subtracting(["macro-1", "macro-9"])
            let mini = MacroLauncherTile(size: .mini, pins: pins, availableIDs: available, active: active)
            let narrow = MacroLauncherTile(size: .wide, pins: pins, availableIDs: available, active: active, contentWidth: 228)
            let wide = MacroLauncherTile(size: .wide, pins: pins, availableIDs: available, active: active, contentWidth: 447)
            #expect(mini.headerRunID == active.runID)
            #expect(narrow.headerRunID == nil && narrow.slots.count == 10 && !narrow.slots.contains(.add))
            #expect(wide.headerRunID == nil && wide.slots.count == 20 && !wide.slots.contains(.add))
            #expect(mini.slots.first == .macro(id: "macro-1", available: false, runID: nil))
            #expect(narrow.slots[8] == .macro(id: "macro-9", available: false, runID: active.runID))
            #expect(wide.slots[19] == .macro(id: "macro-20", available: true, runID: nil))
            #expect(throws: MacroLauncherError.limit) {
                try store.apply(.pin("overflow"), to: scope, expectedRevision: pins.revision)
            }
        }
    }

    private func scope(
        profileID: String = "apple", url: String = "https://gitlab.example", userID: Int = 1
    ) throws -> MacroLauncherScope {
        try MacroLauncherScope(profileID: profileID, gitLabBase: #require(URL(string: url)), userID: userID)
    }

    private func withStore(_ body: (MacroLauncherPreferences, UserDefaults) throws -> Void) throws {
        let suite = "MimicMacroLauncher-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(MacroLauncherPreferences(defaults: defaults), defaults)
    }
}
