// Created by Василий Маслов on 07.10.2026.
import Foundation
import Testing
import MimicCore
@testable import Mimic

private actor CatalogueGate {
    private var continuation: CheckedContinuation<BuildCatalogue, Error>?
    var started = false
    func fetch() async throws -> BuildCatalogue {
        started = true
        return try await withCheckedThrowingContinuation { continuation = $0 }
    }
    func finish() { var catalogue = BuildCatalogue(); catalogue.schemes = ["Fixture"]; continuation?.resume(returning: catalogue); continuation = nil }
}

private actor SystemXcodeProbe {
    private var directory = "/fixture/First/Developer"
    private(set) var checks = 0
    func pin(_ project: ProjectContext) -> ProjectContext {
        checks += 1
        var pinned = project; pinned.developerDirectory = directory
        return pinned
    }
    func changeSelection() { directory = "/fixture/Second/Developer" }
}

@Suite(.serialized) @MainActor struct BuildConfigurationQueryTests {
    @Test func pollingIsImmediateAndLateResultRejectsChangedContext() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MimicCatalogueQuery-" + UUID().uuidString)
        let suite = "MimicCatalogueQuery-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let model = TaskCoordinator(directory: root, defaults: defaults)
        defer { model.stopAndExit() }
        let gate = CatalogueGate(), discovery = BuildDiscovery(inspect: { _, _, _ in try await gate.fetch() })
        let integration = MimicIntegration(model: model, defaults: defaults, discovery: discovery)
        var project = ProjectContext(path: root.path, branch: "main", commit: "one", developerDirectory: "/fixture/Developer", appleTarget: .init(path: "Fixture.xcodeproj"))
        model.projects = [project]; model.selectedProjectPath = project.path
        let context = MimicIntegration.context(project)
        let start = try await integration.buildRequest(.init(method: "start_build_configuration", parameters: ["context": context, "scheme": .string("Fixture"), "includeTestPlans": .bool(false)]))
        let query = try #require(start["queryID"].string)
        let poll = MimicBridgeRequest(method: "get_build_configuration_state", parameters: ["queryID": .string(query)])
        let pending = try await integration.buildRequest(poll)
        #expect(pending["status"] == .string("pending"))
        #expect(pending["progress"]["phase"] == .string("checking"))
        #expect(pending["progress"]["completed"] == .number(0))
        #expect(pending["progress"]["total"] == .number(0))
        #expect(pending["progress"]["startedAt"].string != nil)
        for _ in 0..<100 { if await gate.started { break }; try await Task.sleep(for: .milliseconds(2)) }
        await gate.finish()
        var ready = BridgeValue.null
        for _ in 0..<100 {
            ready = try await integration.buildRequest(poll)
            if ready["status"] == .string("ready") { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(ready["result"]["context"] == context)
        #expect(ready["result"]["cli"]["schemes"] == .array([.string("Fixture")]))
        project.commit = "two"; model.projects = [project]
        await #expect(throws: MimicIntegration.IntegrationError.self) { try await integration.buildRequest(poll) }
        await #expect(throws: BuildError.notFound) {
            try await integration.buildRequest(.init(method: "get_build_configuration_state", parameters: ["queryID": .string(query)], threadID: "another-chat"))
        }
    }

    @Test func pendingPollsSkipSystemXcodeAndCompletedResultRechecksIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MimicCatalogueSystem-" + UUID().uuidString)
        let suite = UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let model = TaskCoordinator(directory: root, defaults: defaults)
        defer { model.stopAndExit() }
        let gate = CatalogueGate(), xcode = SystemXcodeProbe()
        let discovery = BuildDiscovery(inspect: { _, _, _ in try await gate.fetch() })
        let integration = MimicIntegration(model: model, defaults: defaults, discovery: discovery, pinBuildProject: { await xcode.pin($0) })
        let project = ProjectContext(path: root.path, branch: "main", commit: "one", appleTarget: .init(path: "Fixture.xcodeproj"))
        model.projects = [project]; model.selectedProjectPath = project.path
        let start = try await integration.buildRequest(.init(method: "start_build_configuration", parameters: ["context": MimicIntegration.context(project), "scheme": .string("Fixture"), "includeTestPlans": .bool(false)]))
        let query = try #require(start["queryID"].string)
        let poll = MimicBridgeRequest(method: "get_build_configuration_state", parameters: ["queryID": .string(query)])
        for _ in 0..<100 { if await gate.started { break }; try await Task.sleep(for: .milliseconds(2)) }
        try #require(await gate.started)
        await xcode.changeSelection()
        for _ in 0..<20 { #expect(try await integration.buildRequest(poll)["status"] == .string("pending")) }
        #expect(await xcode.checks == 1)
        await gate.finish()
        var rejected = false
        for _ in 0..<100 {
            do {
                let phase = try await integration.buildRequest(poll)
                #expect(phase["status"] == .string("pending"))
            }
            catch BuildError.context { rejected = true; break }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(rejected)
        #expect(await xcode.checks == 2)
    }
}
