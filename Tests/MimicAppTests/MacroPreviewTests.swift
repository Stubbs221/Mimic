//
//  MacroPreviewTests.swift
//  MimicAppTests
//
//  Created by Василий Маслов on 15.11.2026.
import AppKit
import SwiftUI
import Testing
import MimicCore
@testable import Mimic

@MainActor
struct MacroPreviewTests {
    @Test func editorGraphShowsBothSidesOfTheDefaultConnector() throws {
        let graph = MacroEditorGraphLayout(centers: [
            CGPoint(x: 105, y: 58), CGPoint(x: 105 + MacroEditorGraphLayout.columnSpacing, y: 58)
        ])
        let connection = try #require(graph.connections.first)
        #expect(connection.segments.count == 2)
        #expect(connection.segments.allSatisfy { $0.length >= 7.5 })
        #expect(connection.arrow.count == 2)
    }

    @Test func editorGraphKeepsConnectorsClearOfInsertionControls() {
        let graph = MacroEditorGraphLayout(centers: [
            CGPoint(x: 105, y: 150), CGPoint(x: 330, y: 62), CGPoint(x: 408, y: 92),
            CGPoint(x: 196, y: 62)
        ])
        #expect(graph.connections.count == 3)
        for connection in graph.connections {
            #expect(!graph.cards.contains { $0.intersects(connection.insertFrame) })
        }
        for connection in graph.connections {
            for segment in connection.segments + connection.arrow {
                for slot in graph.connections.map(\.insertFrame) {
                    #expect(segment.range(inside: slot.insetBy(dx: -3.5, dy: -3.5)) == nil)
                }
            }
        }
        #expect(graph.connections[0].segments.count >= 2)
    }

    @Test func editorGraphReservesSpaceForInsertionInOverlappingSavedLayouts() {
        let graph = MacroEditorGraphLayout(centers: Array(repeating: CGPoint(x: 105, y: 58), count: 3))
        let slots = graph.connections.map(\.insertFrame)
        #expect(slots.count == 2)
        #expect(!slots[0].intersects(slots[1]))
        #expect(slots.allSatisfy { $0.minY > 92 && $0.maxY < graph.size.height })
    }

    @Test func alwaysOnRendersTheMacroPaletteInEveryTheme() throws {
        let (preview, suite) = try self.makePreview()
        defer { suite.removePersistentDomain() }
        let themes: [(PanelAppearance, ColorScheme, CGFloat)] = [
            (.tileGrid, .light, 0.50), (.tileGrid, .dark, 0.24),
            (.windows95, .light, 0.50), (.windowsXP, .light, 0.50)
        ]
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let original = try #require(preview.entry("preview-5"))
        for configuration in themes {
            let (appearance, scheme, fraction) = configuration
            let base = MimicTheme.resolved(.surface, appearance: appearance, dark: scheme == .dark)
            for tone in MacroLauncherAppearance.Tone.allCases {
                var entry = try #require(preview.entry(original.id))
                entry.title = "Подготовить ветку, восстановить ресурсы и отправить большой набор UI Smoke в Jenkins"
                entry.appearance = try MacroLauncherAppearance(emoji: "🧑🏽‍💻", tone: tone)
                preview.publish(entry)
                let tint = NativeRetro.rgb(tone.previewRGB)
                let expected = zip([base.redComponent, base.greenComponent, base.blueComponent],
                                   [tint.redComponent, tint.greenComponent, tint.blueComponent])
                    .map { (1 - fraction) * $0 + fraction * $1 }
                let card = MacroAlwaysOnCard(model: preview, macroID: entry.id, source: nil, width: 360, close: {}, measured: { _ in })
                    .environment(\.mimicPanelAppearance, appearance)

                    .environment(\.colorScheme, scheme)
                let host = NSHostingView(rootView: card)
                let size = host.fittingSize
                #expect(abs(size.width - 360) < 1)
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                defer { window.close() }
                window.contentView = host
                host.frame = NSRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let image = try #require(bitmap.cgImage)
                let frame = CGRect(x: 8 * CGFloat(image.width) / size.width, y: CGFloat(image.height / 2), width: 1, height: 1)
                let sample = try #require(image.cropping(to: frame))
                let pixel = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                                   space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                pixel.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                let channels = try #require(pixel.data).assumingMemoryBound(to: UInt8.self)
                let actual = (0..<3).map { CGFloat(channels[$0]) / 255 }
                #expect(zip(actual, expected).allSatisfy { abs($0 - $1) < 0.015 },
                        "\(configuration) \(tone) 100: \(actual) vs \(expected)")
            }
        }
    }

    @Test func alwaysOnSelectsTheRequestedMacroWithoutChangingAPausedRun() async throws {
        let (preview, suite) = try self.makePreview()
        defer { suite.removePersistentDomain() }
        let run = try self.launchFromTile(preview)
        try await self.wait(preview, for: .push)
        let confirmation = try #require(preview.state.run?.pushConfirmation)
        var shown: [String] = []
        preview.showAlwaysOn = { id, _ in shown.append(id) }

        preview.apply(.init(operation: .alwaysOn, macroID: "preview-2"))
        preview.apply(.init(operation: .alwaysOn, macroID: "missing"))
        preview.apply(.init(operation: .alwaysOn, macroID: run.macroID))

        #expect(shown == ["preview-2", run.macroID])
        #expect(preview.state.run?.id == run.id)
        #expect(preview.state.run?.completedStages == 2)
        #expect(preview.state.run?.pushConfirmation == confirmation)
    }

    @Test func tileRunPushesTheReviewedRebaseAndRecordsJenkinsAcceptance() async throws {
        let (preview, suite) = try self.makePreview()
        defer { suite.removePersistentDomain() }
        let run = try self.launchFromTile(preview)
        try await self.wait(preview, for: .push)
        let confirmation = try #require(preview.state.run?.pushConfirmation)
        let old = confirmation.oldSHA
        let new = confirmation.newSHA

        #expect(old.count == 40 && new.count == 40 && old != new)
        #expect(try self.remoteSHA(run) == old)
        #expect(try self.localGit(run, ["rev-parse", "HEAD"]) == new)
        #expect(try self.localGit(run, ["rev-parse", "HEAD^"]) == self.localGit(run, ["rev-parse", "origin/develop"]))
        #expect(try String(contentsOf: self.receipt("bootstrap", run), encoding: .utf8) == new + "\n")
        #expect(!FileManager.default.fileExists(atPath: self.receipt("jenkins", run).path))
        let checkpoint = suite.directory.appendingPathComponent("pending.json")
        let stale = try Data(contentsOf: checkpoint)

        preview.apply(self.confirmPush(run, confirmation))
        try await self.wait(preview, for: .accepted)
        #expect(try self.remoteSHA(run) == new)
        #expect(preview.state.run?.jenkinsURL?.host == "jenkins.example.invalid")
        let receipt = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: self.receipt("jenkins", run)))
        #expect(receipt == ["job": "ios-ui-tests", "plan": "UI Smoke", "sha": new, "step": "3"])
        try stale.write(to: checkpoint, options: .atomic)
        let restored = try suite.openPreview()
        #expect(restored.state.run == nil)
        let history = try #require(restored.state.history.first)
        #expect(history.id == run.id && history.macroID == run.macroID)
        #expect(history.phase == .accepted && history.step == .jenkins && history.completedStages == 4)
        #expect(history.startedAt == run.startedAt && history.jenkinsURL?.host == "jenkins.example.invalid")
    }

    @Test func historyPreservesCancellationAndInterruptedRunsAcrossRestart() async throws {
        let (preview, suite) = try self.makePreview()
        defer { suite.removePersistentDomain() }
        let run = try self.launchFromTile(preview)
        try await self.wait(preview, for: .push)
        preview.apply(.init(operation: .cancel, runID: run.id))
        let conflict = try self.launchFromTile(preview, conflict: true)
        try await self.wait(preview, for: .conflict)

        let restored = try suite.openPreview()
        #expect(restored.state.run == nil)
        #expect(restored.state.history.map(\.id) == [conflict.id, run.id])
        #expect(restored.state.history.map(\.phase) == [.interrupted, .cancelled])
        #expect(restored.state.history.map(\.step) == [.rebase, .push])
        #expect(restored.state.history.map(\.completedStages) == [0, 2])
        #expect(restored.state.history.allSatisfy { $0.jenkinsURL == nil })
    }

    @Test func realConflictPausesBeforeBootstrapAndResumesAfterFixtureResolution() async throws {
        let (preview, suite) = try self.makePreview()
        defer { suite.removePersistentDomain() }
        let run = try self.launchFromTile(preview, conflict: true)
        try await self.wait(preview, for: .conflict)
        #expect(try self.localGit(run, ["diff", "--name-only", "--diff-filter=U"]) == "shared.txt")
        #expect(!FileManager.default.fileExists(atPath: self.receipt("bootstrap", run).path))
        preview.apply(.init(operation: .resolve, runID: UUID(), agent: "Codex"))
        #expect(preview.state.run?.phase == .conflict)
        preview.apply(.init(operation: .resolve, runID: run.id, agent: "Codex"))
        try await self.wait(preview, for: .push)
        #expect(try self.localGit(run, ["status", "--porcelain"]).isEmpty)
        #expect(try self.localGit(run, ["show", "HEAD:shared.txt"]) == "develop\nfeature")
        let confirmation = try #require(preview.state.run?.pushConfirmation)
        #expect(try String(contentsOf: self.receipt("bootstrap", run), encoding: .utf8) == confirmation.newSHA + "\n")
        var incorrect = self.confirmPush(run, confirmation)
        incorrect.oldSHA = "wrong"
        preview.apply(incorrect)
        #expect(preview.state.run?.phase == .push)
        preview.apply(self.confirmPush(run, confirmation))
        try await self.wait(preview, for: .accepted)
        #expect(try self.remoteSHA(run) == confirmation.newSHA)
    }

    @Test func changedRemoteRequiresFreshConfirmationWithoutRepeatingBootstrap() async throws {
        let (preview, suite) = try self.makePreview()
        defer { suite.removePersistentDomain() }
        let run = try self.launchFromTile(preview)
        try await self.wait(preview, for: .push)
        let first = try #require(preview.state.run?.pushConfirmation)
        let staleCommand = self.confirmPush(run, first)
        let bootstrap = self.receipt("bootstrap", run)
        let marker = Date(timeIntervalSince1970: 10)
        #expect(try String(contentsOf: bootstrap, encoding: .utf8) == first.newSHA + "\n")
        try FileManager.default.setAttributes([.modificationDate: marker], ofItemAtPath: bootstrap.path)
        let remote = run.checkout.deletingLastPathComponent().appendingPathComponent("origin.git", isDirectory: true)
        let updated = try self.git(["--git-dir", remote.path, "rev-parse", "refs/heads/develop"], in: run.checkout)
        #expect(updated != first.oldSHA && updated != first.newSHA)
        _ = try self.git(["--git-dir", remote.path, "update-ref", "refs/heads/feature/ui-smoke", updated, first.oldSHA], in: run.checkout)

        preview.apply(staleCommand)
        try await self.wait(preview, for: .push)
        let second = try #require(preview.state.run?.pushConfirmation)
        #expect(second.id != first.id && second.remoteChanged && second.oldSHA == updated && second.newSHA == first.newSHA)
        #expect(preview.state.run?.id == run.id && preview.state.run?.step == 2)
        preview.apply(staleCommand)
        #expect(preview.state.run?.phase == .push && preview.state.run?.pushConfirmation == second)
        #expect(try self.remoteSHA(run) == updated)
        #expect(!FileManager.default.fileExists(atPath: self.receipt("jenkins", run).path))

        // The same pair of SHAs can recur, but a previously displayed confirmation remains invalid.
        _ = try self.git(["--git-dir", remote.path, "update-ref", "refs/heads/feature/ui-smoke", first.oldSHA, updated], in: run.checkout)
        preview.apply(self.confirmPush(run, second))
        try await self.wait(preview, for: .push)
        let third = try #require(preview.state.run?.pushConfirmation)
        #expect(third.id != first.id && third.id != second.id)
        #expect(third.oldSHA == first.oldSHA && third.newSHA == first.newSHA)
        preview.apply(staleCommand)
        #expect(preview.state.run?.phase == .push && preview.state.run?.pushConfirmation == third)
        #expect(try self.remoteSHA(run) == first.oldSHA)

        preview.apply(self.confirmPush(run, third))
        try await self.wait(preview, for: .accepted)
        #expect(try self.remoteSHA(run) == first.newSHA)
        let attributes = try FileManager.default.attributesOfItem(atPath: bootstrap.path)
        #expect(attributes[.modificationDate] as? Date == marker)
        let receipt = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: self.receipt("jenkins", run)))
        #expect(receipt["sha"] == first.newSHA)
    }

    @Test(arguments: [false, true], [false, true])
    func resumesPushAfterRestart(wasSent: Bool, remoteChanged: Bool) async throws {
        let suite = try DefaultsSuite()
        defer { suite.removePersistentDomain() }
        var first: MacroPreviewModel? = try suite.openPreview()
        let run = try self.launchFromTile(try #require(first))
        try await self.wait(try #require(first), for: .push)
        let confirmation = try #require(first?.state.run?.pushConfirmation)
        let stale = self.confirmPush(run, confirmation)
        let bootstrap = self.receipt("bootstrap", run)
        let marker = Date(timeIntervalSince1970: 10)
        try FileManager.default.setAttributes([.modificationDate: marker], ofItemAtPath: bootstrap.path)
        let rebaseLog = try self.localGit(run, ["reflog", "--format=%H %gs"])
        let jenkins = self.receipt("jenkins", run)
        let journal = suite.directory.appendingPathComponent("pending.json")

        if wasSent {
            first?.apply(stale)
            #expect(first?.state.run?.phase == .working)
            // Keep the journal exactly as it was before Git was invoked, then observe the real push.
            let intent = try Data(contentsOf: journal)
            let history = suite.directory.appendingPathComponent("run-history.json")
            let beforePush = try Data(contentsOf: history)
            try await self.wait(try #require(first), for: .accepted)
            #expect(try self.remoteSHA(run) == confirmation.newSHA)
            // Simulate loss of all later writes at the interruption boundary.
            try FileManager.default.removeItem(at: jenkins)
            try intent.write(to: journal, options: .atomic)
            try beforePush.write(to: history, options: .atomic)
        }
        first = nil

        let previousRemote = wasSent ? confirmation.newSHA : confirmation.oldSHA
        let expectedRemote: String
        if remoteChanged {
            let remote = run.checkout.deletingLastPathComponent().appendingPathComponent("origin.git", isDirectory: true)
            expectedRemote = try self.git(["--git-dir", remote.path, "rev-parse", "refs/heads/develop"], in: run.checkout)
            _ = try self.git(["--git-dir", remote.path, "update-ref", "refs/heads/feature/ui-smoke", expectedRemote, previousRemote], in: run.checkout)
        } else {
            expectedRemote = previousRemote
        }
        let restored = try suite.openPreview()
        #expect(restored.state.run?.id == run.id && restored.state.run?.phase == .interrupted)
        #expect(restored.state.run?.pushConfirmation == nil)
        restored.apply(stale)
        #expect(restored.state.run?.phase == .interrupted)
        #expect(try self.remoteSHA(run) == expectedRemote)
        #expect(!FileManager.default.fileExists(atPath: jenkins.path))
        restored.apply(.init(operation: .resume, runID: run.id))

        if !wasSent || remoteChanged {
            try await self.wait(restored, for: .push)
            let fresh = try #require(restored.state.run?.pushConfirmation)
            #expect(fresh.id != confirmation.id && fresh.oldSHA == expectedRemote && fresh.newSHA == confirmation.newSHA)
            #expect(fresh.remoteChanged == remoteChanged)
            restored.apply(stale)
            #expect(restored.state.run?.pushConfirmation == fresh)
            #expect(try self.remoteSHA(run) == expectedRemote)
            #expect(!FileManager.default.fileExists(atPath: jenkins.path))
            restored.apply(self.confirmPush(run, fresh))
        }
        try await self.wait(restored, for: .accepted)
        #expect(try self.remoteSHA(run) == confirmation.newSHA)
        #expect(try self.localGit(run, ["reflog", "--format=%H %gs"]) == rebaseLog)
        let attributes = try FileManager.default.attributesOfItem(atPath: bootstrap.path)
        #expect(attributes[.modificationDate] as? Date == marker)
        let receipt = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: jenkins))
        #expect(receipt["sha"] == confirmation.newSHA)
        #expect(try suite.openPreview().state.run == nil)
    }

    @Test func publicationAndVotingDoNotAlterPinsOrPinnedRunRevision() throws {
        let (preview, suite) = try self.makePreview()
        defer { suite.removePersistentDomain() }
        let editable = preview.state.entries.first { $0.editable }
        let initial = try #require(editable)
        let pins = preview.state.pins
        let id = UUID()
        preview.apply(.init(operation: .launch, macroID: initial.id, revision: UInt64(initial.revision), runID: id))
        var changed = initial
        changed.title = "Новая ревизия"
        preview.publish(changed)
        let published = try #require(preview.entry(initial.id))
        #expect(published.revision == initial.revision + 1)
        #expect(preview.state.run?.title == initial.title)
        preview.apply(.init(operation: .star, macroID: initial.id, starred: true))
        preview.apply(.init(operation: .star, macroID: initial.id, starred: true))
        #expect(preview.entry(initial.id)?.stars == published.stars + 1)
        preview.archive(published)
        #expect(preview.entry(initial.id) == nil && preview.state.pins == pins)
        preview.apply(.init(operation: .cancel, runID: id))
        #expect(preview.state.run?.phase == .cancelled)
        let restored = try suite.openPreview()
        #expect(restored.entry(initial.id) == nil && restored.state.pins == pins)
    }

    @Test func publishingRemoteUsesExactLeaseAndGuardsJenkinsSHA() async throws {
        let (_, suite) = try self.makePreview()
        defer { suite.removePersistentDomain() }
        let root = suite.directory
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let remote = root.appendingPathComponent("published.git")
        let fixture = MacroPreviewFixture(root: root.appendingPathComponent("isolated"), publishingRemote: remote.path)
        func git(_ arguments: [String], _ directory: URL) throws -> String {
            let (status, result) = EnvironmentInspector.capture("/usr/bin/git", arguments, directory: directory.path)
            try #require(status == 0, Comment(rawValue: result))
            return result
        }
        _ = try git(["init", "--bare", remote.path], root)
        try await fixture.prepare(conflict: false)
        _ = try await fixture.rebase()
        let first = try await fixture.reviewPush()
        #expect(first.oldSHA.isEmpty)
        await #expect(throws: MacroPreviewFixture.Failure.self) { try await fixture.verifyRemoteForJenkins() }
        try await fixture.push(first)
        try await fixture.verifyRemoteForJenkins()
        let localCheckout = await fixture.checkout
        let previous = try git(["rev-parse", "HEAD^"], localCheckout)
        _ = try git(["update-ref", "refs/heads/" + MacroPreviewFixture.branch, previous], remote)
        await #expect(throws: MacroPreviewFixture.Failure.self) { try await fixture.push(first) }
        let refreshed = try await fixture.reviewPush()
        #expect(refreshed.oldSHA == previous && refreshed.newSHA == first.newSHA)
        await #expect(throws: MacroPreviewFixture.Failure.self) { try await fixture.verifyRemoteForJenkins() }
        try await fixture.push(refreshed)
        try await fixture.verifyRemoteForJenkins()
    }

    // MARK: - Fixture assertions

    private struct DefaultsSuite {
        let name: String
        let defaults: UserDefaults
        let directory: URL

        init() throws {
            name = "MimicMacroRun-" + UUID().uuidString
            defaults = try #require(UserDefaults(suiteName: name))
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        }

        @MainActor
        func openPreview() throws -> MacroPreviewModel {
            try MacroPreviewModel(directory: directory, defaults: defaults)
        }

        func removePersistentDomain() {
            self.defaults.removePersistentDomain(forName: self.name)
            try? FileManager.default.removeItem(at: self.directory)
        }
    }

    private func makePreview() throws -> (MacroPreviewModel, DefaultsSuite) {
        let suite = try DefaultsSuite()
        return (try suite.openPreview(), suite)
    }

    private func launchFromTile(_ preview: MacroPreviewModel, conflict: Bool = false) throws -> MacroPreviewModel.Run {
        let id = try #require(preview.state.pins.ids.first)
        let entry = try #require(preview.entry(id))
        let jenkins = try #require(entry.nodes.last)
        preview.apply(.init(operation: .launch, macroID: id, revision: UInt64(entry.revision), runID: UUID(),
                            conflict: conflict, answers: [jenkins.id.uuidString: "UI Smoke"]))
        return try #require(preview.state.run)
    }

    private func confirmPush(_ run: MacroPreviewModel.Run, _ confirmation: MacroPreviewModel.PushConfirmation) -> MacroPreviewModel.Command {
        .init(operation: .confirmPush, runID: run.id, confirmationID: confirmation.id, oldSHA: confirmation.oldSHA, newSHA: confirmation.newSHA)
    }

    private func wait(_ preview: MacroPreviewModel, for phase: MacroPreviewModel.Phase) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while preview.state.run?.phase != phase && preview.state.run?.phase != .failed && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(preview.state.run?.phase == phase, Comment(rawValue: preview.state.run?.message ?? "No active run"))
    }

    private func receipt(_ name: String, _ run: MacroPreviewModel.Run) -> URL {
        run.checkout.deletingLastPathComponent().appendingPathComponent(name + ".receipt")
    }

    private func remoteSHA(_ run: MacroPreviewModel.Run) throws -> String {
        let remote = run.checkout.deletingLastPathComponent().appendingPathComponent("origin.git", isDirectory: true)
        return try self.git(["--git-dir", remote.path, "rev-parse", "refs/heads/feature/ui-smoke"], in: run.checkout)
    }

    private func localGit(_ run: MacroPreviewModel.Run, _ arguments: [String]) throws -> String {
        try self.git(arguments, in: run.checkout)
    }

    private func git(_ arguments: [String], in checkout: URL) throws -> String {
        let process = Process()
        let pipe = Pipe()
        let diagnostics = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = checkout
        process.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
                               "XDG_CONFIG_HOME": checkout.deletingLastPathComponent().path]
        process.standardOutput = pipe
        process.standardError = diagnostics
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let error = String(decoding: diagnostics.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        try #require(process.terminationStatus == 0, Comment(rawValue: error))
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
