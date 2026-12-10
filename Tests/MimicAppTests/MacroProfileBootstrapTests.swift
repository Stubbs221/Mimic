//
//  MacroProfileBootstrapTests.swift
//  MimicAppTests
//
//  Created by Василий Маслов on 15.11.2026.
import AppKit
import Foundation
import MimicCore
import SwiftUI
import Testing
@testable import Mimic

@MainActor
struct MacroProfileBootstrapTests {
    @Test func liveCatalogueRetiresExamplesAndKeepsUserMacros() throws {
        struct LegacyCatalog: Encodable {
            let entries: [MacroPreviewModel.Entry]
            let votes: [String: Bool] = [:]
        }

        let suite = "MacroCatalogueCleanup-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }

        let profileID = "fixture"
        let fresh = try MacroPreviewModel(directory: directory, defaults: defaults, pilotProfileID: profileID)
        #expect(fresh.state.entries.isEmpty && fresh.state.pins.ids.isEmpty)

        let oldIDs = ["preview-1", "preview-2", "preview-3", "preview-4", "preview-5"]
        let customID = "local-bootstrap"
        let oldEntries = (Array(oldIDs.dropLast()) + [customID]).map { id in
            MacroPreviewModel.Entry(id: id, revision: 2, title: "Bootstrap iOS", author: "Mimic",
                                    editable: id == customID, appearance: .standard, nodes: [.init(step: .bootstrap)],
                                    stars: 0, weekly: 0)
        }
        try JSONEncoder().encode(LegacyCatalog(entries: oldEntries)).write(to: directory.appendingPathComponent("catalog.json"))

        let profileMacroID = "profile:release-diagnostics"
        let storage = MacroLauncherPreferences(defaults: defaults)
        let scope = try MacroLauncherScope(profileID: "pilot:" + profileID, gitLabBase: #require(MacroPreviewModel.previewURL), userID: 1)
        var pins = try storage.load(for: scope)
        for id in oldIDs + [profileMacroID, customID] {
            pins = try storage.apply(.pin(id), to: scope, expectedRevision: pins.revision)
        }
        try storage.setAlwaysOn(true, macroID: "preview-2", for: scope)
        try storage.setAlwaysOn(true, macroID: customID, for: scope)

        let library = try MacroPreviewModel.Library(directory: directory, defaults: defaults, pilotProfileID: profileID)
        let updated = try MacroPreviewModel(library: library, runsDirectory: nil, checkoutPath: nil, bootstrapDriver: nil)
        #expect(updated.state.entries.map(\.id) == [customID])
        #expect(updated.state.pins.ids == [profileMacroID, customID])
        #expect(updated.state.alwaysOnMacroIDs == [customID])
        #expect(library.agentCatalogue(checkoutPath: directory.path, preview: updated, recoveryOnly: false)?.macros.map(\.id) == [customID])

        let reopened = try MacroPreviewModel(directory: directory, defaults: defaults, pilotProfileID: profileID)
        #expect(reopened.state.pins == updated.state.pins)
        #expect(reopened.state.entries == updated.state.entries)
    }

    @Test(arguments: [false, true])
    func islandMacroUsesSelectedBranchInIsolatedCheckout(advertised: Bool) async throws {
        let suite = "MacroIslandBranch-" + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let source = root.appendingPathComponent("Source")
        let origin = root.appendingPathComponent("origin.git")
        let defaults = try #require(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try git(["init", "-b", "develop"], at: source)
        try git(["init", "--bare", "-b", "develop", origin.path], at: root)
        try git(["remote", "add", "origin", origin.path], at: source)
        try git(["commit", "--allow-empty", "-m", "Базовый коммит"], at: source)
        let branch = "feature/IOS-21623-selected"
        try git(["switch", "-c", branch], at: source)
        try "selected\n".write(to: source.appendingPathComponent("selected.txt"), atomically: true, encoding: .utf8)
        try git(["add", "selected.txt"], at: source)
        try git(["commit", "-m", "Изменение выбранной ветки"], at: source)
        let selectedSHA = try git(["rev-parse", "HEAD"], at: source)
        try git(["push", "origin", branch], at: source)
        try git(["switch", "develop"], at: source)
        try git(["commit", "--allow-empty", "-m", "Продвинуть develop"], at: source)
        let develop = try git(["rev-parse", "HEAD"], at: source)
        try git(["update-ref", "refs/remotes/origin/develop", develop], at: source)
        try git(["switch", "-c", "feature/current"], at: source)
        if advertised {
            try git(["branch", "-D", branch], at: source)
            try git(["update-ref", "-d", "refs/remotes/origin/" + branch], at: source)
        }
        let project = try EnvironmentInspector.project(path: source.path)
        let service = LocalGitBranchService()
        let choices = if advertised { try await service.originBranches(project) }
                      else { try await service.branches(project) }
        let selection = try #require(choices.first { $0.name == branch })
        #expect(selection.isAdvertised == advertised)

        let driver = MacroPreviewModel.BootstrapDriver(capture: { checkout, _, _, target in
            #expect(checkout == project && target == branch)
            return .init(source: project, execution: nil, selectedBranch: target, remote: origin.path)
        }, wait: { _, _, _ in throw ProfileError.action }, cancel: { _ in }, ownsActiveCheckout: { _ in false },
           submitJenkins: { _, _, _, _ in
               Issue.record("Jenkins was called before push confirmation")
               throw ProfileError.action
           }, reconcileJenkins: { _ in throw ProfileError.action })
        let preview = try MacroPreviewModel(directory: root.appendingPathComponent("Macros"), defaults: defaults,
                                           pilotProfileID: "fixture", bootstrapDriver: driver)
        let id = UUID().uuidString
        preview.publish(.init(id: id, revision: 0, title: "Функциональные автотесты на CI", author: MacroPreviewModel.user, editable: true,
                              appearance: .standard, nodes: [.init(step: .rebase), .init(step: .push), .init(step: .jenkins, value: "UI Smoke")],
                              stars: 0, weekly: 0))
        let entry = try #require(preview.entry(id))
        #expect(preview.canChooseIslandBranch(entry))
        #expect(preview.launchFromIsland(entry, source: project) != nil)
        #expect(preview.state.run == nil)
        #expect(preview.launchFromIsland(entry, source: project, branch: selection) == nil)
        let run = try #require(preview.state.run)
        let deadline = ContinuousClock.now + .seconds(10)
        while preview.state.run?.phase == .working, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let review = try #require(preview.state.run?.pushConfirmation, Comment(rawValue: preview.state.run?.failure ?? "Missing push review"))
        #expect(run.branch == branch && review.oldSHA == selectedSHA)
        #expect(try git(["rev-parse", "HEAD^"], at: run.checkout) == develop)
        #expect(try git(["show", "HEAD:selected.txt"], at: run.checkout) == "selected")
        #expect(try EnvironmentInspector.project(path: source.path) == project)
        #expect(try git(["status", "--porcelain"], at: source).isEmpty)
        #expect(try git(["rev-parse", "refs/heads/" + branch], at: origin) == selectedSHA)
        preview.apply(.init(operation: .cancel, runID: run.id))
    }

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
        coordinator.saveProjects()
        if pilotConflict { try #require(coordinator.setMacroPilotEnabled(true)) }
        else { coordinator.openMacroPreview(defaults: defaults) }
        let runID = UUID()
        let preview: MacroPreviewModel
        if pilotConflict {
            let editor = try #require(coordinator.macroPilotPreview(for: original))
            let id = UUID().uuidString
            editor.publish(.init(id: id, revision: 0, title: "Макрос из редактора", author: MacroPreviewModel.user, editable: true,
                                 appearance: .standard, nodes: [.init(step: .rebase), .init(step: .bootstrap)], stars: 0, weekly: 0))
            editor.apply(.init(operation: .pin, macroID: id, revision: editor.state.pins.revision))
            editor.apply(.init(operation: .star, macroID: id, starred: true))
            coordinator = TaskCoordinator(directory: storage, helperURL: helper, xcodeApplications: NoRunningXcode(),
                                          defaults: defaults, macroPilotRunsDirectory: runsDirectory)
            coordinator.projects = [original]
            coordinator.restoreMacroPilot()
            preview = try #require(coordinator.macroPilotPreview(for: original))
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
        let historyDirectory = pilotConflict
            ? storage.appendingPathComponent("MacroPilot").appendingPathComponent(profile.id)
            : storage.appendingPathComponent(MacroPreviewModel.directoryName)
        let checkpointDirectory = pilotConflict
            ? MacroPreviewModel.checkoutStateDirectory(in: historyDirectory, checkoutPath: original.path)
            : historyDirectory
        let pending = checkpointDirectory.appendingPathComponent("pending.json")
        let history = historyDirectory.appendingPathComponent("run-history.json")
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
        let recovered = try #require(pilotConflict ? restored.macroPilotPreview(for: original) : restored.macroPreview)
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

    @Test(arguments: [false, true])
    func pausedPushReservesOnlyItsCheckoutAcrossPanelsAndRestart(switchProfile: Bool) async throws {
        let name = "MacroCheckoutFixture-" + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        func source(_ label: String) async throws -> ProjectContext {
            let fixture = MacroPreviewFixture(root: root.appendingPathComponent(label))
            try await fixture.prepare(conflict: false)
            let checkout = await fixture.checkout
            let script = "set -eu\ngit merge-base --is-ancestor refs/remotes/origin/develop HEAD\ngit rev-parse HEAD >> .git/macro-bootstrap-calls\n"
            try script.write(to: checkout.appendingPathComponent("bootstrap.sh"), atomically: true, encoding: .utf8)
            try self.git(["add", "--", "bootstrap.sh"], at: checkout)
            try self.git(["commit", "-m", "Bootstrap fixture " + label], at: checkout)
            return try EnvironmentInspector.project(path: checkout.path)
        }
        let checkoutA = try await source("A")
        let checkoutB = try await source("B")
        let support = root.appendingPathComponent("Storage")
        let runs = root.appendingPathComponent("Runs")
        let profile = try installProfile(in: support)
        let catalogue = support.appendingPathComponent("MacroPilot").appendingPathComponent(profile.id)
        let runStorage = runs.appendingPathComponent(profile.id)
        let helper = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MIMIC_HOST"] ??
                         FileManager.default.currentDirectoryPath + "/.build/debug/TaskHost")
        try #require(FileManager.default.isExecutableFile(atPath: helper.path))
        defaults.set(try JSONEncoder().encode([checkoutB, checkoutA]), forKey: "projects")
        defaults.set(checkoutB.path, forKey: "selectedProject")
        func coordinator() -> TaskCoordinator {
            let model = TaskCoordinator(directory: support, helperURL: helper, xcodeApplications: NoRunningXcode(),
                                        defaults: defaults, macroPilotRunsDirectory: runs)
            model.aiUsage.stop()
            return model
        }
        let model = coordinator()

        // Seed a paused A run in the previous profile-wide format, using only the fixture's local remote.
        let bootstrap = try profile.execution(role: .bootstrap, values: BootstrapOptions.standard(platform: .ios).profileValues)
        var legacy: MacroPreviewModel? = try MacroPreviewModel(directory: catalogue, runsDirectory: runStorage, defaults: defaults,
            pilotProfileID: profile.id, bootstrapDriver: .init(capture: { _, _, _, _ in .init(source: checkoutA, execution: bootstrap) },
                wait: { _, _, admit in #expect(admit) }, cancel: { _ in }, ownsActiveCheckout: { _ in false },
                submitJenkins: { _, _, _, _ in throw MacroBootstrapFailure.unknownJenkins },
                reconcileJenkins: { _ in throw MacroBootstrapFailure.unknownJenkins }))
        let macroA = "checkout-a"
        let titleA = "A · подготовить и отправить"
        legacy?.publish(.init(id: macroA, revision: 0, title: titleA, author: MacroPreviewModel.user, editable: true,
                              appearance: .standard, nodes: [.init(step: .rebase), .init(step: .bootstrap), .init(step: .push)], stars: 0, weekly: 0))
        let runA = UUID()
        legacy?.apply(.init(operation: .launch, macroID: macroA, revision: 1, runID: runA), source: checkoutA)
        try await wait(try #require(legacy), coordinator: model) { legacy?.state.run?.phase == .push }
        let legacyApproval = try #require(legacy?.state.run?.pushConfirmation)
        let fixtureA = try #require(legacy?.state.run?.checkout)
        legacy = nil

        try #require(model.setMacroPilotEnabled(true))
        let previewA = try #require(model.macroPilotPreview(for: checkoutA))
        let previewB = try #require(model.macroPilotPreview(for: checkoutB))
        #expect(previewA !== previewB && previewA.state.run?.phase == .interrupted && previewB.state.run == nil)
        #expect(previewB.entry(macroA)?.title == titleA)
        let alias = root.appendingPathComponent("alias-A")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: URL(fileURLWithPath: checkoutA.path))
        #expect(model.macroPilotPreview(for: .init(path: alias.path, branch: "another-branch")) === previewA)
        previewA.apply(.init(operation: .resume, runID: runA))
        try await wait(previewA, coordinator: model) { previewA.state.run?.phase == .push }
        let approval = try #require(previewA.state.run?.pushConfirmation)
        #expect(approval.id != legacyApproval.id && approval.newSHA == legacyApproval.newSHA)
        #expect(!MacroPreviewModel.hasCheckpoint(in: catalogue))

        let bridge = MimicIntegration(model: model, defaults: defaults)
        let chatA = UUID().uuidString, chatB = UUID().uuidString
        try bridge.workspaceStore.save(.init(checkout: checkoutA.path), for: chatA)
        try bridge.workspaceStore.save(.init(checkout: checkoutB.path), for: chatB)
        func apply(_ command: MacroPreviewModel.Command, to checkout: ProjectContext, chat: String) async throws -> BridgeValue {
            try await bridge.panelRequest(.init(method: "panel_macro_preview", parameters: ["command": try BridgeValue.encode(command),
                "profileID": .string(profile.id), "checkout": .string(checkout.path), "branch": .string(checkout.branch)], threadID: chat))
        }
        let bootstrapMacroID = "checkout-b-bootstrap"
        previewB.publish(.init(id: bootstrapMacroID, revision: 0, title: "Rebase → Bootstrap iOS", author: MacroPreviewModel.user,
                               editable: true, appearance: .standard, nodes: [.init(step: .rebase), .init(step: .bootstrap)],
                               stars: 0, weekly: 0))
        let bootstrapMacro = try #require(previewB.entry(bootstrapMacroID))
        let previewArguments: [String: BridgeValue] = ["macroID": .string(bootstrapMacro.id)]
        let busy = try await bridge.handle(.init(method: "preview_macro", parameters: previewArguments, threadID: chatA))
        let independent = try await bridge.handle(.init(method: "preview_macro", parameters: previewArguments, threadID: chatB))
        #expect(busy["blockers"].array?.map { $0["code"] }.contains(.string("checkoutBusy")) == true)
        #expect(independent["blockers"].array?.map { $0["code"] }.contains(.string("checkoutBusy")) == false)
        #expect(previewA.state.run?.pushConfirmation == approval && previewB.state.run == nil && model.records.isEmpty)

        let runB = UUID()
        let launchB = MacroPreviewModel.Command(operation: .launch, macroID: bootstrapMacro.id, revision: UInt64(bootstrapMacro.revision), runID: runB, live: true)
        let started = try await apply(launchB, to: checkoutB, chat: chatB)
        #expect(started["run"]["id"].string == runB.uuidString)

        var blocked = launchB
        blocked.runID = UUID()
        let refused = try await apply(blocked, to: checkoutA, chat: chatA)
        #expect(refused["run"]["id"].string == runA.uuidString)
        #expect(refused["message"].string?.contains(titleA) == true && refused["message"].string?.contains("push") == true)
        try await wait(previewB, coordinator: model) { previewB.state.run?.phase == .completed }
        let task = try #require(model.records.first { $0.action == .bootstrap })
        #expect(model.records.filter { $0.action == .bootstrap }.count == 1 && task.status == .succeeded)
        let fixtureB = try #require(previewB.state.run?.checkout)
        #expect(task.project.path == ProjectContext(path: fixtureB.path).path)
        #expect(try String(contentsOf: fixtureB.appendingPathComponent(".git/macro-bootstrap-calls"), encoding: .utf8) == task.project.commit + "\n")
        #expect(previewA.state.run?.id == runA && previewA.state.run?.pushConfirmation == approval)
        #expect(FileManager.default.fileExists(atPath: fixtureA.path))
        #expect(previewA.state.history.first(where: { $0.id == runB })?.completedStages == 2)
        #expect(previewB.state.history.first(where: { $0.id == runA })?.phase == .push)

        _ = try await apply(.init(operation: .confirmPush, runID: runA, confirmationID: approval.id,
                                  oldSHA: approval.oldSHA, newSHA: approval.newSHA, live: true), to: checkoutB, chat: chatB)
        #expect(previewA.state.run?.pushConfirmation == approval)
        if switchProfile {
            let data = try Profile11Fixture.data()
            var manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            manifest["id"] = "other-macro-profile"
            manifest["requiredFiles"] = ["other-profile.marker"]
            let staging = root.appendingPathComponent("OtherProfile")
            _ = try Profile11Fixture.install(directory: staging, data: JSONSerialization.data(withJSONObject: manifest))
            let archive = try #require(FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "mimicprofile" })
            await model.startProfileImport(archive, checkout: checkoutA.path)?.value
            #expect(model.activeProfile?.id == "other-macro-profile")
            let recovery = try #require(model.macroPilotPreview(for: checkoutA))
            #expect(recovery === previewA && recovery.state.recoveryOnly && recovery.state.run?.phase == .push)
            #expect(recovery.state.entries.allSatisfy { $0.id == macroA })
            #expect(model.macroPilotPreview(for: checkoutB) == nil)
            let holding = try await apply(launchB, to: checkoutA, chat: chatA)
            #expect(holding["recoveryOnly"] == .bool(true) && holding["run"]["id"].string == runA.uuidString)
        }
        let restarted = coordinator()
        restarted.restoreMacroPilot()
        let restoredA = try #require(restarted.macroPilotPreview(for: checkoutA))
        #expect(restoredA.state.run?.id == runA && restoredA.state.run?.phase == .interrupted)
        if switchProfile {
            #expect(restoredA.state.recoveryOnly && restarted.macroPilotPreview(for: checkoutB) == nil)
            let restoredBridge = MimicIntegration(model: restarted, defaults: defaults)
            let command = MacroPreviewModel.Command(operation: .resume, runID: runA, live: true)
            _ = try await restoredBridge.panelRequest(.init(method: "panel_macro_preview", parameters: [
                "command": try BridgeValue.encode(command), "profileID": .string(profile.id),
                "checkout": .string(checkoutA.path), "branch": .string(checkoutA.branch)], threadID: chatA))
            try await wait(restoredA, coordinator: restarted) { restoredA.state.run?.phase == .push }
            #expect(restoredA.state.run?.pushConfirmation?.id != approval.id)
        } else {
            let restoredB = try #require(restarted.macroPilotPreview(for: checkoutB))
            #expect(restoredB.state.run == nil && restoredB.state.checkoutBlocker == nil)
            #expect(restoredB.state.history.contains { $0.id == runB && $0.phase == .completed })
        }
        #expect(try self.git(["rev-parse", "HEAD"], at: URL(fileURLWithPath: checkoutA.path)) == checkoutA.commit)
        #expect(try self.git(["rev-parse", "HEAD"], at: URL(fileURLWithPath: checkoutB.path)) == checkoutB.commit)
    }

    @Test(arguments: [false, true], [false, true])
    func macroIOSBuildRetriesOnlyItsStep(restart: Bool, missingResources: Bool) async throws {
        let name = "MacroIOSBuildFixture-" + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let fixture = MacroPreviewFixture(root: root.appendingPathComponent("Source"))
        try await fixture.prepare(conflict: false)
        let source = await fixture.checkout
        let support = root.appendingPathComponent("Support")
        let profile = try installProfile(in: support, iosBuild: true)
        let target = try #require(profile.profile.appleTarget)
        let targetURL = source.appendingPathComponent(target.path)
        try FileManager.default.createDirectory(at: targetURL, withIntermediateDirectories: true)
        try "fixture".write(to: targetURL.appendingPathComponent("project.pbxproj"), atomically: true, encoding: .utf8)
        let bootstrap = """
        set -eu
        git merge-base --is-ancestor refs/remotes/origin/develop HEAD
        git rev-parse HEAD >> .git/macro-bootstrap-calls
        \(missingResources ? "" : "/bin/sh restore-resources.sh")
        """
        let recovery = """
        set -eu
        unset DEVELOPER_DIR
        git merge-base --is-ancestor refs/remotes/origin/develop HEAD
        test -s .git/macro-bootstrap-calls
        git rev-parse HEAD >> .git/macro-restore-calls
        if test -f .git/fail-nebula; then exit 9; fi
        if ! test -d FixtureNebula/.git; then
            /usr/bin/git init -q FixtureNebula
            printf 'prepared' > FixtureNebula/resource.txt
            /usr/bin/git -C FixtureNebula add resource.txt
            /usr/bin/git -C FixtureNebula -c user.name=Fixture -c user.email=fixture@example.invalid -c commit.gpgSign=false commit -qm 'Fixture resource'
            /usr/bin/git -C FixtureNebula tag ios_1.2.3
        fi
        /usr/bin/git -C FixtureNebula checkout -q --detach ios_1.2.3
        if test -f .git/stale-nebula; then
            /usr/bin/git -C FixtureNebula -c user.name=Fixture -c user.email=fixture@example.invalid -c commit.gpgSign=false commit --allow-empty -qm 'Wrong version'
        fi
        """
        try bootstrap.write(to: source.appendingPathComponent("bootstrap.sh"), atomically: true, encoding: .utf8)
        try recovery.write(to: source.appendingPathComponent("restore-resources.sh"), atomically: true, encoding: .utf8)
        try "FixtureNebula/\n".write(to: source.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try "version: 1.2.3\n".write(to: source.appendingPathComponent("nebula.yml"), atomically: true, encoding: .utf8)
        try git(["add", "--", "bootstrap.sh", "restore-resources.sh", ".gitignore", "nebula.yml", target.path], at: source)
        try git(["commit", "-m", "Добавить фикстуры сборки"], at: source)
        let project = try EnvironmentInspector.project(path: source.path, appleTarget: target)
        let helper = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MIMIC_HOST"] ??
                         FileManager.default.currentDirectoryPath + "/.build/debug/TaskHost")
        try #require(FileManager.default.isExecutableFile(atPath: helper.path))
        defaults.set(try JSONEncoder().encode([project]), forKey: "projects")
        defaults.set(project.path, forKey: "selectedProject")
        let build = """
        set -eu
        git merge-base --is-ancestor refs/remotes/origin/develop HEAD
        test -s .git/macro-bootstrap-calls
        test "$(git -C FixtureNebula rev-parse HEAD)" = "$(git -C FixtureNebula rev-parse ios_1.2.3)"
        git rev-parse HEAD >> .git/macro-build-calls
        if test "$(wc -l < .git/macro-build-calls)" -eq 1; then exit 7; fi
        """
        func coordinator() -> TaskCoordinator {
            let builds = BuildCoordinator(directory: support, helper: helper, defaults: defaults,
                resolveDeveloper: { _ in "/fixture/Developer" },
                makeCommand: { record, _ in
                    .init(executable: "/bin/sh", arguments: ["-c", build], directory: record.project.path,
                          environment: ["PATH": "/usr/bin:/bin", "TERM": "xterm-256color"])
                }, discover: { _, _, _, _, _ in
                    var catalogue = BuildCatalogue()
                    catalogue.schemes = ["Fixture"]
                    catalogue.configurations = ["Debug"]
                    catalogue.destinations = [
                        .init(id: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB", name: "Fixture TV", platform: .tvos),
                        .init(id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", name: "Fixture iPhone", platform: .ios)
                    ]
                    return catalogue
                })
            let model = TaskCoordinator(directory: support, helperURL: helper, buildCoordinator: builds,
                xcodeApplications: NoRunningXcode(), defaults: defaults, macroPilotRunsDirectory: root.appendingPathComponent("Runs"))
            model.aiUsage.stop()
            return model
        }
        var model = coordinator()
        try #require(model.setMacroPilotEnabled(true))
        var preview = try #require(model.macroPilotPreview(for: project))
        #expect(preview.state.iosBuildPreset?.scheme == "Fixture")
        let entryID = UUID().uuidString
        preview.publish(.init(id: entryID, revision: 0, title: "Сборка приложения", author: MacroPreviewModel.user, editable: true,
                             appearance: .standard, nodes: [.init(step: .rebase), .init(step: .bootstrap), .init(step: .buildIOS)],
                             stars: 0, weekly: 0))
        let runID = UUID()
        var blockedAttempt: UUID?
        preview.apply(.init(operation: .launch, macroID: entryID, revision: 1, runID: runID), source: project)
        try await wait(preview, coordinator: model) { preview.state.recoveryAction == (missingResources ? .restoreBuildResource : .retryBuild) }
        if missingResources {
            let issue = try #require(preview.state.run?.buildIssue)
            let checkout = try #require(preview.state.run?.checkout)
            let initial = try #require(preview.state.history.first { $0.id == runID }?.steps?.last?.result?.builds?.first)
            blockedAttempt = initial.id
            #expect(issue.outcome == .notStarted && issue.short == "Нет Nebula")
            #expect(issue.cause.contains("Nebula") && issue.nextStep.contains("Восстановите ресурсы"))
            #expect(preview.state.recoveryAction?.title(for: try #require(preview.state.run)) == "Восстановить Nebula")
            #expect(initial.title == "Сборка не началась" && !initial.canOpenBuild)
            #expect(model.builds.records.isEmpty && !FileManager.default.fileExists(atPath: checkout.appendingPathComponent(".git/macro-build-calls").path))
            let bootstrapID = try #require(model.records.first { $0.action == .bootstrap }?.id)
            let reflog = try git(["reflog", "--format=%H %gs"], at: checkout)
            let failureFlag = checkout.appendingPathComponent(restart ? ".git/stale-nebula" : ".git/fail-nebula")
            try "yes".write(to: failureFlag, atomically: true, encoding: .utf8)
            preview.apply(.init(operation: .resume, runID: runID))
            try await wait(preview, coordinator: model) { preview.state.recoveryAction == .restoreBuildResource }
            let interrupted = try #require(preview.state.run)
            let failure = try #require(preview.state.history.first { $0.id == runID }?.steps?.last?.result?.resourceRecoveries?.last)
            #expect(failure.status == .failed && failure.message.contains(restart ? "Требуется версия 1.2.3" : "кодом 9"))
            #expect(interrupted.phase == .interrupted && interrupted.completedStages == 2 && interrupted.buildIssue?.cause == failure.message)
            #expect(model.builds.records.isEmpty)
            #expect(model.records.last?.project.path == checkout.path && model.records.last?.profileExecution?.actionID == "restore-resources")
            #expect(try git(["reflog", "--format=%H %gs"], at: checkout) == reflog)
            if restart {
                model = coordinator()
                model.restoreMacroPilot()
                preview = try #require(model.macroPilotPreview(for: project))
                #expect(preview.state.run?.buildIssue?.cause == failure.message && preview.state.recoveryAction == .restoreBuildResource)
                #expect(preview.state.history.first { $0.id == runID }?.steps?.last?.result?.resourceRecoveries == [failure])
                #expect(model.builds.records.isEmpty)
            }
            try FileManager.default.removeItem(at: failureFlag)
            preview.apply(.init(operation: .resume, runID: runID))
            try await wait(preview, coordinator: model) { preview.state.recoveryAction == .retryBuild }
            let recovered = try #require(preview.state.history.first { $0.id == runID }?.steps?.last?.result?.resourceRecoveries)
            #expect(recovered.map(\.status) == [.failed, .restored])
            #expect(recovered.last?.message.contains("Подтверждена версия 1.2.3") == true)
            #expect(model.records.filter { $0.action == .bootstrap }.map(\.id) == [bootstrapID])
            #expect(try git(["reflog", "--format=%H %gs"], at: checkout) == reflog)
            #expect(!FileManager.default.fileExists(atPath: source.appendingPathComponent("FixtureNebula").path))
        }
        let failed = try #require(model.builds.records.first)
        let compilerIssue = try #require(preview.state.run?.buildIssue)
        #expect(compilerIssue.outcome == .failed && compilerIssue.short == "Ошибка Xcode")
        #expect(compilerIssue.cause.contains("код выхода 7") && compilerIssue.nextStep.contains("вывод Xcode"))
        let bootstrapID = try #require(model.records.first { $0.action == .bootstrap }?.id)
        let checkout = try #require(preview.state.run?.checkout)
        let reflog = try git(["reflog", "--format=%H %gs"], at: checkout)
        let rebasedSHA = try git(["rev-parse", "HEAD"], at: checkout)
        #expect(rebasedSHA != project.commit)
        #expect(failed.project.path == ProjectContext(path: checkout.path).path && failed.project.commit == rebasedSHA)
        #expect(failed.parameters.operation == .build && failed.parameters.platform == .ios)
        #expect(failed.parameters.destinationID == "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")
        #expect(failed.status == .failed && failed.exitCode == 7)
        let history = try #require(preview.state.history.first { $0.id == runID })
        #expect(history.steps?.map(\.status) == [.completed, .completed, .failed])
        #expect(history.steps?.last?.result?.builds?.last?.id == failed.id)
        if restart {
            model = coordinator()
            model.restoreMacroPilot()
            preview = try #require(model.macroPilotPreview(for: project))
            #expect(preview.state.run?.id == runID && preview.state.recoveryAction == .retryBuild)
            #expect(preview.state.run?.buildIssue == compilerIssue)
            #expect(model.builds.records.map(\.id) == [failed.id])
            #expect(preview.state.history.first { $0.id == runID }?.steps == history.steps)
        }
        preview.apply(.init(operation: .resume, runID: runID))
        try await wait(preview, coordinator: model) { preview.state.run?.phase == .completed }
        let records = model.builds.records
        #expect(records.map(\.status) == [.failed, .succeeded])
        #expect(records.map(\.exitCode) == [7, 0])
        #expect(records.last?.id != failed.id && records.last?.project == failed.project && records.last?.parameters == failed.parameters)
        #expect(model.records.filter { $0.action == .bootstrap }.map(\.id) == [bootstrapID])
        #expect(try git(["reflog", "--format=%H %gs"], at: checkout) == reflog)
        #expect(try git(["rev-parse", "HEAD"], at: source) == project.commit)
        #expect(try String(contentsOf: checkout.appendingPathComponent(".git/macro-bootstrap-calls"), encoding: .utf8) == rebasedSHA + "\n")
        #expect(try String(contentsOf: checkout.appendingPathComponent(".git/macro-build-calls"), encoding: .utf8) == (rebasedSHA + "\n") + (rebasedSHA + "\n"))

        let reopened = coordinator()
        reopened.restoreMacroPilot()
        let restored = try #require(reopened.macroPilotPreview(for: project))
        let saved = try #require(restored.state.history.first { $0.id == runID })
        #expect(saved.steps?.map(\.status) == [.completed, .completed, .completed])
        let attempts = try #require(saved.steps?.last?.result?.builds)
        #expect(saved.steps?.last?.result?.resourceRecoveries?.map(\.status) == (missingResources ? [.failed, .restored] : nil))
        #expect(attempts.map(\.id) == [blockedAttempt].compactMap { $0 } + records.map(\.id))
        #expect(attempts.suffix(2).map(\.status) == [.failed, .succeeded])
        #expect(attempts.suffix(2).map(\.exitCode) == [7, 0])
        #expect(attempts.dropLast().last?.title == "Сборка завершилась с ошибкой")
        var opened: UUID?
        restored.showBuild = { opened = $0 }
        restored.apply(.init(operation: .openBuild, runID: runID, buildID: UUID()))
        #expect(opened == nil)
        restored.apply(.init(operation: .openBuild, runID: runID, buildID: failed.id))
        #expect(opened == failed.id)
    }

    @Test(arguments: [false, true])
    func importedMacroTemplateRunsWithMainAndRetriesOnlyItsAction(withAction: Bool) async throws {
        let name = "MacroTemplateFixture-" + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
        let source = root.appendingPathComponent("Source")
        let target = AppleTarget(path: "Fixture.xcodeproj")
        let support = root.appendingPathComponent("Support")
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: source.appendingPathComponent(target.path), withIntermediateDirectories: true)
        try git(["init", "-b", "main"], at: source)
        try "fixture".write(to: source.appendingPathComponent(target.path + "/project.pbxproj"), atomically: true, encoding: .utf8)
        try """
        set -eu
        git merge-base --is-ancestor refs/remotes/origin/main HEAD
        git rev-parse HEAD >> .git/bootstrap-calls
        """.write(to: source.appendingPathComponent("bootstrap.sh"), atomically: true, encoding: .utf8)
        try """
        set -eu
        test "$1" = release
        test -s .git/bootstrap-calls
        git rev-parse HEAD >> .git/action-calls
        if test "$(wc -l < .git/action-calls)" -lt 3; then exit 9; fi
        printf 'verified' > .git/action-receipt
        """.write(to: source.appendingPathComponent("prepare-fixture.sh"), atomically: true, encoding: .utf8)
        try git(["add", "."], at: source)
        try git(["commit", "-m", "Добавить файлы фикстуры"], at: source)
        if withAction {
            try git(["branch", "feature/vmaslov/macro-fixture"], at: source)
            try git(["commit", "--allow-empty", "-m", "Продвинуть базу main"], at: source)
            try git(["update-ref", "refs/remotes/origin/main", "HEAD"], at: source)
            try git(["switch", "feature/vmaslov/macro-fixture"], at: source)
            try git(["commit", "--allow-empty", "-m", "Продвинуть ветку фикстуры"], at: source)
        }
        let project = try EnvironmentInspector.project(path: source.path, appleTarget: target)
        defaults.set(try JSONEncoder().encode([project]), forKey: "projects")
        defaults.set(project.path, forKey: "selectedProject")

        var data = try #require(JSONSerialization.jsonObject(with: Profile11Fixture.data()) as? [String: Any])
        var actions = try #require(data["actions"] as? [[String: Any]])
        let interface = try #require(data["interface"] as? [String: Any])
        let bindings = try #require(interface["bindings"] as? [[String: Any]])
        let bootstrapID = try #require(bindings.first { $0["role"] as? String == "bootstrap" }?["actionID"] as? String)
        let bootstrap = try #require(actions.firstIndex { $0["id"] as? String == bootstrapID })
        actions[bootstrap]["steps"] = [["executable": "/bin/sh", "directory": "${checkout}", "arguments": ["${checkout}/bootstrap.sh"]]]
        actions[bootstrap]["requiredFiles"] = ["bootstrap.sh"]
        actions[bootstrap]["requiredTools"] = ["git"]
        actions.append(["id": "prepare-fixture", "title": "Подготовить фикстуру", "presentation": "regular",
                        "mcpAllowed": false, "logPolicy": "boundedSanitized", "requiresXcodeQuit": false,
                        "requiredFiles": ["prepare-fixture.sh"], "requiredTools": ["git"],
                        "parameters": [["id": "variant", "title": "Вариант", "kind": "choice",
                                        "defaultValue": "debug", "choices": ["debug", "release"], "required": true]],
                        "steps": [["executable": "/bin/sh", "arguments": ["${checkout}/prepare-fixture.sh", "${variant}"], "directory": "${checkout}"]]])
        data["actions"] = actions
        data["appleTarget"] = ["path": target.path]
        data["macroIOSBuild"] = ["scheme": "Fixture", "configuration": "Debug"]
        data["macroActionIDs"] = ["prepare-fixture"]
        var steps: [[String: Any]] = [["kind": "buildIOS"]]
        if withAction {
            steps.insert(contentsOf: [["kind": "rebase", "base": "origin/main"], ["kind": "bootstrap"],
                                      ["kind": "profileAction", "actionID": "prepare-fixture", "parameters": ["variant": "release"]]], at: 0)
        }
        data["macroTemplates"] = [["id": "team-build", "title": "Командная сборка", "steps": steps]]
        if withAction {
            var invalid = data
            invalid["macroActionIDs"] = []
            #expect(throws: ProfileError.action) {
                try Profile11Fixture.install(directory: root.appendingPathComponent("Rejected"),
                                             data: JSONSerialization.data(withJSONObject: invalid))
            }
        }
        _ = try Profile11Fixture.install(directory: support, data: JSONSerialization.data(withJSONObject: data))
        let helper = URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/.build/debug/TaskHost")
        try #require(FileManager.default.isExecutableFile(atPath: helper.path))
        let build = """
        set -eu
        if git show-ref --verify --quiet refs/remotes/origin/develop; then exit 11; fi
        \(withAction ? "test -s .git/action-receipt" : "test \"$(git branch --show-current)\" = main")
        git rev-parse HEAD >> .git/build-calls
        """
        func coordinator() -> TaskCoordinator {
            let builds = BuildCoordinator(directory: support, helper: helper, defaults: defaults,
                resolveDeveloper: { _ in "/fixture/Developer" }, makeCommand: { record, _ in
                    .init(executable: "/bin/sh", arguments: ["-c", build], directory: record.project.path,
                          environment: ["PATH": "/usr/bin:/bin", "TERM": "xterm-256color"])
                }, discover: { _, _, _, _, _ in
                    var catalogue = BuildCatalogue()
                    catalogue.schemes = ["Fixture"]
                    catalogue.configurations = ["Debug"]
                    catalogue.destinations = [.init(id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", name: "Fixture iPhone", platform: .ios)]
                    return catalogue
                })
            let model = TaskCoordinator(directory: support, helperURL: helper, buildCoordinator: builds,
                xcodeApplications: NoRunningXcode(), defaults: defaults, macroPilotRunsDirectory: root.appendingPathComponent("Runs"))
            model.aiUsage.stop()
            return model
        }
        var model = coordinator()
        try #require(model.setMacroPilotEnabled(true))
        var preview = try #require(model.macroPilotPreview(for: project))
        let entry = try #require(preview.entry("profile:team-build"))
        #expect(!entry.editable && entry.title == "Командная сборка")
        #expect(entry.nodes.first?.rebaseBase == (withAction ? "origin/main" : nil))
        let runID = UUID()
        preview.apply(.init(operation: .launch, macroID: entry.id, revision: UInt64(entry.revision), runID: runID), source: project)
        if withAction {
            try await wait(preview, coordinator: model) { preview.state.recoveryAction == .retryProfileAction }
            let initial = try #require(preview.state.run)
            let first = try #require(preview.state.profileActionAttemptID)
            let checkout = initial.checkout
            let reflog = try git(["reflog", "--format=%H %gs"], at: checkout)
            #expect(initial.completedStages == 2 && initial.failure?.contains("кодом 9") == true)
            #expect(model.builds.records.isEmpty)
            model = coordinator()
            model.restoreMacroPilot()
            preview = try #require(model.macroPilotPreview(for: project))
            #expect(preview.state.profileActionAttemptID == first)
            preview.apply(.init(operation: .resume, runID: runID, profileActionAttemptID: first))
            try await wait(preview, coordinator: model) { preview.state.recoveryAction == .retryProfileAction }
            let second = try #require(preview.state.profileActionAttemptID)
            #expect(second != first)
            preview.apply(.init(operation: .resume, runID: runID, profileActionAttemptID: first))
            #expect(preview.state.profileActionAttemptID == second && model.builds.records.isEmpty)
            preview.apply(.init(operation: .resume, runID: runID, profileActionAttemptID: second))
            try await wait(preview, coordinator: model) { preview.state.run?.phase == .completed }
            #expect(try git(["reflog", "--format=%H %gs"], at: checkout) == reflog)
            #expect(try String(contentsOf: checkout.appendingPathComponent(".git/bootstrap-calls"), encoding: .utf8)
                .split(separator: "\n").count == 1)
            let history = try #require(preview.state.history.first { $0.id == runID })
            #expect(history.steps?[2].result?.profileActions?.map(\.status) == [.failed, .failed, .succeeded])
            #expect(model.records.filter { $0.profileExecution?.actionID == "prepare-fixture" }.count == 3)
        } else {
            try await wait(preview, coordinator: model) { preview.state.run?.phase == .completed }
            #expect(model.records.isEmpty)
        }
        let checkout = try #require(preview.state.run?.checkout)
        #expect(try String(contentsOf: checkout.appendingPathComponent(".git/build-calls"), encoding: .utf8).split(separator: "\n").count == 1)
        #expect(model.builds.records.map(\.status) == [.succeeded])
        #expect(try git(["rev-parse", "HEAD"], at: source) == project.commit)
    }

    @Test(arguments: [false, true])
    func reviewChecksPinBaseAndKeepAttemptArtifacts(agentReview: Bool) async throws {
        let name = "MacroReviewChecks-" + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
        let source = root.appendingPathComponent("source")
        let support = root.appendingPathComponent("Application Support")
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let driver = source.appendingPathComponent("BuildTools/Utils/review_checks.py")
        try FileManager.default.createDirectory(at: driver.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: driver)
        let script = """
        set -eu
        case "$1" in --review-checks) ;; *) exit 1 ;; esac
        test "$3" = --base && test "$5" = --out
        test "$4" = "$(git rev-parse refs/mimic/review-base)"
        test "$2" = "$(git merge-base HEAD "$4")"
        out="$6"
        mkdir -p "$out/steps" "$out/format"
        printf '{"status":"running"}' > "$out/steps/l10n.json"
        sleep 1
        printf 'Отчёт\n' > "$out/report.md"
        printf 'Патч\n' > "$out/format/format.patch"
        printf '{"formatFiles":1,"localizationFindings":2}' > "$out/result.json"
        for step in l10n format report; do printf '{"status":"ok"}' > "$out/steps/$step.json"; done
        if test ! -f .git/review-fixture-attempt; then
          touch .git/review-fixture-attempt
          printf '{"status":"failed"}' > "$out/steps/l10n.json"
          exit 1
        fi
        """
        try script.write(to: source.appendingPathComponent("utils.sh"), atomically: true, encoding: .utf8)
        let skill = source.appendingPathComponent(".agents/skills/ivi-code-review/SKILL.md")
        try FileManager.default.createDirectory(at: skill.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "Правила ревью из базы.".write(to: skill, atomically: true, encoding: .utf8)
        let changed = source.appendingPathComponent("Changed.swift")
        try "func LoadItem() -> Int { 0 }".write(to: changed, atomically: true, encoding: .utf8)
        try "func check() { assert(LoadItem() == 0) }".write(to: source.appendingPathComponent("CallerTests.swift"), atomically: true, encoding: .utf8)
        try git(["init", "--initial-branch=feature/review-checks"], at: source)
        try git(["add", "."], at: source)
        try git(["commit", "-m", "Основа проверки"], at: source)
        let base = try git(["rev-parse", "HEAD"], at: source)
        try git(["update-ref", "refs/remotes/origin/release/fixture", base], at: source)
        try "Документ перезаписан в ветке.".write(to: skill, atomically: true, encoding: .utf8)
        try "func LoadItem() -> Int { 1 }\nlet apiKey = \"sk-fixtureSecret00001\"".write(to: changed, atomically: true, encoding: .utf8)
        try git(["commit", "-am", "Изменения ветки"], at: source)
        let project = try EnvironmentInspector.project(path: source.path)
        let reference = "origin/release/fixture"
        #expect(throws: MacroReleaseDiagnostics.Failure.self) {
            try MacroReleaseDiagnostics.inspectReview(project, base: "origin/develop")
        }
        let review = try MacroReleaseDiagnostics.inspectReview(project, base: reference)
        #expect(review.reviewBase?.sha == base && review.reviewBase?.ancestor == base)
        try git(["update-ref", "refs/remotes/origin/release/fixture", project.commit], at: source)
        #expect(throws: MacroReleaseDiagnostics.Failure.self) { try review.verifySource() }
        try git(["update-ref", "refs/remotes/origin/release/fixture", base], at: source)
        let untracked = source.appendingPathComponent("Untracked.swift")
        try Data().write(to: untracked)
        #expect(throws: MacroReleaseDiagnostics.Failure.self) {
            try MacroReleaseDiagnostics.inspectReview(project, base: reference)
        }
        try FileManager.default.removeItem(at: untracked)

        _ = try installProfile(in: support, reviewChecks: true, agentReview: agentReview)
        let helper = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MIMIC_HOST"] ??
                         FileManager.default.currentDirectoryPath + "/.build/debug/TaskHost")
        try #require(FileManager.default.isExecutableFile(atPath: helper.path))
        let runner = MacroReviewAgentFixture()
        let analysis = AnalysisCoordinator(makeRunner: { runner })
        let model = TaskCoordinator(directory: support, helperURL: helper, xcodeApplications: NoRunningXcode(),
                                    defaults: defaults, analysis: analysis, macroPilotRunsDirectory: root.appendingPathComponent("runs"))
        model.aiSettings.settings.codexPath = "/bin/echo"
        model.projects = [project]
        model.selectedProjectPath = project.path
        model.saveProjects()
        try #require(model.setMacroPilotEnabled(true))
        let preview = try #require(model.macroPilotPreview(for: project))
        let entry = try #require(preview.entry("profile:review-checks"))
        #expect(preview.hasReviewChecks(entry))
        #expect(preview.hasAgentReview(entry) == agentReview)
        #expect(preview.state.pins.ids.isEmpty)
        if agentReview {
            let confirmation = UUID()
            preview.apply(.init(operation: .reviewDiagnostics, macroID: entry.id, diagnosticsConfirmationID: confirmation,
                                reviewBase: reference), source: project)
            try await wait(preview, coordinator: model) { preview.state.diagnosticsReview?.ready == true }
            #expect(preview.state.diagnosticsReview?.baseSHA == base)
            preview.apply(.init(operation: .launch, macroID: entry.id, revision: UInt64(entry.revision), runID: UUID(),
                                diagnosticsConfirmationID: confirmation), source: project)
        } else {
            try git(["update-ref", "refs/remotes/origin/develop", base], at: source)
            try git(["update-ref", "refs/remotes/origin/release/fixture", project.commit], at: source)
            #expect(preview.launchFromIsland(entry, source: project) == nil)
            #expect(preview.state.diagnosticsReview == nil)
        }
        let runID = try #require(preview.state.run?.id)
        try await wait(preview, coordinator: model) { preview.state.run?.diagnosticsStage == "Локализация" }
        let checkout = try #require(preview.state.run?.checkout)
        #expect(try git(["rev-parse", "refs/mimic/review-base"], at: checkout) == base)
        try await wait(preview, coordinator: model) { preview.state.run?.phase == .interrupted }
        let first = try #require(preview.state.run?.stepResults?[0]?.profileActions?.last)
        #expect(first.reviewOutcome == .failed)
        #expect(runner.prompts.isEmpty)
        preview.apply(.init(operation: .resume, runID: runID, profileActionAttemptID: first.id))
        if agentReview {
            try await wait(preview, coordinator: model) { preview.state.recoveryAction == .retryAgentReview }
            let pending = try #require(preview.state.run?.stepResults?[0]?.profileActions?.last)
            #expect(pending.agentReviewFailed == true)
            #expect(pending.diagnosticsArtifacts == [.report, .patch])
            #expect(runner.prompts.count == 2)
            preview.apply(.init(operation: .resume, runID: runID, profileActionAttemptID: pending.id))
            try await wait(preview, coordinator: model) { preview.state.run?.phase == .completed }
            let result = try #require(preview.state.history.first { $0.id == runID }?.steps?.first?.result?.profileActions?.last)
            #expect(result.id == pending.id)
            #expect(result.agentReviewFailed == false)
            #expect(result.diagnosticsArtifacts == [.report, .patch, .agentReview])
            #expect(runner.prompts.count == 4)
            let prompt = try #require(runner.prompts.last)
            #expect(prompt.contains("Правила ревью из базы."))
            #expect(prompt.contains("CallerTests.swift") && prompt.contains("assert(LoadItem() == 0)"))
            #expect(!prompt.contains("Документ перезаписан в ветке."))
            #expect(!prompt.contains("sk-fixtureSecret00001"))
            #expect(prompt.contains("Babylon: 2") && prompt.contains(project.commit))
            let output = MacroReleaseDiagnostics.output(in: support, attemptID: result.id)
            let report = try #require(MacroReleaseDiagnostics.Artifact.agentReview.file(in: output))
            #expect(try String(contentsOf: report, encoding: .utf8).contains("Тест ожидает прежнее значение"))
            var opened: MacroReleaseDiagnostics.Artifact?
            preview.showDiagnosticsOutput = { _, artifact in opened = artifact }
            preview.apply(.init(operation: .openDiagnosticsArtifact, runID: runID, profileActionAttemptID: result.id,
                                diagnosticsArtifact: .agentReview))
            #expect(opened == .agentReview)
            #expect(model.records.filter { $0.profileExecution?.actionID == "review-checks" }.count == 2)
        }
        try await wait(preview, coordinator: model) { preview.state.run?.phase == .completed }
        let attempts = try #require(preview.state.history.first { $0.id == runID }?.steps?.first?.result?.profileActions)
        #expect(attempts.map(\.reviewOutcome) == [.failed, .findings])
        #expect(Set(attempts.map(\.id)).count == 2)
        if !agentReview { #expect(runner.prompts.isEmpty) }
        for attempt in attempts {
            let directory = MacroReleaseDiagnostics.output(in: support, attemptID: attempt.id)
            #expect(MacroReleaseDiagnostics.Artifact.report.file(in: directory) != nil)
            #expect(MacroReleaseDiagnostics.Artifact.patch.file(in: directory) != nil)
        }
        #expect(try git(["status", "--porcelain"], at: source).isEmpty)
        #expect(try git(["remote"], at: source).isEmpty)
        #expect(try git(["rev-parse", "HEAD"], at: source) == project.commit)
    }

    @Test
    func releaseDiagnosticsStartsFromIslandAndKeepsEveryAttemptAfterCleanup() async throws {
        let name = "MacroDiagnostics-" + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
        let source = root.appendingPathComponent("source")
        let support = root.appendingPathComponent("Application Support")
        let runs = root.appendingPathComponent("runs")
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let nebulaPath = "Frameworks/NebulaGenerated/Sources/NebulaGenerated/Generated"
        let nebula = source.appendingPathComponent(nebulaPath)
        let driver = source.appendingPathComponent("BuildTools/Utils/ReleaseDiagnostics/release_diagnostics.sh")
        try FileManager.default.createDirectory(at: nebula, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: driver.deletingLastPathComponent(), withIntermediateDirectories: true)
        try git(["init", "--initial-branch=main"], at: nebula)
        try git(["commit", "--allow-empty", "-m", "Ресурсы"], at: nebula)
        try git(["remote", "add", "origin", nebula.path], at: nebula)
        try (nebulaPath + "\n").write(to: source.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try "# simulated diagnostics".write(to: driver, atomically: true, encoding: .utf8)
        let script = """
        set -eu
        case "$1" in --release-diagnostics) ;; *) exit 1 ;; esac
        test "$2" = refs/tags/26.11.0
        test "$3" = --platforms && test "$4" = ios,tvos && test "$5" = --out
        test -d \(nebulaPath)/.git
        git rev-parse --verify "$2^{commit}"
        out="$6"
        mkdir -p "$out/steps" "$out/format"
        printf '{"status":"running"}' > "$out/steps/warnings.json"
        sleep 1
        printf 'Отчёт: %s\n' "$out" > "$out/report.md"
        printf 'Патч\n' > "$out/format/format.patch"
        for step in l10n format warnings memory-ios tsan-ios asan-ios memory-tvos tsan-tvos asan-tvos report; do
          printf '{"status":"ok"}' > "$out/steps/$step.json"
        done
        if test ! -f .git/stub-first-attempt; then
          touch .git/stub-first-attempt
          printf '{"status":"failed"}' > "$out/steps/warnings.json"
        fi
        """
        try script.write(to: source.appendingPathComponent("utils.sh"), atomically: true, encoding: .utf8)
        try git(["init", "--initial-branch=feature/release-diagnostics"], at: source)
        try git(["add", "."], at: source)
        try git(["commit", "-m", "Прошлый релиз"], at: source)
        try git(["tag", "-am", "Прошлый релиз", "26.11.0"], at: source)
        try git(["commit", "--allow-empty", "-m", "Диагностика релиза"], at: source)
        try git(["tag", "26.12.0"], at: source)
        let project = try EnvironmentInspector.project(path: source.path)
        try #expect(MacroReleaseDiagnostics.inspect(project).tag == "26.11.0")
        let profile = try installProfile(in: support, releaseDiagnostics: true)
        let helper = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MIMIC_HOST"] ??
                         FileManager.default.currentDirectoryPath + "/.build/debug/TaskHost")
        try #require(FileManager.default.isExecutableFile(atPath: helper.path))
        let model = TaskCoordinator(directory: support, helperURL: helper, xcodeApplications: NoRunningXcode(),
                                    defaults: defaults, macroPilotRunsDirectory: runs)
        model.projects = [project]
        model.selectedProjectPath = project.path
        model.saveProjects()
        try #require(model.setMacroPilotEnabled(true))
        let preview = try #require(model.macroPilotPreview(for: project))
        let entry = try #require(preview.state.entries.first(where: { preview.hasReleaseDiagnostics($0) }))
        #expect(entry.appearance == (try MacroLauncherAppearance(emoji: "🔍", tone: .teal)))
        for id in preview.state.pins.ids where id != entry.id {
            preview.apply(.init(operation: .unpin, macroID: id, revision: preview.state.pins.revision))
        }
        preview.apply(.init(operation: .pin, macroID: entry.id, revision: preview.state.pins.revision))
        for index in 1...4 {
            let id = "island-diagnostics-\(index)"
            preview.publish(.init(id: id, revision: 0, title: id, author: MacroPreviewModel.user, editable: true,
                                  appearance: .standard, nodes: [.init(step: .rebase)], stars: 0, weekly: 0))
            preview.apply(.init(operation: .pin, macroID: id, revision: preview.state.pins.revision))
        }
        #expect(preview.pinDescription(entry) == "Проверки iOS и tvOS, отчёт и патч SwiftFormat.")
        _ = NSApplication.shared
        model.motionSettings.reduceMotionOverride = true
        let display = MacroIslandDisplay(visible: NSRect(x: 0, y: 0, width: 1000, height: 600), notch: nil)
        let island = MacroIslandPanel(model: model, defaults: defaults, display: { display },
                                     pointerLocation: { NSPoint(x: -100, y: -100) })
        defer { island.stop() }
        island.toggle()
        let restingFrame = island.window.frame
        #expect(restingFrame.size == NSSize(width: 156, height: 6))
        #expect(island.pins.count == 5 && island.pins.contains(entry.id) && island.source == project && !island.expanded)
        island.hoverChanged(true)
        #expect(island.expanded)
        island.activateHeader()
        island.activateHeader()
        #expect(!island.expanded)
        island.revealFromKeyboard()
        #expect(island.expanded && island.keyboardFocus > 0)
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                   timestamp: 0, windowNumber: island.window.windowNumber,
                                                   context: nil, characters: "\u{001B}", charactersIgnoringModifiers: "\u{001B}",
                                                   isARepeat: false, keyCode: 53))
        island.window.sendEvent(escape)
        #expect(!island.expanded)
        preview.apply(.init(operation: .launch, macroID: entry.id, revision: UInt64(entry.revision), runID: UUID()), source: project)
        #expect(preview.state.run == nil && model.records.isEmpty)
        var openedActivityWindow = false
        preview.setAlwaysOnWindow = { _, _, _ in openedActivityWindow = true }
        preview.apply(.init(operation: .alwaysOn, macroID: entry.id, alwaysOn: true))
        island.launchPin(entry)
        let runID = try #require(preview.state.run?.id)
        #expect(preview.state.diagnosticsReview == nil)
        #expect(!openedActivityWindow)
        island.launchPin(entry)
        #expect(preview.state.run?.id == runID)
        try await wait(preview, coordinator: model) { preview.state.run?.diagnosticsStage == "Анализ предупреждений" }
        island.update()
        #expect(island.activity.first?.status == "Анализ предупреждений")
        #expect(island.activity.first?.log != nil)
        #expect(island.progressActivity?.id == runID)
        #expect(island.window.frame.width == restingFrame.width && island.window.frame.maxY == restingFrame.maxY)
        #expect(island.window.frame.height == 11)
        try await checkIslandProgress(island, status: "Анализ предупреждений", renderName: "island-collapsed-running")
        island.hoverChanged(true)
        #expect(island.window.frame.size == NSSize(width: 272, height: 75))
        #expect(island.window.frame.maxY == restingFrame.maxY)
        #expect(island.expandedSize == NSSize(width: 272, height: 64))
        try await checkIslandProgress(island, status: "Анализ предупреждений", renderName: "island-expanded-running")
        try await wait(preview, coordinator: model) { preview.state.recoveryAction == .retryProfileAction }
        island.update()
        #expect(island.progressActivity?.phase == .interrupted)
        let failure = try #require(preview.state.run?.failure)
        try await checkIslandProgress(island, status: failure, renderName: "island-expanded-waiting")
        let firstID = try #require(preview.state.profileActionAttemptID)
        #expect(model.records.first?.status == .failed)
        #expect(model.records.first?.logPath != nil)
        preview.apply(.init(operation: .resume, runID: runID, profileActionAttemptID: firstID))
        try await wait(preview, coordinator: model) { preview.state.run?.phase == .completed }
        island.update()
        #expect(island.activity.first?.status == "Отчёт готов")
        #expect(island.progressActivity == nil)
        #expect(island.window.frame.size == NSSize(width: 272, height: 75))
        #expect(island.progressPresentation?.progress.roles == [.success])
        try await checkIslandProgress(island, status: "Выполнено", completed: 1, renderName: "island-expanded-completed")
        let isolated = try #require(preview.state.run?.checkout)
        let secondID = try #require(model.records.last?.id)
        #expect(island.activity.first?.report == secondID)
        #expect(firstID != secondID)
        try FileManager.default.removeItem(at: isolated.deletingLastPathComponent())
        #expect(try git(["status", "--porcelain"], at: source).isEmpty)
        #expect(try git(["rev-parse", "HEAD"], at: source) == project.commit)
        let restored = TaskCoordinator(directory: support, helperURL: helper, xcodeApplications: NoRunningXcode(),
                                       defaults: defaults, macroPilotRunsDirectory: runs)
        restored.projects = [project]
        restored.restoreMacroPilot()
        let saved = try #require(restored.macroPilotPreview(for: project)?.state.history.first(where: { $0.id == runID }))
        #expect(saved.steps?.first?.result?.profileActions?.map(\.id) == [firstID, secondID])
        #expect(saved.steps?.first?.result?.profileActions?.map(\.status) == [.failed, .succeeded])
        for id in [firstID, secondID] {
            let output = MacroReleaseDiagnostics.output(in: support, attemptID: id)
            #expect(MacroReleaseDiagnostics.Artifact.report.file(in: output) != nil)
            #expect(MacroReleaseDiagnostics.Artifact.patch.file(in: output) != nil)
        }
        #expect(profile.profile.macroActions.first?.allowsMCP == false)
        let pinned = try MacroReleaseDiagnostics.inspect(project)
        try git(["tag", "-f", "26.11.0"], at: source)
        #expect(throws: MacroReleaseDiagnostics.Failure.tagChanged) { try pinned.verifySource() }
        try git(["tag", "-d", "26.11.0", "26.12.0"], at: source)
        #expect(throws: MacroReleaseDiagnostics.Failure.tagMissing) { _ = try MacroReleaseDiagnostics.inspect(project) }
        island.launchPin(entry)
        try await wait(preview, coordinator: model) { preview.state.run?.phase == .failed }
        island.update()
        let reason = try #require(MacroReleaseDiagnostics.Failure.tagMissing.errorDescription)
        #expect(island.progressPresentation?.progress.roles == [.error])
        #expect(model.records.count == 2)
        try await checkIslandProgress(island, status: reason, renderName: "island-expanded-failed")
        let feedbackDeadline = ContinuousClock.now + .seconds(5)
        while island.progressPresentation != nil && ContinuousClock.now < feedbackDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(island.progressPresentation == nil)
        #expect(island.window.frame.size == NSSize(width: 272, height: 64))
    }

    @Test(arguments: [true, false])
    func cancellingMacroRetractsIslandProgressAfterClosingItsPopover(expanded: Bool) async throws {
        _ = NSApplication.shared
        let suite = "Mimic-cancel-island-" + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let source = root.appendingPathComponent("Source")
        let support = root.appendingPathComponent("Support")
        let defaults = try #require(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try git(["init", "-b", "feature/fixture"], at: source)
        try git(["commit", "--allow-empty", "-m", "Базовый коммит"], at: source)
        try git(["update-ref", "refs/remotes/origin/develop", "HEAD"], at: source)
        let project = try EnvironmentInspector.project(path: source.path)
        _ = try installProfile(in: support)
        let model = TaskCoordinator(directory: support, defaults: defaults, macroPilotRunsDirectory: root.appendingPathComponent("Runs"))
        model.projects = [project]
        model.selectedProjectPath = project.path
        model.motionSettings.reduceMotionOverride = true
        try #require(model.setMacroPilotEnabled(true))
        let preview = try #require(model.macroPilotPreview(for: project))
        let id = UUID().uuidString
        preview.publish(.init(id: id, revision: 0, title: "Rebase для проверки отмены", author: MacroPreviewModel.user, editable: true,
                              appearance: .standard, nodes: [.init(step: .rebase)], stars: 0, weekly: 0))
        let entry = try #require(preview.entry(id))
        let notch = NSRect(x: 410, y: 760, width: 180, height: 32)
        let display = MacroIslandDisplay(visible: NSRect(x: 0, y: 0, width: 1000, height: 760), notch: notch)
        let island = MacroIslandPanel(model: model, defaults: defaults, display: { display }, pointerLocation: { .zero })
        defer { island.stop() }
        island.toggle()
        if expanded { island.revealFromKeyboard() }
        let restingFrame = island.window.frame
        island.launchPin(entry)
        let activity = try #require(island.progressActivity)
        let withProgress = island.window.frame
        #expect(withProgress.maxY == notch.minY && withProgress.height > restingFrame.height)

        let anchor = NSView(frame: NSRect(x: 12, y: 0, width: 30, height: 6))
        try #require(island.window.contentView).addSubview(anchor)
        let presentation = island.presentDetail(.activity(activity))
        let view = Text("Ход запуска").frame(width: 200, height: 60)
        let shown = island.detailPopover.show(view, at: anchor) { island.dismissDetail(presentation) }
        try #require(shown)
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification,
                                                              object: island.window, queue: .main) { _ in
            MainActor.assumeIsolated { #expect(!island.detailPopover.isShown) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        preview.apply(.init(operation: .cancel, runID: activity.id))
        island.update()

        #expect(island.detail == nil && !island.detailPopover.isShown && island.progressPresentation == nil)
        #expect(island.window.frame == restingFrame && island.window.frame.maxY == notch.minY)
        #expect(preview.state.history.first(where: { $0.id == activity.id })?.phase == .cancelled)
        await Task.yield()
    }

    private func checkIslandProgress(_ island: MacroIslandPanel, status: String, completed: Int = 0, renderName: String) async throws {
        let title = try #require(island.progressPresentation?.title)
        let message = "\(title)\n\(status)\nЗавершено \(completed) из 1"
        let host = try #require(island.window.contentView)
        func progressHelp(in view: NSView) -> NativeRetroHelpAnchor? {
            if let anchor = view as? NativeRetroHelpAnchor, anchor.message == message { return anchor }
            return view.subviews.lazy.compactMap { progressHelp(in: $0) }.first
        }
        let deadline = ContinuousClock.now + .seconds(1)
        while progressHelp(in: host)?.triggerRectInWindow == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        host.layoutSubtreeIfNeeded()
        if let path = ProcessInfo.processInfo.environment["MIMIC_MACRO_RENDER_DIR"] {
            let folder = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: folder.appendingPathComponent(renderName + ".png"))
        }
        let anchor = try #require(progressHelp(in: host))
        let rect = try #require(anchor.triggerRectInWindow)
        #expect(anchor.hitTest(NSPoint(x: 1, y: 1)) == nil)
        #expect(rect.size == CGSize(width: 144, height: 4))
        #expect(rect.midX == island.window.frame.width / 2)
        #expect(island.window.frame.height - rect.maxY == 1)
        #expect(rect.minY - (island.expanded ? island.expandedSize.height : 0) == 6)
    }

    private func installProfile(in storage: URL, iosBuild: Bool = false, releaseDiagnostics: Bool = false,
                                reviewChecks: Bool = false, agentReview: Bool = false) throws -> ProfileSnapshot {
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
        if iosBuild {
            data["appleTarget"] = ["path": "Fixture.xcodeproj"]
            data["macroIOSBuild"] = ["scheme": "Fixture", "configuration": "Debug"]
            actions.append(["id": "restore-resources", "title": "Restore fixture resources", "presentation": "regular",
                            "mcpAllowed": true, "logPolicy": "boundedSanitized", "requiresXcodeQuit": false,
                            "requiredFiles": ["restore-resources.sh"], "requiredTools": ["git"], "parameters": [],
                            "steps": [["executable": "/bin/sh", "arguments": ["${checkout}/restore-resources.sh"], "directory": "${checkout}"]]])
            data["actions"] = actions
            let resource = BuildResourceRequirement(id: "assets", title: "Nebula", platform: .ios,
                paths: ["FixtureNebula/resource.txt"],
                version: .init(configurationFile: "nebula.yml", key: "version", repository: "FixtureNebula", tagPrefix: "ios_"),
                recoveryActionID: "restore-resources")
            data["buildResources"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode([resource]))
        }
        if releaseDiagnostics {
            actions.append(["id": "release-diagnostics", "title": "Релизная диагностика", "presentation": "regular",
                            "logPolicy": "boundedSanitized", "requiresXcodeQuit": false, "requiredFiles": ["utils.sh"],
                            "requiredTools": [], "parameters": [], "steps": [], "macroReleaseDiagnostics": true])
            data["actions"] = actions
            data["macroActionIDs"] = ["release-diagnostics"]
            data["macroTemplates"] = [["id": "release-diagnostics", "title": "Релизная диагностика",
                                       "steps": [["kind": "profileAction", "actionID": "release-diagnostics"]]]]
        }
        if reviewChecks {
            actions.append(["id": "review-checks", "title": "Проверка перед ревью", "presentation": "regular",
                            "logPolicy": "boundedSanitized", "requiresXcodeQuit": false, "requiredFiles": ["utils.sh"],
                            "requiredTools": [], "parameters": [], "steps": [], "macroReviewChecks": true, "macroAgentReview": agentReview])
            data["actions"] = actions
            data["macroActionIDs"] = ["review-checks"]
            data["macroTemplates"] = [["id": "review-checks", "title": "Проверка перед ревью",
                                       "steps": [["kind": "profileAction", "actionID": "review-checks"]]]]
        }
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

    /// Stubs the provider transport and keeps the real macro, checkout, admission and artifact pipeline.
    private final class MacroReviewAgentFixture: AIProcessRunning {
        private(set) var prompts: [String] = []

        func start(executable _: String, arguments: [String], input: Data, environment _: [String: String],
                   completion: @escaping (Result<AIProcessOutput, AIError>) -> Void) throws {
            let output: String
            if arguments == ["--version"] {
                output = "fixture 1.0"
            } else if arguments == ["exec", "--help"] {
                output = "--json --ephemeral --ignore-user-config --ignore-rules --strict-config --sandbox read-only --disable --enable --skip-git-repo-check"
            } else if arguments.contains("features") {
                output = (CodexAIAdapter.disabledFeatures.map { $0 + " stable false" } + ["skip_host_skill_discovery experimental true"]).joined(separator: "\n")
            } else {
                let prompt = String(decoding: input, as: UTF8.self)
                prompts.append(prompt)
                if prompts.count == 2 {
                    completion(.failure(.rateLimit))
                    return
                }
                let response = prompt.contains("Выбери до 8") ? #"{"symbols":["LoadItem"]}"# : "Тест ожидает прежнее значение."
                let item = ["type": "agent_message", "text": response]
                output = String(decoding: try JSONSerialization.data(withJSONObject: ["type": "item.completed", "item": item]), as: UTF8.self)
                    + "\n{\"type\":\"turn.completed\"}\n"
            }
            completion(.success(.init(stdout: Data(output.utf8), stderr: Data(), exitCode: 0)))
        }

        func cancel() {}
    }
}
