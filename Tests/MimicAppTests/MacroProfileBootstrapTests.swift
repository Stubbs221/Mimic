//
//  MacroProfileBootstrapTests.swift
//  MimicAppTests
//
//  Created by Василий Маслов on 15.11.2026.
import Foundation
import MimicCore
import Testing
@testable import Mimic

@MainActor
struct MacroProfileBootstrapTests {
    @Test(arguments: [false, true])
    func trustedBootstrapRunsOnceOnRebasedCheckoutAcrossRecovery(pilotConflict: Bool) async throws {
        let name = "MacroProfileFixture-" + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
        let source = root.appendingPathComponent("source")
        let storage = root.appendingPathComponent(pilotConflict ? "Application Support" : "storage")
        let runsDirectory = pilotConflict ? root.appendingPathComponent("MacroRuns") : nil
        let defaults = try #require(UserDefaults(suiteName: name))
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let script = """
        set -eu
        case "$PWD" in *' '*) exit 2;; esac
        git merge-base --is-ancestor refs/remotes/origin/develop HEAD
        test -f develop.txt
        git rev-parse HEAD >> .git/macro-bootstrap-calls
        for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
          if test -f .git/release-bootstrap; then exit 0; fi
          sleep 0.25
        done
        exit 1
        """
        try script.write(to: source.appendingPathComponent("bootstrap.sh"), atomically: true, encoding: .utf8)
        try self.git(["init", "--initial-branch=develop"], at: source)
        let notes = source.appendingPathComponent("notes.txt")
        try "base\n".write(to: notes, atomically: true, encoding: .utf8)
        try self.git(["add", "bootstrap.sh", "notes.txt"], at: source)
        try self.git(["commit", "-m", "Базовый коммит"], at: source)
        try self.git(["switch", "-c", "feature/macro-profile"], at: source)
        if pilotConflict {
            try "feature\n".write(to: notes, atomically: true, encoding: .utf8)
            try self.git(["add", "notes.txt"], at: source)
        }
        try self.git(["commit", "--allow-empty", "-m", "Изменение рабочей ветки"], at: source)
        let original = try EnvironmentInspector.project(path: source.path)
        try self.git(["switch", "develop"], at: source)
        try "base\n".write(to: source.appendingPathComponent("develop.txt"), atomically: true, encoding: .utf8)
        try "develop\n".write(to: notes, atomically: true, encoding: .utf8)
        try self.git(["add", "develop.txt", "notes.txt"], at: source)
        try self.git(["commit", "-m", "Изменение develop"], at: source)
        let develop = try self.git(["rev-parse", "HEAD"], at: source)
        try self.git(["update-ref", "refs/remotes/origin/develop", develop], at: source)
        try self.git(["switch", original.branch], at: source)
        let profile = try self.installProfile(in: storage)
        let helper = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MIMIC_HOST"] ??
                         FileManager.default.currentDirectoryPath + "/.build/debug/TaskHost")
        try #require(FileManager.default.isExecutableFile(atPath: helper.path))
        var coordinator = TaskCoordinator(directory: storage, helperURL: helper, xcodeApplications: NoRunningXcode(),
                                          defaults: defaults, macroPilotRunsDirectory: runsDirectory)
        coordinator.projects = [original]
        coordinator.selectedProjectPath = original.path
        if pilotConflict { try #require(coordinator.setMacroPilotEnabled(true)) }
        else { coordinator.openMacroPreview(defaults: defaults) }
        let runID = UUID()
        let preview: MacroPreviewModel
        if pilotConflict {
            let editor = try #require(coordinator.macroPilot)
            let id = UUID().uuidString
            editor.publish(.init(id: id, revision: 0, title: "Макрос из редактора", author: MacroPreviewModel.user, editable: true,
                                 appearance: .standard, nodes: [.init(step: .rebase), .init(step: .bootstrap)], stars: 0, weekly: 0))
            editor.apply(.init(operation: .pin, macroID: id, revision: editor.state.pins.revision))
            editor.apply(.init(operation: .star, macroID: id, starred: true))
            coordinator = TaskCoordinator(directory: storage, helperURL: helper, xcodeApplications: NoRunningXcode(),
                                          defaults: defaults, macroPilotRunsDirectory: runsDirectory)
            coordinator.projects = [original]
            coordinator.restoreMacroPilot()
            preview = try #require(coordinator.macroPilot)
            let entry = try #require(preview.entry(id))
            #expect(preview.state.pins.ids.contains(id) && entry.starred && entry.weekly == 1)
            let bridge = MimicIntegration(model: coordinator, defaults: defaults)
            let thread = UUID().uuidString
            try bridge.workspaceStore.save(.init(checkout: original.path), for: thread)
            var command = MacroPreviewModel.Command(operation: .launch, macroID: entry.id, revision: UInt64(entry.revision), runID: runID)
            var arguments: [String: BridgeValue] = ["command": try BridgeValue.encode(command), "profileID": .string(profile.id),
                "checkout": .string(original.path), "branch": .string(original.branch)
            ]
            let stale = try await bridge.panelRequest(.init(method: "panel_macro_preview", parameters: arguments, threadID: thread))
            #expect(stale["run"] == .null && preview.state.run == nil)
            command.live = true
            arguments["command"] = try BridgeValue.encode(command)
            let reply = try await bridge.panelRequest(.init(method: "panel_macro_preview", parameters: arguments, threadID: thread))
            #expect(reply["run"]["macroID"].string == id)
        } else {
            preview = try #require(coordinator.macroPreview)
            let entry = try #require(preview.entry(MacroPreviewModel.profileMacroID))
            let jenkins = try #require(entry.nodes.last)
            preview.apply(.init(operation: .launch, macroID: entry.id, revision: UInt64(entry.revision),
                                runID: runID, answers: [jenkins.id.uuidString: "UI Smoke"]))
        }
        let run = try #require(preview.state.run, Comment(rawValue: preview.state.message ?? "Missing run"))
        if pilotConflict {
            try await self.wait(preview, coordinator: coordinator) { preview.state.run?.phase == .conflict }
            let handoff = try #require(preview.state.run?.conflictHandoff)
            #expect(handoff.checkoutPath == run.checkout.path && handoff.baseSHA == develop)
            #expect(coordinator.records.isEmpty)
            preview.apply(.init(operation: .resolve, runID: runID, agent: "Codex"))
            #expect(preview.state.run?.conflictHandoff?.agent == .codex)
            let resolved = run.checkout.appendingPathComponent("notes.txt")
            try "develop\nfeature\n".write(to: resolved, atomically: true, encoding: .utf8)
            try self.git(["add", "--", "notes.txt"], at: run.checkout)
            preview.apply(.init(operation: .checkRebase, runID: runID))
            #expect(preview.state.run?.phase == .conflict && coordinator.records.isEmpty)
            try self.git(["-c", "core.editor=true", "rebase", "--continue"], at: run.checkout)
        }
        let calls = run.checkout.appendingPathComponent(".git/macro-bootstrap-calls")
        try await self.wait(preview, coordinator: coordinator) { FileManager.default.fileExists(atPath: calls.path) }
        let task = try #require(coordinator.records.first { $0.action == .bootstrap })
        #expect(task.profileExecution?.snapshot == profile)
        #expect(task.project.path != original.path && task.project.branch == original.branch)
        #expect(task.project.commit != original.commit)
        #expect(try self.git(["rev-parse", "HEAD^"], at: run.checkout) == develop)
        let checkpointDirectory = pilotConflict
            ? storage.appendingPathComponent("MacroPilot").appendingPathComponent(profile.id)
            : storage.appendingPathComponent(MacroPreviewModel.directoryName)
        let pending = checkpointDirectory.appendingPathComponent("pending.json")
        let history = checkpointDirectory.appendingPathComponent("run-history.json")
        let duringBootstrap = try Data(contentsOf: pending)
        let duringBootstrapHistory = try Data(contentsOf: history)
        try Data().write(to: run.checkout.appendingPathComponent(".git/release-bootstrap"))
        try await self.wait(preview, coordinator: coordinator) { preview.state.run?.phase == (pilotConflict ? .completed : .push) }
        #expect(coordinator.records.first { $0.id == task.id }?.status == .succeeded)

        // Lose the push review but keep the queue's durable Bootstrap result, as in an exit at this boundary.
        try duringBootstrap.write(to: pending, options: .atomic)
        try duringBootstrapHistory.write(to: history, options: .atomic)
        let restored = TaskCoordinator(directory: storage, helperURL: helper, xcodeApplications: NoRunningXcode(),
                                       defaults: defaults, macroPilotRunsDirectory: runsDirectory)
        if pilotConflict { restored.restoreMacroPilot() }
        else { restored.openMacroPreview(restoringOnly: true, defaults: defaults) }
        let recovered = try #require(pilotConflict ? restored.macroPilot : restored.macroPreview)
        #expect(recovered.state.run?.id == runID && recovered.state.run?.phase == .interrupted)
        recovered.apply(.init(operation: .resume, runID: runID))
        if pilotConflict {
            try await self.wait(recovered, coordinator: restored) { recovered.state.run?.phase == .completed }
        } else {
            try await self.wait(recovered, coordinator: restored) { recovered.state.run?.phase == .push }
            let approval = try #require(recovered.state.run?.pushConfirmation)
            recovered.apply(.init(operation: .confirmPush, runID: runID, confirmationID: approval.id,
                                  oldSHA: approval.oldSHA, newSHA: approval.newSHA))
            try await self.wait(recovered, coordinator: restored) { recovered.state.run?.phase == .accepted }
        }
        #expect(restored.records.filter { $0.action == .bootstrap }.map(\.id) == [task.id])
        #expect(try String(contentsOf: calls, encoding: .utf8) == task.project.commit + "\n")
        #expect(try self.git(["rev-parse", "HEAD"], at: source) == original.commit)
        #expect(try self.git(["status", "--porcelain"], at: source).isEmpty)
    }

    private func installProfile(in storage: URL) throws -> ProfileSnapshot {
        var data = try #require(JSONSerialization.jsonObject(with: Profile11Fixture.data()) as? [String: Any])
        var actions = try #require(data["actions"] as? [[String: Any]])
        let interface = try #require(data["interface"] as? [String: Any])
        let bindings = try #require(interface["bindings"] as? [[String: Any]])
        let bootstrap = try #require(bindings.first { $0["role"] as? String == "bootstrap" }?["actionID"] as? String)
        let index = try #require(actions.firstIndex { $0["id"] as? String == bootstrap })
        actions[index]["steps"] = [["executable": "/bin/sh", "directory": "${checkout}", "arguments": ["${checkout}/bootstrap.sh"]]]
        actions[index]["requiredFiles"] = ["bootstrap.sh"]
        actions[index]["requiredTools"] = ["git"]
        data["actions"] = actions
        return try Profile11Fixture.install(directory: storage, data: JSONSerialization.data(withJSONObject: data))
    }

    @discardableResult
    private func git(_ arguments: [String], at checkout: URL) throws -> String {
        let result = EnvironmentInspector.capture("/usr/bin/git",
            ["-c", "core.hooksPath=/dev/null", "-c", "user.name=Mimic Fixture", "-c", "user.email=fixture@example.invalid",
             "-c", "commit.gpgSign=false"] + arguments, directory: checkout.path)
        try #require(result.0 == 0, Comment(rawValue: result.1))
        return result.1
    }

    private func wait(_ preview: MacroPreviewModel, coordinator: TaskCoordinator, _ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !predicate(), ContinuousClock.now < deadline {
            if [.failed, .interrupted].contains(preview.state.run?.phase) { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let records = coordinator.records.map { $0.status.rawValue + " " + ($0.error ?? "") }.joined(separator: ", ")
        let diagnostics = [preview.state.run?.message, preview.state.message, coordinator.message, records].compactMap { $0 }
        try #require(predicate(), Comment(rawValue: diagnostics.joined(separator: " · ")))
    }

    private final class NoRunningXcode: XcodeApplicationService {
        var hasRunningXcode: Bool { false }
        func closeXcode(timeout: Duration) async -> Bool { true }
        func activateXcode() {}
    }
}
