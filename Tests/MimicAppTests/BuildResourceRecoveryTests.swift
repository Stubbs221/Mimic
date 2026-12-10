//
//  BuildResourceRecoveryTests.swift
//  MimicAppTests
//
//  Created by Василий Маслов on 27.10.2026.
import AppKit
import Foundation
import SwiftUI
import Testing
import ZIPFoundation
import MimicCore
@testable import Mimic

@Suite(.serialized, .timeLimit(.minutes(1))) @MainActor
struct BuildResourceRecoveryTests {
    @MainActor private struct Fixture {
        let root: URL
        let suite: String
        let defaults: UserDefaults
        let project: ProjectContext
        let model: TaskCoordinator
        let builds: BuildCoordinator
        let snapshot: ProfileSnapshot
        var parameters: BuildParameters { .init(scheme: "Fixture", destinationID: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", platform: .ios) }

        init(mode: String = "success", mcpAllowed: Bool = true, sharedAdapter: Bool = false) throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("ResourceRecovery-" + UUID().uuidString).resolvingSymlinksInPath()
            try FileManager.default.createDirectory(at: root.appendingPathComponent("Fixture.xcodeproj"), withIntermediateDirectories: true)
            for args in [["init", "-b", "main"], ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "--allow-empty", "-m", "Disposable fixture"]] {
                #expect(EnvironmentInspector.capture("/usr/bin/git", args, directory: root.path).0 == 0)
            }
            project = try EnvironmentInspector.project(path: root.path, developerDirectory: "/fixture/Developer", appleTarget: .init(path: "Fixture.xcodeproj"))
            var manifest = try #require(JSONSerialization.jsonObject(with: Profile11Fixture.data()) as? [String: Any])
            var actions = try #require(manifest["actions"] as? [[String: Any]])
            actions.append(["id": "restore-resources", "title": "Restore fixture resources", "presentation": "regular", "mcpAllowed": mcpAllowed, "logPolicy": "boundedSanitized", "requiresXcodeQuit": false, "requiredFiles": [], "requiredTools": [], "parameters": [],
                            "steps": [["executable": "/bin/bash", "arguments": ["${profile}/adapters/restore.sh", "${checkout}", mode], "directory": "${checkout}"]]])
            manifest["actions"] = actions
            var requirements = [BuildResourceRequirement(id: "assets", title: "Assets", platform: .ios, paths: ["Generated/asset.txt"], recoveryActionID: "restore-resources")]
            if sharedAdapter {
                requirements.append(.init(id: "extras", title: "Extras", platform: .ios, paths: ["Generated/extra.txt"], recoveryActionID: "restore-resources"))
            }
            manifest["buildResources"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(requirements))
            let bytes = try JSONSerialization.data(withJSONObject: manifest)
            let adapter = Data("""
            # Created by Василий Маслов on 27.10.2026.
            if [ "$2" = 'slow' ]; then sleep 30; fi
            if [ "$2" != 'noop' ]; then
                mkdir -p "$1/Generated"
                if [ "$2" = 'extras' ]; then
                    printf 'restored' > "$1/Generated/extra.txt"
                else
                    printf 'restored' > "$1/Generated/asset.txt"
                fi
            fi
            """.utf8)
            let archiveURL = root.appendingPathComponent("fixture.mimicprofile"), archive = try Archive(url: archiveURL, accessMode: .create)
            for (path, data) in [("profile.json", bytes), ("adapters/restore.sh", adapter)] {
                try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), provider: { offset, size in data.subdata(in: Int(offset)..<Int(offset) + size) })
            }
            let storage = root.appendingPathComponent("Storage")
            snapshot = try ProfileStore(directory: storage.appendingPathComponent("Profiles")).importArchive(archiveURL, requireInterface: true)
            suite = "ResourceRecovery-" + UUID().uuidString; defaults = try #require(UserDefaults(suiteName: suite))
            let checkout = root
            let helper = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MIMIC_HOST"] ?? FileManager.default.currentDirectoryPath + "/.build/debug/TaskHost")
            builds = BuildCoordinator(directory: storage, helper: helper, defaults: defaults, inspect: { $0 }, resolveDeveloper: { _ in "/fixture/Developer" }, makeCommand: { _, _ in
                try Data("compiler invoked".utf8).write(to: checkout.appendingPathComponent("compiler-marker"))
                return .init(executable: "/usr/bin/true", arguments: [], directory: checkout.path, environment: ["PATH": "/usr/bin:/bin"])
            }, discover: { _, _, _, _, _ in
                var catalog = BuildCatalogue(); catalog.schemes = ["Fixture"]; catalog.configurations = ["Debug"]
                catalog.destinations = [.init(id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", name: "Fixture", platform: .ios)]; return catalog
            })
            model = TaskCoordinator(directory: storage, helperURL: helper, buildCoordinator: builds, defaults: defaults)
            model.projects = [project]; model.selectedProjectPath = project.path; model.aiUsage.stop()
        }
        func wait(_ id: UUID) async throws -> TaskRecord {
            for _ in 0..<1000 {
                if let record = model.records.first(where: { $0.id == id }), ![.queued, .running].contains(record.status), !model.agentMetadataPending.contains(id) { return record }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw BuildError.unavailable
        }
        func cleanup() { model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }

        @discardableResult
        func call(_ bridge: MimicIntegration, _ method: String, _ arguments: [String: BridgeValue] = [:],
                  owner: String = "fixture-agent") async throws -> BridgeValue {
            try await bridge.handle(.init(method: method, parameters: arguments, threadID: owner, helperIdentity: .current))
        }

        func readiness(_ bridge: MimicIntegration) async throws -> BridgeValue {
            var fields = try #require(BridgeValue.encode(parameters).object)
            fields["operation"] = nil
            fields["intent"] = nil
            return try await call(bridge, "get_build_readiness", [
                "context": MimicIntegration.context(try #require(bridge.project("fixture-agent")), profile: snapshot),
                "operation": .string("build"), "parameters": .object(fields), "simulatorConfirmed": .bool(false)
            ])
        }

        func restoreArguments(_ bridge: MimicIntegration, id: UUID, resourceID: String = "assets") throws -> [String: BridgeValue] {
            [
                "context": MimicIntegration.context(try #require(bridge.project("fixture-agent")), profile: snapshot), "resourceID": .string(resourceID),
                "expectedVersion": .null, "requestID": .string(id.uuidString), "userAuthorized": .bool(true)
            ]
        }
    }

    @Test func agentRestoresExactResourceWithSharedAdapterAndReadsTheOriginalTask() async throws {
        let f = try Fixture(mode: "extras", sharedAdapter: true)
        defer { f.cleanup() }
        let bridge = MimicIntegration(model: f.model, defaults: f.defaults)
        try await f.call(bridge, "bind_project", ["checkout": .string(f.root.path)])
        try await f.call(bridge, "bind_project", ["checkout": .string(f.root.path)], owner: "other-agent")
        let firstResource = f.root.appendingPathComponent("Generated/asset.txt")
        try FileManager.default.createDirectory(at: firstResource.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("already installed".utf8).write(to: firstResource)

        let initial = try await f.readiness(bridge)
        #expect(initial["resources"]["resourceID"] == .string("extras"))
        #expect(initial["resources"]["agentRecovery"]["available"] == .bool(true))
        let id = UUID()
        let arguments = try f.restoreArguments(bridge, id: id, resourceID: "extras")
        var denied = arguments
        denied["userAuthorized"] = .bool(false)
        #expect(try await f.call(bridge, WorkflowContract.restoreBuildResources, denied)["code"] == .string("explicitAuthorizationRequired"))
        #expect(f.model.records.isEmpty)

        async let first = f.call(bridge, WorkflowContract.restoreBuildResources, arguments)
        async let repeatCall = f.call(bridge, WorkflowContract.restoreBuildResources, arguments)
        let replies = try await [first, repeatCall]
        #expect(replies.allSatisfy { $0["id"] == .string(id.uuidString) })
        #expect(try await f.wait(id).resourceRecovery?.verified == true)
        #expect(f.model.records.count == 1)
        let task = ["taskID": .string(id.uuidString)] as [String: BridgeValue]
        let reopened = MimicIntegration(model: f.model, defaults: f.defaults)
        #expect(try await f.call(reopened, "get_task", task)["status"] == .string("succeeded"))
        #expect(try await f.call(reopened, WorkflowContract.restoreBuildResources, arguments)["resourceID"] == .string("extras"))
        await #expect(throws: (any Error).self) { try await f.call(bridge, "cancel_local_task", task, owner: "other-agent") }
        await #expect(throws: (any Error).self) { try await f.call(bridge, WorkflowContract.restoreBuildResources, arguments, owner: "other-agent") }
        let changed = arguments.merging(["resourceID": .string("assets")]) { _, value in value }
        await #expect(throws: (any Error).self) { try await f.call(bridge, WorkflowContract.restoreBuildResources, changed) }
        #expect(try await f.readiness(bridge)["blockers"].array?.contains { $0["code"] == .string("resourcesRequired") } == false)
        #expect(f.builds.records.isEmpty && !FileManager.default.fileExists(atPath: f.root.appendingPathComponent("compiler-marker").path))
    }

    @Test func agentRejectsWrongVersionAndProfileWithoutPermission() async throws {
        let allowed = try Fixture()
        defer { allowed.cleanup() }
        let allowedBridge = MimicIntegration(model: allowed.model, defaults: allowed.defaults)
        try await allowed.call(allowedBridge, "bind_project", ["checkout": .string(allowed.root.path)])
        var stale = try allowed.restoreArguments(allowedBridge, id: UUID())
        stale["expectedVersion"] = .string("changed")
        #expect(try await allowed.call(allowedBridge, WorkflowContract.restoreBuildResources, stale)["code"] == .string("context"))
        #expect(allowed.model.records.isEmpty)

        let privateResource = try Fixture(mcpAllowed: false)
        defer { privateResource.cleanup() }
        let privateBridge = MimicIntegration(model: privateResource.model, defaults: privateResource.defaults)
        try await privateResource.call(privateBridge, "bind_project", ["checkout": .string(privateResource.root.path)])
        #expect(try await privateResource.readiness(privateBridge)["resources"]["agentRecovery"]["available"] == .bool(false))
        let arguments = try privateResource.restoreArguments(privateBridge, id: UUID())
        #expect(try await privateResource.call(privateBridge, WorkflowContract.restoreBuildResources, arguments)["code"] == .string("unsupported"))
        #expect(privateResource.model.records.isEmpty)
    }

    @Test func agentDoesNotTurnUnverifiedExitIntoSuccessAcrossRestart() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let bridge = MimicIntegration(model: f.model, defaults: f.defaults)
        try await f.call(bridge, "bind_project", ["checkout": .string(f.root.path)])
        let requirement = try #require(f.snapshot.profile.buildResources?.first)
        let execution = ProfileExecution(snapshot: f.snapshot, actionID: requirement.recoveryActionID, parameters: requirement.recoveryParameters)
        var record = execution.record(id: UUID(), project: f.project)
        record.resourceRecovery = .init(resourceID: requirement.id, expectedVersion: nil, owner: "fixture-agent")
        record.status = .succeeded
        f.model.records = [record]
        #expect(try await f.call(bridge, "get_task", ["taskID": .string(record.id.uuidString)])["status"] == .string("verifying"))
        let history = HistoryStore(directory: f.root.appendingPathComponent("restart-history"))
        try history.save([record])
        #expect(try history.load().first?.status == .interrupted)
    }

    @Test func agentCancelsTheExactRecoveryAndNeverReplaysALostTask() async throws {
        let f = try Fixture(mode: "slow")
        defer { f.cleanup() }
        let bridge = MimicIntegration(model: f.model, defaults: f.defaults)
        try await f.call(bridge, "bind_project", ["checkout": .string(f.root.path)])
        #expect(try await f.call(bridge, "get_agent_state")["workflows"] == .null)
        #expect(try await f.call(bridge, "get_agent_state", ["includeWorkflows": .bool(true)])["workflows"] == AgentWorkflow.workflows)
        let id = UUID()
        let arguments = try f.restoreArguments(bridge, id: id)
        let task = ["taskID": BridgeValue.string(id.uuidString)]
        try await f.call(bridge, WorkflowContract.restoreBuildResources, arguments)
        try await f.call(bridge, "cancel_local_task", task)
        #expect(try await f.wait(id).status == .cancelled)
        #expect(!FileManager.default.fileExists(atPath: f.root.appendingPathComponent("Generated/asset.txt").path))

        // No task metadata remains. The retained request identity cannot be used for a new execution.
        f.model.records = []
        let reopened = MimicIntegration(model: f.model, defaults: f.defaults)
        #expect(try await f.call(reopened, "get_task", task)["status"] == .string("unknown"))
        #expect(try await f.call(reopened, WorkflowContract.restoreBuildResources, arguments)["status"] == .string("unknown"))
        #expect(f.model.records.isEmpty)
    }

    @Test func readinessAndAdmissionBlockMissingResourcesWithoutLaunchingCompiler() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        #expect(try await f.model.refreshBuildResources(project: f.project, platform: .ios).blocking)
        await #expect(throws: BuildError.resourcesRequired) { try await f.builds.submit(id: UUID(), project: f.project, parameters: f.parameters, source: "Fixture") }
        let bridge = MimicIntegration(model: f.model, defaults: f.defaults)
        var fields = try #require(BridgeValue.encode(f.parameters).object); fields["operation"] = nil; fields["intent"] = nil
        let response = try await bridge.buildRequest(.init(method: "get_build_readiness", parameters: ["context": MimicIntegration.context(f.project, profile: f.snapshot), "operation": .string("build"), "parameters": .object(fields), "simulatorConfirmed": .bool(false)]))
        #expect(response["status"] == .string("blocked"))
        #expect(response["resources"]["nextStep"]["actionID"] == .string("restore-resources"))
        #expect(f.builds.records.isEmpty && f.model.records.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.root.appendingPathComponent("compiler-marker").path))
    }

    @Test func resourceCardsRenderInFourThemes() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        _ = try await f.model.refreshBuildResources(project: f.project, platform: .ios)
        await f.builds.refreshCatalogue(project: f.project, includeTestPlans: true)
        f.builds.draft = f.parameters
        let requirement = try #require(f.snapshot.profile.buildResources?.first)
        let execution = ProfileExecution(snapshot: f.snapshot, actionID: requirement.recoveryActionID, parameters: requirement.recoveryParameters)
        var record = execution.record(id: UUID(), project: f.project)
        record.startedAt = Date().addingTimeInterval(-42)
        let evidence = ProcessInfo.processInfo.environment["MIMIC_BUILD_CARD_EVIDENCE"].map { URL(fileURLWithPath: $0) }
        if let evidence { try FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true) }
        let themes: [(String, PanelAppearance, ColorScheme)] = [("light", .tileGrid, .light), ("dark", .tileGrid, .dark), ("win95", .windows95, .light), ("xp", .windowsXP, .light)]
        for state in ["missing", "running", "failed"] {
            record.status = state == "running" ? .running : .failed
            record.finishedAt = state == "failed" ? Date() : nil
            record.error = state == "failed" ? "Fixture: ресурс по-прежнему отсутствует." : nil
            f.model.records = state == "missing" ? [] : [record]
            for (name, appearance, scheme) in themes { for (mode, width) in [("mini", 258.0), ("full", 528.0), ("extended", 420.0)] {
                let extended = mode == "extended"
                let content = BuildCardView(model: f.model, builds: f.builds, full: mode == "full", extended: extended)
                let view = VStack(alignment: .leading, spacing: 4) {
                    Text(text("panel.block.builds")).mimicFont(.heading).frame(height: 19)
                    content
                }.padding(12).frame(width: width, height: extended ? nil : 160)
                    .modifier(MimicCardBackground()).environment(\.mimicPanelAppearance, appearance).environment(\.colorScheme, scheme)
                let host = NSHostingView(rootView: view)
                let size = host.fittingSize
                #expect(extended || abs(size.height - 160) < 1)
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = host; host.layoutSubtreeIfNeeded()
                defer { window.close() }
                if let evidence {
                    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let png = try #require(bitmap.representation(using: .png, properties: [:]))
                    try png.write(to: evidence.appendingPathComponent("resource-\(state)-\(mode)-\(name).png"))
                }
            } }
        }
        f.model.records = []
    }

    @Test func explicitRecoveryUsesOneQueuedActionAndNeverAutomaticallyBuilds() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let id = UUID()
        async let first = f.model.restoreBuildResources(project: f.project, platform: .ios, resourceID: "assets", requestID: id)
        async let second = f.model.restoreBuildResources(project: f.project, platform: .ios, resourceID: "assets", requestID: id)
        let values = try await [first, second]
        #expect(values == [id, id])
        #expect(try await f.wait(id).status == .succeeded)
        #expect(f.model.records.count == 1 && f.builds.records.isEmpty)
        #expect(try await !f.model.refreshBuildResources(project: f.project, platform: .ios).blocking)
        #expect(try await f.model.restoreBuildResources(project: f.project, platform: .ios, resourceID: "assets", requestID: id) == id)
    }

    @Test func zeroExitWithoutResourcesIsRecordedAsFailed() async throws {
        let f = try Fixture(mode: "noop"); defer { f.cleanup() }
        let id = try await f.model.restoreBuildResources(project: f.project, platform: .ios, resourceID: "assets", requestID: UUID())
        let result = try await f.wait(id)
        #expect(result.exitCode == 0 && result.status == .failed)
        #expect(result.error == text("build.resources.verificationFailed"))
        #expect(f.model.cachedBuildResources(project: f.project, platform: .ios).blocking)
    }

    @Test func cancellationStopsRecoveryAndLeavesBuildBlocked() async throws {
        let f = try Fixture(mode: "slow"); defer { f.cleanup() }
        let id = try await f.model.restoreBuildResources(project: f.project, platform: .ios, resourceID: "assets", requestID: UUID())
        for _ in 0..<200 { if f.model.records.first(where: { $0.id == id })?.status == .running { break }; try await Task.sleep(for: .milliseconds(10)) }
        f.model.cancel(id: id)
        #expect(try await f.wait(id).status == .cancelled)
        #expect(f.model.cachedBuildResources(project: f.project, platform: .ios).blocking)
        #expect(!FileManager.default.fileExists(atPath: f.root.appendingPathComponent("Generated/asset.txt").path))
    }

    @Test func queuedBuildRechecksResourcesBeforeAnyCompilerCommand() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let id = try await f.model.restoreBuildResources(project: f.project, platform: .ios, resourceID: "assets", requestID: UUID())
        _ = try await f.wait(id)
        f.builds.schedule = {}
        let build = try await f.builds.submit(id: UUID(), project: f.project, parameters: f.parameters, source: "Fixture")
        try FileManager.default.removeItem(at: f.root.appendingPathComponent("Generated/asset.txt"))
        f.builds.start(build)
        for _ in 0..<300 { if f.builds.activity(build.id)?.status == .failed { break }; try await Task.sleep(for: .milliseconds(10)) }
        #expect(f.builds.activity(build.id)?.errorCode == "resourcesRequired")
        #expect(!FileManager.default.fileExists(atPath: f.root.appendingPathComponent("compiler-marker").path))
    }

    @Test func queuedBuildCannotBypassRequirementsByChangingProfile() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let id = try await f.model.restoreBuildResources(project: f.project, platform: .ios, resourceID: "assets", requestID: UUID())
        _ = try await f.wait(id)
        f.builds.schedule = {}
        let build = try await f.builds.submit(id: UUID(), project: f.project, parameters: f.parameters, source: "Fixture")
        f.model.activeProfile = nil
        f.builds.start(build)
        for _ in 0..<300 { if f.builds.activity(build.id)?.status == .failed { break }; try await Task.sleep(for: .milliseconds(10)) }
        #expect(f.builds.activity(build.id)?.errorCode == "context")
        #expect(!FileManager.default.fileExists(atPath: f.root.appendingPathComponent("compiler-marker").path))
    }
}
