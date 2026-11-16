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

        let first = try #require(native.entry("preview-2"))
        let parameter = try #require(first.nodes.first?.id.uuidString)
        let nativeRun = UUID()
        native.apply(.init(operation: .launch, macroID: first.id, revision: UInt64(first.revision), runID: nativeRun,
                           answers: [parameter: "UI Smoke"]), source: restarted.project)
        try await wait(native, for: .accepted)
        #expect(try await poll(integration, chat)["macroPilot"]["snapshot"]["run"]["id"].string == nativeRun.uuidString)

        let next = try #require(native.entry("preview-3"))
        let codexRun = UUID()
        let command = try BridgeValue.encode(MacroPreviewModel.Command(operation: .launch, macroID: next.id,
            revision: UInt64(next.revision), runID: codexRun, conflict: true))
        let arguments: [String: BridgeValue] = [
            "command": command, "profileID": .string(profile.id), "checkout": .string(project.path), "branch": .string(project.branch)
        ]
        _ = try await integration.handle(.init(method: "panel_macro_preview", parameters: arguments, threadID: chat))
        try await wait(native, for: .conflict)
        #expect(native.state.run?.id == codexRun)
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
        native.apply(.init(operation: .cancel, runID: codexRun))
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
