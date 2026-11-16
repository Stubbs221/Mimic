//
//  BranchWorktreeReleaseAppTests.swift
//  MimicAppTests
//
//  Created by Василий Маслов on 02.11.2026.
import Foundation
import Testing
@testable import Mimic
@testable import MimicCore

@Suite(.serialized) @MainActor struct BranchWorktreeReleaseAppTests {
    @Test(arguments: [false, true]) func nativeAndPanelShareReleaseAdmission(panel: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ReleaseApp-" + UUID().uuidString)
        let checkout = root.appendingPathComponent("repo"), linked = root.appendingPathComponent("linked")
        let suite = "ReleaseApp-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
        for arguments in [["init", "-b", "source"], ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "--allow-empty", "-m", "fixture"], ["branch", "target"], ["worktree", "add", linked.path, "target"]] {
            try #require(EnvironmentInspector.capture("/usr/bin/git", arguments, directory: checkout.path).0 == 0)
        }
        let project = try EnvironmentInspector.project(path: checkout.path)
        var services = SimulatorPanelServices(); services.catalog = { _ in .init(devices: [], developer: "/fixture/Developer") }
        let model = TaskCoordinator(directory: root.appendingPathComponent("storage"), simulatorServices: services, defaults: defaults, inspectProject: { ($0, [], GitSummary(porcelain: "")) })
        model.projects = [project]; model.selectedProjectPath = project.path
        let integration = MimicIntegration(model: model, defaults: defaults)
        try integration.workspaceStore.save(.init(checkout: checkout.path), for: "source-chat")
        try integration.workspaceStore.save(.init(checkout: linked.path), for: "related-chat")
        model.loadBranches(); try await wait { !model.loadingBranches }
        let id = UUID()
        if panel {
            _ = try await integration.handle(.init(method: "panel_switch_branch", parameters: ["requestID": .string(id.uuidString), "branch": .string("target"), "context": MimicIntegration.context(project, profile: nil)], threadID: "source-chat"))
        } else { _ = try model.startBranchSwitch("target", project: project, requestID: id) }
        try await wait { !model.branchSwitch.isExecuting }
        let op = try model.branchSwitch.operation(id), release = try #require(op.worktreeRelease)
        #expect(op.phase == .awaitingWorktreeRelease && !model.switchingBranch)
        #expect(release.archiveThreadID == "related-chat" && release.mimicOwned == false)
        #expect(throws: BranchSwitchError.releaseConfirmation) { try model.releaseBranchWorktree(id, token: release.token, confirmed: false) }
        let parameters: [String: BridgeValue] = ["operationID": .string(id.uuidString), "token": .string(release.token.uuidString), "confirmed": .bool(true)]
        if panel {
            try integration.workspaceStore.save(.init(checkout: checkout.path), for: "other-chat")
            await #expect(throws: (any Error).self) { try await integration.handle(.init(method: "panel_release_branch", parameters: parameters, threadID: "other-chat")) }
        }
        model.records = [TaskRecord(action: .format, project: project)]
        #expect(throws: BranchSwitchBlocker.tasks) { try model.releaseBranchWorktree(id, token: release.token, confirmed: true) }
        #expect(EnvironmentInspector.capture("/usr/bin/git", ["branch", "--show-current"], directory: linked.path).1.trimmingCharacters(in: .whitespacesAndNewlines) == "target")
        model.records = []
        if panel { _ = try await integration.handle(.init(method: "panel_release_branch", parameters: parameters, threadID: "source-chat")) }
        else { _ = try model.releaseBranchWorktree(id, token: release.token, confirmed: true) }
        try await wait { !model.branchSwitch.isExecuting }
        let result = try model.branchSwitch.operation(id)
        #expect(result.phase == .succeeded && result.worktreeRelease?.released == true)
        #expect(!model.switchingBranch && model.project?.branch == "target")
        await #expect(throws: BranchSwitchError.ownership) { try await model.archiveBranchWorktree(id) }
        #expect(FileManager.default.fileExists(atPath: linked.path))
        if !panel {
            // The user may switch again before accepting optional cleanup. Cleanup must retain that new context.
            try #require(EnvironmentInspector.capture("/usr/bin/git", ["switch", "source"], directory: checkout.path).0 == 0)
            let current = try EnvironmentInspector.project(path: checkout.path)
            var owned = result; owned.worktreeRelease?.mimicOwned = true
            defaults.set(try JSONEncoder().encode([owned]), forKey: "branchSwitchOperations")
            model.aiUsage.stop()
            let cleanupModel = TaskCoordinator(directory: root.appendingPathComponent("cleanup-storage"), simulatorServices: services, defaults: defaults, inspectProject: { ($0, [], GitSummary(porcelain: "")) })
            cleanupModel.projects = [current]; cleanupModel.selectedProjectPath = current.path
            cleanupModel.branchSwitch.worktreeOwner = { _ in (nil, true) }
            try await cleanupModel.archiveBranchWorktree(id)
            #expect(cleanupModel.project?.branch == "source")
            #expect(try cleanupModel.branchSwitch.operation(id).worktreeRelease?.archived == true)
            #expect(!FileManager.default.fileExists(atPath: linked.path))
            try await cleanupModel.archiveBranchWorktree(id)
        }
    }

    @Test func relatedChatRequiresUniqueBindingAndDoesNotInferActivity() throws {
        let suite = "ReleaseBinding-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PanelWorkspaceStore(defaults: defaults)
        try store.save(.init(checkout: "/fixture/tree"), for: "first")
        #expect(store.relatedThread(checkout: "/fixture/tree") == "first")
        try store.save(.init(checkout: "/fixture/tree"), for: "second")
        #expect(store.relatedThread(checkout: "/fixture/tree") == nil)
    }

    private func wait(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !predicate() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(predicate())
    }
}
