// Created by Василий Маслов on 06.10.2026.
import Foundation
import Testing
import ZIPFoundation
import MimicCore
@testable import Mimic

@Suite(.serialized, .timeLimit(.minutes(1))) @MainActor struct PanelContextTests {
    private func checkout(_ root: URL, _ name: String) throws -> ProjectContext {
        let url = root.appendingPathComponent(name); try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for args in [["init", "-b", name], ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "--allow-empty", "-m", "Disposable fixture"]] {
            #expect(EnvironmentInspector.capture("/usr/bin/git", args, directory: url.path).0 == 0)
        }
        return try EnvironmentInspector.project(path: url.path)
    }

    @Test func agentStartsExactMacroAndCatalogueSignalsDefinitionChanges() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AgentMacro-" + UUID().uuidString)
        let suite = root.lastPathComponent
        let defaults = try #require(UserDefaults(suiteName: suite))
        let project = try checkout(root, "fixture")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        #expect(EnvironmentInspector.capture("/usr/bin/git", ["update-ref", "refs/remotes/origin/develop", project.commit], directory: project.path).0 == 0)
        let storage = root.appendingPathComponent("support")
        var profile = try #require(JSONSerialization.jsonObject(with: Profile11Fixture.data()) as? [String: Any])
        profile["macroTemplates"] = [["id": "team-rebase", "title": "Командный Rebase", "steps": [["kind": "rebase"]]]]
        _ = try Profile11Fixture.install(directory: storage, data: JSONSerialization.data(withJSONObject: profile))
        defaults.set(try JSONEncoder().encode([project]), forKey: "projects")
        defaults.set(project.path, forKey: "selectedProject")
        let chat = "fixture-macro-chat"
        for owner in [chat, "another-chat"] {
            try PanelWorkspaceStore(defaults: defaults).save(.init(checkout: project.path), for: owner)
        }
        let model = TaskCoordinator(directory: storage, defaults: defaults)
        model.aiUsage.stop()
        defer { model.stopAndExit() }
        try #require(model.setMacroPilotEnabled(true))
        let editor = try #require(model.macroPilotPreview(for: project))
        let bridge = MimicIntegration(model: model, defaults: defaults)
        func read(_ method: String, _ arguments: [String: BridgeValue] = [:], owner: String = chat) async throws -> BridgeValue {
            try await bridge.handle(.init(method: method, parameters: arguments, threadID: owner))
        }
        let markerBefore = try await read(WorkflowContract.macroCatalogueMarker)["marker"]
        let localID = "local-rebase"
        try #require(editor.publish(.init(id: localID, revision: 0, title: "Rebase", author: "Fixture", editable: true,
                                         appearance: .standard, nodes: [.init(step: .rebase)], stars: 0, weekly: 0)))
        let markerCreated = try await read(WorkflowContract.macroCatalogueMarker)["marker"]
        #expect(markerCreated != markerBefore)
        let original = try await read(WorkflowContract.previewMacro, ["macroID": .string(localID)])
        var renamed = try #require(editor.entry(localID))
        renamed.title = "Обновить ветку"
        try #require(editor.publish(renamed))
        let updated = try await read(WorkflowContract.listMacros)
        #expect(updated["catalogueRevision"] != markerCreated)
        #expect(updated["items"].array?.first { $0["macroID"] == .string(localID) }?["title"] == .string("Обновить ветку"))
        editor.apply(.init(operation: .star, macroID: localID, starred: true))
        #expect(try await read(WorkflowContract.macroCatalogueMarker)["marker"] == updated["catalogueRevision"])

        let localIDempotencyKey = UUID().uuidString
        var launch: [String: BridgeValue] = ["macroID": .string(localID), "context": original["context"],
                       "revision": original["revision"], "requestID": .string(localIDempotencyKey), "userAuthorized": .bool(true)]
        #expect(try await read(WorkflowContract.startMacro, launch)["code"] == .string("macroRevisionChanged"))
        launch["revision"] = .number(Double(renamed.revision + 1))
        var unauthorized = launch
        unauthorized["userAuthorized"] = .bool(false)
        #expect(try await read(WorkflowContract.startMacro, unauthorized)["code"] == .string("explicitAuthorizationRequired"))
        let started = try await read(WorkflowContract.startMacro, launch)
        #expect(started["status"] == .string("started") && started["runID"] == .string(localIDempotencyKey))
        #expect(try await read(WorkflowContract.startMacro, launch, owner: "another-chat")["code"] == .string("requestConflict"))
        let deadline = ContinuousClock.now + .seconds(8)
        while editor.state.run?.phase.active == true && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
        #expect(try await read(WorkflowContract.getMacro, ["macroID": .string(localID), "runID": .string(localIDempotencyKey)])["macro"]["run"]["phase"] == .string("completed"))
        let reconnected = MimicIntegration(model: model, defaults: defaults)
        let same = try await reconnected.handle(.init(method: WorkflowContract.startMacro, parameters: launch, threadID: chat))
        #expect(same["status"] == .string("observed") && same["run"]["runID"] == .string(localIDempotencyKey))
        #expect(editor.state.history.filter { $0.macroID == localID }.count == 1)

        let templateID = "profile:team-rebase"
        var template = try #require(editor.entry(templateID))
        template.title = "Мой Rebase"
        try #require(editor.publish(template))
        let templatePreview = try await read(WorkflowContract.previewMacro, ["macroID": .string(templateID)])
        let templateRun = UUID().uuidString
        let templateArgs: [String: BridgeValue] = ["macroID": .string(templateID), "context": templatePreview["context"],
          "revision": templatePreview["revision"], "requestID": .string(templateRun), "userAuthorized": .bool(true)]
        #expect(try await read(WorkflowContract.startMacro, templateArgs)["status"] == .string("started"))
        let templateDeadline = ContinuousClock.now + .seconds(8)
        while editor.state.run?.phase.active == true && ContinuousClock.now < templateDeadline { try await Task.sleep(for: .milliseconds(25)) }
        #expect(try await read(WorkflowContract.getMacro, ["macroID": .string(templateID), "runID": .string(templateRun)])["macro"]["run"]["phase"] == .string("completed"))

        let protectedID = "bootstrap-review"
        try #require(editor.publish(.init(id: protectedID, revision: 0, title: "Обзор Bootstrap", author: "Fixture", editable: true,
                                         appearance: .standard, nodes: [.init(step: .bootstrap)], stars: 0, weekly: 0)))
        let protectedPreview = try await read(WorkflowContract.previewMacro, ["macroID": .string(protectedID)])
        #expect(protectedPreview["nativeReviewRequired"] == .bool(true))
        var reviews: [MacroAgentLaunchReview] = []
        model.showAgentMacroReview = { _, review in reviews.append(review) }
        let protected: [String: BridgeValue] = ["macroID": .string(protectedID), "context": protectedPreview["context"],
                           "revision": protectedPreview["revision"], "requestID": .string(UUID().uuidString), "userAuthorized": .bool(true)]
        #expect(try await read(WorkflowContract.startMacro, protected)["status"] == .string("reviewRequired"))
        #expect(try await read(WorkflowContract.startMacro, protected)["status"] == .string("reviewRequired"))
        let review = try #require(reviews.first)
        #expect(reviews.count == 1 && review.authorize())
        var changed = review.entry
        changed.title = "Изменённый Bootstrap"
        try #require(editor.publish(changed))
        #expect(!review.authorize())
        review.onDismiss()
        #expect(try await read(WorkflowContract.startMacro, protected)["status"] == .string("reviewDismissed"))
        #expect(model.records.isEmpty && model.builds.records.isEmpty)
        #expect(try EnvironmentInspector.project(path: project.path).commit == project.commit)
    }

    @Test func macroPilotTilePersistsAndStartsFromDesktopAndCodexAfterRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MacroPilot-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let name = root.lastPathComponent
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let project = try checkout(root, "pilot")
        #expect(EnvironmentInspector.capture("/usr/bin/git", ["update-ref", "refs/remotes/origin/develop", project.commit], directory: project.path).0 == 0)
        let storage = root.appendingPathComponent("Storage")
        let profile = try Profile11Fixture.install(directory: storage)
        let chat = "pilot-chat"
        try PanelWorkspaceStore(defaults: defaults).save(.init(checkout: project.path), for: chat)
        defaults.set(try JSONEncoder().encode([project]), forKey: "projects")
        defaults.set(project.path, forKey: "selectedProject")

        func coordinator() -> TaskCoordinator {
            let simulator = SimulatorCoordinator(directory: storage, supports: { _ in false }, inspect: { $0 }, catalogue: { _ in [] })
            let model = TaskCoordinator(directory: storage, simulatorCoordinator: simulator, defaults: defaults)
            model.aiUsage.stop()
            model.restoreMacroPilot()
            return model
        }
        func poll(_ integration: MimicIntegration, _ thread: String) async throws -> BridgeValue {
            try await integration.handle(.init(method: "panel_poll_state", parameters: ["afterRevision": .string("")], threadID: thread))["state"]
        }
        func wait(_ preview: MacroPreviewModel, for phase: MacroPreviewModel.Phase) async throws {
            let deadline = ContinuousClock.now + .seconds(10)
            while preview.state.run?.phase == .working && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(30))
            }
            try #require(preview.state.run?.phase == phase, "\(preview.state.run?.failure ?? "")")
        }

        do {
            let model = coordinator()
            let integration = MimicIntegration(model: model, defaults: defaults)
            let initial = model.panelLayout
            #expect(!initial.availableBlocks.contains(.macros))
            #expect(try await poll(integration, chat)["macroPilot"] == .null)
            let unavailable = try await integration.handle(.init(method: "list_macros", threadID: chat))
            #expect(unavailable["available"] == .bool(false) && unavailable["reason"] == .string("pilotUnavailable"))
            var draft = PanelLayoutStore(defaults: defaults).load(.codex)
            try draft.add(.macros)
            let save = MimicBridgeRequest(method: "panel_save_layout", parameters: [
                "layout": try BridgeValue.encode(draft), "expectedRevision": .number(Double(draft.revision))
            ], threadID: chat)
            await #expect(throws: (any Error).self) { try await integration.handle(save) }

            #expect(model.setMacroPilotEnabled(true))
            initial.configure(profile: profile, checkout: project.path, macrosAvailable: model.macroPilotPreview(for: project) != nil)
            #expect(initial.availableBlocks.contains(.macros))
            #expect(initial.add(.macros))
            #expect(!initial.availableBlocks.contains(.macros))
            _ = try await integration.handle(save)
        }

        let restarted = coordinator()
        defer { restarted.stopAndExit() }
        let native = try #require(restarted.macroPilotPreview(for: restarted.project))
        #expect(restarted.macroPreview == nil)
        #expect(restarted.panelLayout.saved.blocks.contains(.macros))
        let integration = MimicIntegration(model: restarted, defaults: defaults)
        let state = try await poll(integration, chat)
        #expect(state["layout"]["rows"].array?.contains(where: { $0["slots"].array?.contains(.string("macros")) == true }) == true)
        #expect(state["macroPilot"]["profileID"].string == profile.id)
        #expect(try await poll(integration, "unbound")["macroPilot"] == .null)
        #expect(try await poll(integration, "opencode:test")["macroPilot"] == .null)

        // Exercise both real panel entry points with a local step that needs no remote credentials.
        let localMacro = "fixture-local-rebase"
        native.publish(.init(id: localMacro, revision: 0, title: "Локальный Rebase", author: MacroPreviewModel.user, editable: true,
                             appearance: .standard, nodes: [.init(step: .rebase, value: "private-fixture-input")], stars: 0, weekly: 0))
        let first = try #require(native.entry(localMacro))
        let id: [String: BridgeValue] = ["macroID": .string(localMacro)]
        let read = MimicBridgeRequest(method: "get_macro", parameters: id, threadID: chat)
        let neverRun = try await integration.handle(read)["macro"]
        #expect(neverRun["run"] == .null && neverRun["steps"].array?.map { $0["kind"] } == [.string("rebase")])
        #expect(neverRun["steps"].array?.first?.object?.keys.sorted() == ["index", "kind", "requiresInput", "title"])

        let preview = MimicBridgeRequest(method: "preview_macro", parameters: id, threadID: chat)
        let pilotStorage = storage.appendingPathComponent("MacroPilot/\(profile.id)")
        let filesBeforePreview = try FileManager.default.subpathsOfDirectory(atPath: pilotStorage.path).sorted()
        let cleanPreview = try await integration.handle(preview)
        #expect(cleanPreview["readiness"] == .string("noKnownBlockers"))
        #expect(cleanPreview["context"]["branch"] == .string(project.branch))
        #expect(cleanPreview["context"]["sha"] == .string(project.commit))
        #expect(cleanPreview["steps"].array?.first?["baseSHA"] == .string(project.commit))
        #expect(native.state.run == nil && restarted.records.isEmpty && restarted.builds.records.isEmpty)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: pilotStorage.path).sorted() == filesBeforePreview)

        let untracked = URL(fileURLWithPath: project.path).appendingPathComponent("private-untracked-marker")
        try Data().write(to: untracked)
        let dirty = try await integration.handle(preview)
        #expect(dirty["readiness"] == .string("blocked"))
        #expect(dirty["blockers"].array?.map { $0["code"] } == [.string("dirtyCheckout")])
        #expect(!String(decoding: try JSONEncoder().encode(dirty), as: UTF8.self).contains("private-untracked-marker"))
        try FileManager.default.removeItem(at: untracked)

        #expect(EnvironmentInspector.capture("/usr/bin/git", ["config", "filter.fixture.clean", "/usr/bin/false"], directory: project.path).0 == 0)
        let filtered = try await integration.handle(preview)
        #expect(filtered["readiness"] == .string("incomplete"))
        #expect(filtered["unchecked"].array == [.string("checkoutStatus")])
        #expect(EnvironmentInspector.capture("/usr/bin/git", ["config", "--remove-section", "filter.fixture"], directory: project.path).0 == 0)

        let nativeRun = UUID()
        native.apply(.init(operation: .launch, macroID: first.id, revision: UInt64(first.revision), runID: nativeRun), source: restarted.project)
        let active = try integration.macroRead(read)["macro"]["run"]
        #expect(active["runID"] == .string(nativeRun.uuidString) && active["phase"] == .string("working"))
        #expect(active["currentStepKind"] == .string("rebase") && active["steps"].array?.first?["status"] == .string("working"))
        try await wait(native, for: .completed)
        #expect(try await poll(integration, chat)["macroPilot"]["snapshot"]["run"]["id"].string == nativeRun.uuidString)

        let codexRun = UUID()
        let command = try BridgeValue.encode(MacroPreviewModel.Command(operation: .launch, macroID: first.id,
            revision: UInt64(first.revision), runID: codexRun, live: true))
        let arguments: [String: BridgeValue] = [
            "command": command, "profileID": .string(profile.id), "checkout": .string(project.path), "branch": .string(project.branch)
        ]
        _ = try await integration.handle(.init(method: "panel_macro_preview", parameters: arguments, threadID: chat))
        try await wait(native, for: .completed)
        #expect(native.state.run?.id == codexRun)
        #expect(restarted.records.isEmpty)

        let historyURL = storage.appendingPathComponent("MacroPilot/\(profile.id)/run-history.json")
        let history = try Data(contentsOf: historyURL)
        let secondProject = try checkout(root, "develop")
        let otherChat = OpenCodeMimic.threadPrefix + "second-fixture"
        _ = try await integration.handle(.init(method: "opencode_attach", parameters: ["directory": .string(secondProject.path)],
                                                threadID: otherChat, clientName: OpenCodeMimic.clientName))
        let detail = try await integration.handle(read)["macro"]
        #expect(detail["run"]["runID"] == .string(codexRun.uuidString))
        #expect(detail["run"]["phase"] == .string("completed"))
        #expect(detail["run"]["steps"].array?.first?["status"] == .string("completed"))
        let otherDetail = try await integration.handle(.init(method: "get_macro", parameters: id, threadID: otherChat))
        #expect(otherDetail["checkoutId"] == .string(secondProject.path) && otherDetail["macro"]["run"] == .null)
        #expect(try await integration.handle(.init(method: "get_macro", parameters: id))["code"] == .string("needsBinding"))
        #expect(try await integration.handle(.init(method: "get_macro", parameters: ["macroID": .string("missing")], threadID: chat))["code"] == .string("macroNotFound"))
        #expect(try await integration.handle(.init(method: "list_macros", parameters: ["checkout": .string(secondProject.path)], threadID: chat))["code"] == .string("unknownField"))

        let launchMacro = "fixture-preview-plan"
        native.publish(.init(id: launchMacro, revision: 0, title: "Предпросмотр", author: MacroPreviewModel.user, editable: true,
                             appearance: .standard, nodes: [.init(step: .rebase, rebaseBase: "origin/absent"), .init(step: .push),
                             .init(step: .jenkins, value: "private-plan-marker", askAtLaunch: true)], stars: 0, weekly: 0))
        let list = try await integration.handle(.init(method: "list_macros", parameters: ["limit": .number(1)], threadID: chat))
        let summary = try #require(list["items"].array?.first)
        #expect(summary["macroID"] == .string(localMacro))
        #expect(summary["stepCount"] == .number(1) && summary["run"]["runID"] == .string(codexRun.uuidString))
        #expect(summary.object?["steps"] == nil && summary["run"].object?["steps"] == nil)
        let secondPage = try await integration.handle(.init(method: "list_macros", parameters: ["cursor": list["nextCursor"], "limit": .number(1)], threadID: chat))
        #expect(secondPage["items"].array?.first?["macroID"] == .string(launchMacro))

        let launch = try await integration.handle(.init(method: "preview_macro", parameters: ["macroID": .string(launchMacro)], threadID: otherChat))
        let steps = try #require(launch["steps"].array)
        #expect(steps.map { $0["kind"] } == [.string("rebase"), .string("push"), .string("jenkins")])
        #expect(steps.first?["blocker"] == .string("missingRebaseBase"))
        #expect(steps.map { $0["requiresConfirmation"] } == [.bool(false), .bool(true), .bool(false)])
        #expect(steps.last?["requiresInput"] == .bool(true))
        #expect(steps.last?["inputParameter"] == .string("testPlan") && launch["reviewBeforeLaunch"] == .bool(true))
        #expect(Set(launch["blockers"].array?.compactMap { $0["code"].string } ?? []) == ["missingRebaseBase", "protectedBranch"])
        #expect(!String(decoding: try JSONEncoder().encode(launch), as: UTF8.self).contains("private-plan-marker"))
        #expect(try await integration.handle(.init(method: "preview_macro", parameters: id.merging(["answers": .object([:])]) { _, new in new }, threadID: chat))["code"] == .string("unknownField"))
        #expect(EnvironmentInspector.capture("/usr/bin/git", ["switch", "-c", "changed"], directory: secondProject.path).0 == 0)
        let changed = try await integration.handle(.init(method: "preview_macro", parameters: id, threadID: otherChat))
        #expect(changed["blockers"].array?.map { $0["code"] } == [.string("checkoutChanged")])
        #expect(try Data(contentsOf: historyURL) == history)
        #expect(restarted.records.isEmpty)

        var other = try #require(JSONSerialization.jsonObject(with: Profile11Fixture.data()) as? [String: Any])
        other["id"] = "another-fixture"
        restarted.activeProfile = try Profile11Fixture.install(directory: storage, data: JSONSerialization.data(withJSONObject: other))
        restarted.restoreMacroPilot()
        #expect(restarted.macroPilotPreview(for: project) == nil)
        #expect(try await poll(integration, chat)["macroPilot"] == .null)
        await #expect(throws: (any Error).self) {
            try await integration.handle(.init(method: "panel_macro_preview", parameters: arguments, threadID: chat))
        }
    }

    @Test func twoChatsBindWithoutSelectingDesktopAndAdmissionsPinBothCheckouts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PanelContext-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try checkout(root, "a"), b = try checkout(root, "b"), storage = root.appendingPathComponent("Storage")
        let data = Data(#"{"schemaVersion":1,"id":"fixture","version":"1","title":"Fixture","requiredFiles":[],"actions":[{"id":"allowed","title":"Fixture action","presentation":"regular","mcpAllowed":true,"requiresXcodeQuit":false,"requiredFiles":[],"requiredTools":[],"parameters":[],"steps":[{"executable":"/usr/bin/true","arguments":[],"directory":"${checkout}"}]}]}"#.utf8)
        let path = root.appendingPathComponent("fixture.mimicprofile"), archive = try Archive(url: path, accessMode: .create)
        try archive.addEntry(with: "profile.json", type: .file, uncompressedSize: Int64(data.count), provider: { offset, size in data.subdata(in: Int(offset)..<Int(offset) + size) })
        _ = try ProfileStore(directory: storage.appendingPathComponent("Profiles")).importArchive(path)
        let suite = "PanelContext-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let simulator = SimulatorCoordinator(directory: storage, supports: { _ in true }, inspect: { $0 }, catalogue: { _ in [] })
        let model = TaskCoordinator(directory: storage, simulatorCoordinator: simulator, defaults: defaults); model.projects = [a]; model.selectedProjectPath = a.path
        let integration = MimicIntegration(model: model, defaults: defaults)
        let unbound = try await integration.handle(.init(method: "get_state", threadID: "chat-b"))
        #expect(unbound["context"] == .null); #expect(unbound["needsBinding"] == .bool(true))
        let anonymous = try await integration.handle(.init(method: "get_state", threadID: ""))
        #expect(anonymous["context"] == .null)
        let first = try await integration.handle(.init(method: "open_panel", parameters: ["checkout": .string(a.path)], threadID: "chat-a"))
        let second = try await integration.handle(.init(method: "open_panel", parameters: ["checkout": .string(b.path)], threadID: "chat-b"))
        #expect(model.project == a); #expect(second["context"]["checkoutId"].string == b.path)
        let devices = try await integration.handle(.init(method: "get_simulator_configuration", parameters: ["context": second["context"]], threadID: "chat-b"))
        #expect(devices["context"] == second["context"]); #expect(devices["context"]["profileID"].string == "fixture")
        var barrier = TaskRecord(action: .format, project: a); barrier.status = .running; model.records = [barrier]
        let selection = model.selectedTaskID
        func arguments(_ context: BridgeValue, _ id: UUID) -> [String: BridgeValue] { ["actionID": .string("allowed"), "parameters": .object([:]), "context": context, "requestID": .string(id.uuidString)] }
        let idA = UUID(), idB = UUID()
        let requestA = MimicBridgeRequest(method: "run_local_action", parameters: arguments(first["context"], idA), threadID: "chat-a")
        let requestB = MimicBridgeRequest(method: "run_local_action", parameters: arguments(second["context"], idB), threadID: "chat-b")
        _ = try await integration.handle(requestA); _ = try await integration.handle(requestB)
        #expect(model.records.suffix(2).map(\.project.path) == [a.path, b.path]); #expect(model.selectedTaskID == selection)
        let duplicate = try await integration.handle(requestB); #expect(duplicate["id"].string == idB.uuidString)
        #expect(model.records.count == 3)
        await #expect(throws: (any Error).self) { try await integration.handle(.init(method: "get_task", parameters: ["taskID": .string(idA.uuidString)], threadID: "chat-b")) }
        let stateB = try await integration.handle(.init(method: "get_state", threadID: "chat-b"))
        #expect(stateB["tasks"].array?.count == 1); #expect(stateB["queue"].array?.count == 3)
        model.projects[1].branch = "changed"
        await #expect(throws: (any Error).self) { try await integration.handle(.init(method: "run_local_action", parameters: arguments(second["context"], UUID()), threadID: "chat-b")) }
        #expect(model.records.first { $0.id == idB }?.project == b)
        let restored = PanelWorkspaceStore(defaults: defaults); #expect(restored.load("chat-b").checkout == b.path)
        model.stopAndExit()
    }
}
