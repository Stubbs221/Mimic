//
//  AgentCycleTests.swift
//  MimicAppTests
//
//  Created by Василий Маслов on 09.10.2026.
import Foundation
import Testing
import MimicCore
@testable import Mimic

@Suite(.serialized, .timeLimit(.minutes(2))) @MainActor struct AgentCycleTests {
    @MainActor private struct Fixture {
        let root: URL
        let checkout: URL
        let defaults: UserDefaults
        let suite: String
        let builds: BuildCoordinator
        let model: TaskCoordinator
        let integration: MimicIntegration
        let project: ProjectContext
        var parameters: BuildParameters { .init(scheme: "Fixture", destinationID: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA") }
        init(inspect: @escaping @Sendable (ProjectContext) async throws -> ProjectContext = { $0 },
             cleanupPreviewScans: AgentCleanupPreviewScans = AgentCleanupPreviewScans()) throws {
            root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("AgentCycle-" + UUID().uuidString)
            checkout = root.appendingPathComponent("checkout"); suite = "AgentCycle-" + UUID().uuidString
            defaults = try #require(UserDefaults(suiteName: suite))
            try FileManager.default.createDirectory(at: checkout.appendingPathComponent("Fixture.xcodeproj"), withIntermediateDirectories: true)
            try Data("one".utf8).write(to: checkout.appendingPathComponent("Source.swift"))
            for args in [["init", "-b", "main"], ["add", "."], ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-m", "Fixture"]] {
                try #require(EnvironmentInspector.capture("/usr/bin/git", args, directory: checkout.path).0 == 0)
            }
            project = try EnvironmentInspector.project(path: checkout.path, developerDirectory: "/fixture/Developer", appleTarget: .init(path: "Fixture.xcodeproj"))
            let helper = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MIMIC_HOST"] ?? FileManager.default.currentDirectoryPath + "/.build/arm64-apple-macosx/debug/TaskHost")
            let root = root
            builds = BuildCoordinator(directory: root.appendingPathComponent("support"), helper: helper, defaults: defaults, inspect: inspect, resolveDeveloper: { $0.developerDirectory! }, makeCommand: { record, path in
                try Data("called".utf8).write(to: root.appendingPathComponent(record.id.uuidString + ".called"))
                try FileManager.default.createDirectory(atPath: record.compilationDerivedDataPath ?? URL(fileURLWithPath: path!).deletingPathExtension().path + "-DerivedData", withIntermediateDirectories: true)
                if record.parameters.intent == .catalogue {
                    let base = URL(fileURLWithPath: path!).deletingPathExtension().path
                    let enumeration = #"""
                    {"testNodes":[
                      {"nodeType":"Test Case","nodeIdentifier":"Tests/Suite/plain()"},
                      {"nodeType":"Test Case","nodeIdentifier":"Tests/Suite/second()"},
                      {"nodeType":"Test Case","nodeIdentifier":"Tests/Suite/check(value:)","children":[
                        {"nodeType":"Test Case Run","nodeIdentifier":"case[0]"},
                        {"nodeType":"Test Case Run","nodeIdentifier":"case[1]"}
                      ]}
                    ]}
                    """#
                    try Data(enumeration.utf8).write(to: URL(fileURLWithPath: base + ".tests.json"))
                    if FileManager.default.fileExists(atPath: root.appendingPathComponent("editBeforeCatalogueLaunch").path) {
                        try Data("changed before launching".utf8).write(to: URL(fileURLWithPath: record.project.path).appendingPathComponent("Source.swift"))
                    }
                    let marker = root.appendingPathComponent(record.id.uuidString + ".launched").path
                    if FileManager.default.fileExists(atPath: root.appendingPathComponent("mapDuringCatalogue").path) {
                        let release = root.appendingPathComponent("releaseMappedSource").path
                        let script = """
                        import mmap, pathlib, sys, time
                        with pathlib.Path(sys.argv[1]).open('r+b') as source, mmap.mmap(source.fileno(), 0) as mapped:
                            original = mapped[:]
                            mapped[:] = b'two'
                            pathlib.Path(sys.argv[2]).touch()
                            deadline = time.monotonic() + 25
                            while not pathlib.Path(sys.argv[3]).exists() and time.monotonic() < deadline:
                                time.sleep(.01)
                            mapped[:] = original
                        """
                        return .init(executable: "/usr/bin/python3", arguments: ["-c", script, record.project.path + "/Source.swift", marker, release], directory: root.path, environment: [:])
                    }
                    let edit = root.appendingPathComponent("editDuringCatalogue").path
                    if let delay = try? String(contentsOfFile: edit, encoding: .utf8) {
                        let script = "import pathlib,sys,time; pathlib.Path(sys.argv[1]).write_text('edited by catalogue fixture'); pathlib.Path(sys.argv[2]).touch(); time.sleep(float(sys.argv[3]))"
                        return .init(executable: "/usr/bin/python3", arguments: ["-c", script, record.project.path + "/Source.swift", marker, delay], directory: root.path, environment: [:])
                    }
                    return .init(executable: "/usr/bin/touch", arguments: [marker], directory: root.path, environment: [:])
                }
                if FileManager.default.fileExists(atPath: root.appendingPathComponent("editDuringRun").path) {
                    return .init(executable: "/usr/bin/python3", arguments: ["-c", "import pathlib,time,sys; pathlib.Path(sys.argv[1]).write_text('during execution'); time.sleep(0.1)", record.project.path + "/Source.swift"], directory: root.path, environment: [:])
                }
                return .init(executable: "/usr/bin/true", arguments: [], directory: root.path, environment: [:])
            }, discover: { _, _, _, _, _ in
                var catalogue = BuildCatalogue(); catalogue.schemes = ["Fixture"]; catalogue.configurations = ["Debug"]; catalogue.destinations = [.init(id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", name: "Fixture")]; return catalogue
            })
            model = TaskCoordinator(directory: root.appendingPathComponent("support"), buildCoordinator: builds, defaults: defaults)
            model.projects = [project]; model.selectedProjectPath = project.path; builds.schedule = { }
            integration = MimicIntegration(model: model, defaults: defaults, cleanupPreviewScans: cleanupPreviewScans)
        }
        func cleanup() { model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        func payload() throws -> BridgeValue { var value = try #require(BridgeValue.encode(parameters).object); value["operation"] = nil; return .object(value) }
        func runCatalogue() async throws -> UUID {
            let id = UUID()
            let reply = try await integration.handle(.init(method: "start_test_catalogue", parameters: ["context": MimicIntegration.context(project), "parameters": try payload(), "requestID": .string(id.uuidString)], helperIdentity: .current))
            #expect(reply["status"] == .string("queued"))
            builds.start(try #require(builds.activity(id))); try await wait(id)
            #expect(builds.activity(id)?.status == .succeeded)
            return id
        }
        func wait(_ id: UUID) async throws {
            for _ in 0..<600 {
                if builds.activity(id)?.status.isPending == false { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            Issue.record("Fixture operation did not finish")
        }
        func selection(_ catalogue: UUID, clientSessionID: String? = nil) async throws -> String {
            let reply = try await integration.handle(.init(method: "validate_selected_tests", parameters: ["context": MimicIntegration.context(project), "catalogueID": .string(catalogue.uuidString), "scope": .string("method"), "testIdentifiers": .array([.string("Tests/Suite/plain()")])], clientSessionID: clientSessionID))
            return try #require(reply["selectionID"].string)
        }
    }
    @Test func buildForTestingUsesNativeQueueAndPersistsSHAWithoutTestExecution() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let id = UUID(), context = MimicIntegration.context(fixture.project)
        let request = MimicBridgeRequest(method: "build_for_testing", parameters: ["context": context, "parameters": try fixture.payload(), "requestID": .string(id.uuidString), "simulatorConfirmed": .bool(false)], helperIdentity: .current)
        let reply = try await fixture.integration.handle(request)
        #expect(reply["status"] == .string("queued") && reply["parameters"]["operation"] == .string("build-for-testing"))
        let record = try #require(fixture.builds.activity(id))
        #expect(record.parameters.testIdentifiers.isEmpty && record.selectionID == nil && record.parameters.intent == nil)
        #expect(record.sourceProvenance?.admitted != nil)
        fixture.builds.start(record); try await fixture.wait(id)
        #expect(fixture.builds.activity(id)?.status == .succeeded)
        let result = try await fixture.builds.result(id)
        #expect(result.verification == nil && result.tests.isEmpty && result.sourceProvenance?.finished != nil)
        let again = try await fixture.integration.handle(request)
        #expect(again["id"] == .string(id.uuidString) && fixture.builds.records.count == 1)
        let history = try BuildHistoryStore(directory: fixture.root.appendingPathComponent("support")).load()
        #expect(history.first?.parameters.operation == .buildForTesting && history.first?.selectedDeveloperDirectory == fixture.project.developerDirectory)
    }

    @Test(arguments: ["get_agent_state", "get_preparation_state"], [true, false])
    func preparationReadsUseCurrentBindingAfterWait(method: String, release: Bool) async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let other = try Fixture(); defer { other.cleanup() }
        let session = UUID().uuidString
        let snapshot = try Profile11Fixture.snapshot(directory: fixture.root)
        var profile = snapshot.profile
        let action = try #require(profile.actions.first { $0.presentation == .preparation })
        let requirement = PreparationRequirement(actionID: action.id, platforms: [.ios], parameters: [:], inputs: ["Source.swift"], required: true)
        profile.preparation = requirement
        fixture.model.activeProfile = .init(profile: profile, revision: snapshot.revision, directory: fixture.root.path)
        fixture.model.projects.append(other.project)
        var receipt = PreparationReceipt(activityID: UUID(), checkout: other.checkout.path, platform: .ios, profileID: profile.id, profileRevision: snapshot.revision, developer: "/fixture/Developer", parameters: [:], inputDigest: try requirement.inputDigest(path: other.checkout.path), completedAt: .now)
        receipt.toolchainIdentity = "fixture"
        receipt.completedStages = []
        fixture.model.preparationReceipts[other.checkout.path + "|ios"] = receipt

        _ = try await fixture.integration.handle(.init(method: "bind_project", parameters: ["checkout": .string(fixture.checkout.path)], clientSessionID: session))
        var gate: CheckedContinuation<String?, Never>?
        fixture.model.identifyPreparationToolchain = { _ in
            if gate != nil { return "fixture" }
            return await withCheckedContinuation { gate = $0 }
        }
        let direct = method == "get_preparation_state"
        let request = MimicBridgeRequest(method: method, parameters: direct ? ["platform": .string("ios")] : [:], clientSessionID: session)
        let pending = Task { try await fixture.integration.handle(request) }
        let deadline = ContinuousClock.now + .seconds(5)
        while gate == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let paused = try #require(gate)
        do {
            defer { paused.resume(returning: "fixture") }
            if release {
                _ = try await fixture.integration.handle(.init(method: "release_client_session", clientSessionID: session))
            } else {
                _ = try await fixture.integration.handle(.init(method: "bind_project", parameters: ["checkout": .string(other.checkout.path)], clientSessionID: session))
            }
        }
        if direct && release {
            do {
                _ = try await pending.value
                Issue.record("Released session received a preparation receipt")
            } catch let error as MimicIntegration.IntegrationError {
                #expect(error.code == "context")
            }
            return
        }
        let reply = try await pending.value
        if direct {
            #expect(reply["status"] == .string("current"))
            #expect(reply["receipt"]["checkout"] == .string(other.checkout.path))
            return
        }
        if release {
            #expect(reply["context"] == .null && reply["needsBinding"] == .bool(true))
            #expect(reply["preparation"] == .null)
        } else {
            #expect(reply["context"]["checkoutId"] == .string(other.checkout.path) && reply["needsBinding"] == .bool(false))
            #expect(reply["preparation"]["status"] == .string("current"))
        }
    }

    @Test func catalogueMonitorDetectsUnsyncedMappedEditBeforeRestoration() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let source = fixture.checkout.appendingPathComponent("Source.swift")
        let versions = try FileManager.default.attributesOfItem(atPath: source.path)
        let id = UUID()
        let request = MimicBridgeRequest(method: "start_test_catalogue", parameters: [
            "context": MimicIntegration.context(fixture.project),
            "parameters": try fixture.payload(),
            "requestID": .string(id.uuidString)
        ])
        #expect(try await fixture.integration.handle(request)["status"] == .string("queued"))
        let queued = try #require(fixture.builds.activity(id))
        try Data().write(to: fixture.root.appendingPathComponent("mapDuringCatalogue"))
        fixture.builds.start(queued)
        let marker = fixture.root.appendingPathComponent(id.uuidString + ".launched")
        let deadline = ContinuousClock.now + .seconds(15)
        while !FileManager.default.fileExists(atPath: marker.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try Data(contentsOf: source) == Data("two".utf8))
        let mapped = try FileManager.default.attributesOfItem(atPath: source.path)
        #expect(mapped[.modificationDate] as? Date == versions[.modificationDate] as? Date)
        #expect(mapped[.size] as? NSNumber == versions[.size] as? NSNumber)
        while (fixture.builds.activity(id)?.sourceProvenance?.observationCount ?? 0) < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(fixture.builds.activity(id)?.sourceProvenance?.changed == true)
        try Data().write(to: fixture.root.appendingPathComponent("releaseMappedSource"))
        try await fixture.wait(id)
        let completed = try #require(fixture.builds.activity(id))
        #expect(completed.status == .succeeded)
        #expect(completed.sourceProvenance?.stability == "changed")
        #expect(completed.sourceProvenance?.finished == queued.sourceProvenance?.admitted)
    }

    @Test func catalogueMonitorDetectsSameSizeEditAndKeepsObservedChange() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let file = fixture.checkout.appendingPathComponent("Source.swift")
        let original = try Data(contentsOf: file)
        let modification = try #require(FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
        let id = UUID()
        let request = MimicBridgeRequest(method: "start_test_catalogue", parameters: [
            "context": MimicIntegration.context(fixture.project),
            "parameters": try fixture.payload(),
            "requestID": .string(id.uuidString)
        ])
        #expect(try await fixture.integration.handle(request)["status"] == .string("queued"))
        // Keep the fixture process alive, then restore its first edit before checking the monitor.
        try Data("30".utf8).write(to: fixture.root.appendingPathComponent("editDuringCatalogue"))
        let queued = try #require(fixture.builds.activity(id))
        fixture.builds.start(queued)
        let marker = fixture.root.appendingPathComponent(id.uuidString + ".launched")
        let deadline = ContinuousClock.now + .seconds(25)
        while !FileManager.default.fileExists(atPath: marker.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(FileManager.default.fileExists(atPath: marker.path))
        try original.write(to: file)
        while (fixture.builds.activity(id)?.sourceProvenance?.observationCount ?? 0) < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(fixture.builds.activity(id)?.sourceProvenance?.stability == "unchangedObserved")

        try Data("two".utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: modification], ofItemAtPath: file.path)
        while fixture.builds.activity(id)?.sourceProvenance?.changed != true, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(fixture.builds.activity(id)?.sourceProvenance?.changed == true)
        try original.write(to: file)
        fixture.builds.cancel(id)
        try await fixture.wait(id)
        let completed = try #require(fixture.builds.activity(id))
        #expect(completed.status == .cancelled)
        #expect(completed.sourceProvenance?.stability == "changed")
        #expect(completed.sourceProvenance?.finished == queued.sourceProvenance?.admitted)
    }

    @Test(arguments: [false, true])
    func catalogueFinalizationKeepsChangesOnCompletionAndCancellation(cancel: Bool) async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        try Data((cancel ? "30" : "0").utf8).write(to: fixture.root.appendingPathComponent("editDuringCatalogue"))
        let id = UUID()
        let response = try await fixture.integration.handle(.init(method: "start_test_catalogue", parameters: [
            "context": MimicIntegration.context(fixture.project),
            "parameters": try fixture.payload(),
            "requestID": .string(id.uuidString)
        ]))
        #expect(response["status"] == .string("queued"))
        let queued = try #require(fixture.builds.activity(id))
        fixture.builds.start(queued)
        if cancel {
            let marker = fixture.root.appendingPathComponent(id.uuidString + ".launched")
            let deadline = ContinuousClock.now + .seconds(5)
            while !FileManager.default.fileExists(atPath: marker.path), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(FileManager.default.fileExists(atPath: marker.path))
            fixture.builds.cancel(id)
        }
        try await fixture.wait(id)
        let completed = try #require(fixture.builds.activity(id))
        let finalRevision = try await SourceRevisionReader.observe(path: fixture.project.path)
        #expect(completed.status == (cancel ? .cancelled : .succeeded))
        #expect(completed.sourceProvenance?.finished == finalRevision)
        #expect(completed.sourceProvenance?.stability == "changed")
        #expect(completed.changes?.observed.map(\.path) == ["Source.swift"])
        let result = try await fixture.builds.result(id)
        #expect(result.sourceProvenance?.finished == finalRevision)
    }

    @Test(arguments: [false, true])
    func catalogueLaunchChecksRevisionAndKeepsGitBaseline(editBeforeLaunch: Bool) async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        try Data("pre-existing edit".utf8).write(to: fixture.checkout.appendingPathComponent("New.swift"))
        let id = UUID()
        let response = try await fixture.integration.handle(.init(method: "start_test_catalogue", parameters: [
            "context": MimicIntegration.context(fixture.project),
            "parameters": try fixture.payload(),
            "requestID": .string(id.uuidString)
        ]))
        #expect(response["status"] == .string("queued"))
        let queued = try #require(fixture.builds.activity(id))
        if editBeforeLaunch {
            try Data().write(to: fixture.root.appendingPathComponent("editBeforeCatalogueLaunch"))
        }
        fixture.builds.start(queued)
        try await fixture.wait(id)
        let completed = try #require(fixture.builds.activity(id))
        let launched = FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent(id.uuidString + ".launched").path)
        if editBeforeLaunch {
            #expect(completed.status == .failed && completed.errorCode == "sourceChanged")
            #expect(!launched)
        } else {
            #expect(launched && completed.status == .succeeded)
            #expect(completed.sourceProvenance?.started == queued.sourceProvenance?.admitted)
            #expect(completed.changes?.preExisting == ["New.swift"])
            #expect(completed.changes?.observed.isEmpty == true)
        }
    }

    @Test func concurrentCatalogueRetriesShareReservationAndSourceSnapshot() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let id = UUID()
        let input = try fixture.payload()
        let context = MimicIntegration.context(fixture.project)
        let request = MimicBridgeRequest(method: "start_test_catalogue", parameters: ["context": context, "parameters": input, "requestID": .string(id.uuidString)])
        var gate: CheckedContinuation<Void, Never>?
        var preflights = 0
        fixture.builds.checkPreparation = { _, _, _ in
            preflights += 1
            if preflights == 1 { await withCheckedContinuation { gate = $0 } }
        }
        let original = Task { try await fixture.integration.handle(request) }
        let deadline = ContinuousClock.now + .seconds(5)
        while gate == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let paused = try #require(gate)
        let retries = (0..<5).map { _ in Task { try await fixture.integration.handle(request) } }
        do {
            defer { paused.resume() }
            var different = try #require(input.object)
            different["scheme"] = .string("Different")
            await #expect(throws: BuildError.duplicate) {
                try await fixture.integration.handle(.init(method: "start_test_catalogue", parameters: ["context": context, "parameters": .object(different), "requestID": .string(id.uuidString)]))
            }
            try Data("edited during preparation".utf8).write(to: fixture.checkout.appendingPathComponent("Source.swift"))
        }
        #expect(try await original.value["id"] == .string(id.uuidString))
        for retry in retries { #expect(try await retry.value["id"] == .string(id.uuidString)) }
        #expect(preflights == 1 && fixture.builds.records.filter { $0.id == id }.count == 1)
        let queued = try #require(fixture.builds.activity(id))
        #expect(queued.strictSource == true)
        let observed = try await SourceRevisionReader.observe(path: fixture.project.path)
        #expect(queued.sourceProvenance?.admitted == observed)
    }

    @Test func compactStateIsScopedBoundedAndNeverEnumerates() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let reply = try await fixture.integration.handle(.init(method: "get_agent_state", clientSessionID: UUID().uuidString, helperIdentity: .current))
        #expect(reply["needsBinding"] == .bool(true) && reply["context"] == .null)
        #expect(reply["delivery"]["compatibility"] == .string("compatible"))
        #expect(try JSONEncoder().encode(reply).count < 8192)
        #expect(reply["actions"] == .null && fixture.builds.records.isEmpty)
    }
    @Test func cataloguePaginationValidationAndSourceChangeAreNative() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let id = try await fixture.runCatalogue()
        let first = try await fixture.integration.handle(.init(method: "get_test_catalogue", parameters: ["catalogueID": .string(id.uuidString), "limit": .number(1)]))
        #expect(first["complete"] == .bool(true) && first["tests"].array?.count == 1)
        let second = try await fixture.integration.handle(.init(method: "get_test_catalogue", parameters: ["catalogueID": .string(id.uuidString), "limit": .number(1), "cursor": first["nextCursor"]]))
        #expect(first["tests"] != second["tests"])
        let buildResult = MimicBridgeRequest(method: "get_build_result", parameters: ["activityID": .string(id.uuidString)])
        #expect(try await fixture.integration.handle(buildResult)["sourceFreshness"] == .string("current"))
        let wholeClass = try await fixture.integration.handle(.init(method: "validate_selected_tests", parameters: [
            "context": MimicIntegration.context(fixture.project), "catalogueID": .string(id.uuidString),
            "scope": .string("class"), "testIdentifiers": .array([.string("Tests/Suite")])
        ]))
        let classID = try #require(wholeClass["selectionID"].string.flatMap(UUID.init(uuidString:)))
        let saved = try #require(try fixture.integration.selectionStore.load(classID))
        #expect(wholeClass["count"].integer == 3)
        #expect(saved.parameters.testIdentifiers == ["Tests/Suite/check(value:)", "Tests/Suite/plain()", "Tests/Suite/second()"])
        #expect(saved.expectedCases == ["Tests/Suite/check(value:)": ["case[0]", "case[1]"]])
        let selection = try await fixture.selection(id)
        try Data("changed".utf8).write(to: fixture.checkout.appendingPathComponent("Source.swift"))
        let stale = try await fixture.integration.handle(.init(method: "get_test_catalogue", parameters: ["catalogueID": .string(id.uuidString), "limit": .number(1), "cursor": first["nextCursor"]]))
        #expect(stale["stale"] == .bool(true) && stale["complete"] == .bool(false))
        #expect(try await fixture.integration.handle(buildResult)["sourceFreshness"] == .string("stale"))
        await #expect(throws: BuildError.sourceChanged) {
            try await fixture.integration.handle(.init(method: "run_verified_tests", parameters: ["context": MimicIntegration.context(fixture.project), "selectionID": .string(selection), "requestID": .string(UUID().uuidString)]))
        }
        #expect(fixture.builds.records.count == 1)
        try Data("one".utf8).write(to: fixture.checkout.appendingPathComponent("Source.swift"))
        #expect(try await fixture.integration.handle(buildResult)["sourceFreshness"] == .string("current"))
    }

    @Test(arguments: [false, true]) func releasedSessionCannotReceiveCatalogueFromInFlightRead(invalidCursor: Bool) async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let catalogue = try await fixture.runCatalogue()
        let session = UUID().uuidString
        _ = try await fixture.integration.handle(.init(method: "bind_project", parameters: ["checkout": .string(fixture.project.path)], clientSessionID: session))
        var parameters = ["catalogueID": BridgeValue.string(catalogue.uuidString)]
        if invalidCursor { parameters["cursor"] = .string("missingIdentifier") }
        let request = MimicBridgeRequest(method: "get_test_catalogue", parameters: parameters, clientSessionID: session)
        var started = false
        let pending = Task {
            started = true
            return try await fixture.integration.handle(request)
        }
        while !started { await Task.yield() }
        _ = try await fixture.integration.handle(.init(method: "release_client_session", clientSessionID: session))
        await #expect(throws: BuildError.notFound) { try await pending.value }
    }

    @Test(arguments: ["start_test_catalogue", "run_verified_tests", "build_project", "build_for_testing", "run_selected_tests"])
    func workflowAdmissionRechecksSessionAtQueueWriteAndAllowsRetry(method: String) async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let catalogue = method == "run_verified_tests" ? try await fixture.runCatalogue() : nil
        let session = UUID().uuidString, id = UUID()
        let bind = MimicBridgeRequest(method: "bind_project", parameters: ["checkout": .string(fixture.project.path)], clientSessionID: session)
        _ = try await fixture.integration.handle(bind)
        let project = try #require(fixture.integration.project("mcp-session:" + session))
        var parameters = ["context": MimicIntegration.context(project), "requestID": BridgeValue.string(id.uuidString)]
        if let catalogue {
            parameters["selectionID"] = .string(try await fixture.selection(catalogue, clientSessionID: session))
        } else {
            var input = try #require(try fixture.payload().object)
            if method == "run_selected_tests" {
                input["testIdentifiers"] = .array([.string("Tests/Suite/plain()")])
            }
            parameters["parameters"] = .object(input)
            if method != "start_test_catalogue" { parameters["simulatorConfirmed"] = .bool(false) }
        }
        let request = MimicBridgeRequest(method: method, parameters: parameters, clientSessionID: session)
        var gate: CheckedContinuation<Void, Never>?
        fixture.builds.checkPreparation = { _, _, _ in await withCheckedContinuation { gate = $0 } }
        let pending = Task { try await fixture.integration.handle(request) }
        let deadline = ContinuousClock.now + .seconds(5)
        while gate == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let ready = try #require(gate)
        do {
            defer { ready.resume() }
            _ = try await fixture.integration.handle(.init(method: "release_client_session", clientSessionID: session))
        }
        do {
            _ = try await pending.value
            Issue.record("An unbound session admitted an operation")
        } catch let error as MimicIntegration.IntegrationError {
            #expect(error.code == "context")
        }
        #expect(fixture.builds.activity(id) == nil)

        fixture.builds.checkPreparation = { _, _, _ in }
        _ = try await fixture.integration.handle(bind)
        let retry = try await fixture.integration.handle(request)
        #expect(retry["status"] == .string("queued"))
        #expect(fixture.builds.activity(id)?.project == project)
    }

    @Test func stoppingCIRepairInvalidatesPreflightEvenAfterResume() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let session = UUID().uuidString, owner = "mcp-session:" + session, requestID = UUID()
        fixture.integration.clientCheckouts[owner] = fixture.project.path
        let connection = GitLabConnection(baseURL: URL(string: "https://ci.example.invalid")!, projectID: 1, projectPath: "fixture/app")
        let pipeline = try JSONDecoder().decode(CIPipeline.self, from: Data(#"{"id":7,"status":"failed","sha":"fixture","ref":"fixture","web_url":"https://ci.example.invalid/pipelines/7"}"#.utf8))
        let summary = CICompactSummary(entry: .init(pipeline: pipeline), context: .init(project: fixture.project, connection: connection), accountID: 1, checks: nil, updatedAt: nil, stale: false)
        let snapshot = CIAnalysisSnapshot(summary: summary, connection: connection, mode: .repairAndPush)
        var repair = CIRepairSession(snapshot: snapshot, mode: .repairAndPush, jobs: [.init(id: 1, name: "Fixture", url: URL(string: "https://ci.example.invalid/jobs/1")!)], profileRevision: nil, owner: owner)
        repair.worktree = fixture.project.path
        repair.stage = "verification"
        repair.mappings = [.init(name: "Fixture", platform: .ios, workspace: "Fixture.xcodeproj", scheme: "Fixture", configuration: "Debug", testPlan: "Fixture.xctestplan", configurationPaths: ["Source.swift"])]
        try fixture.model.ciRepair.save(repair)
        let workflow = repair.id.uuidString
        let context = MimicIntegration.context(fixture.project)
        let earlierAuthorization = fixture.integration.buildAdmissionAuthorization(context, project: fixture.project, thread: owner, workflow: workflow)
        var parameters = try #require(try fixture.payload().object)
        parameters["platform"] = .string("ios"); parameters["testPlan"] = .string("Fixture")
        let request = MimicBridgeRequest(method: "build_for_testing", parameters: ["context": context, "parameters": .object(parameters), "workflowID": .string(workflow), "requestID": .string(requestID.uuidString), "simulatorConfirmed": .bool(false)], clientSessionID: session)
        var gate: CheckedContinuation<Void, Never>?
        fixture.builds.checkPreparation = { _, _, _ in await withCheckedContinuation { gate = $0 } }
        let pending = Task { try await fixture.integration.handle(request) }
        let deadline = ContinuousClock.now + .seconds(5)
        while gate == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let ready = try #require(gate)
        do {
            defer { ready.resume() }
            try fixture.model.stopCIRepair(repair)
            #expect(try fixture.model.ciRepair.store.load(repair.id).stage == "interrupted")
            try fixture.model.ciRepair.save(repair)
            #expect(throws: BuildError.context) { try earlierAuthorization() }
        }
        await #expect(throws: CancellationError.self) { try await pending.value }
        #expect(fixture.builds.activity(requestID) == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent(requestID.uuidString + ".called").path))
        fixture.builds.checkPreparation = { _, _, _ in }
        #expect(try await fixture.integration.handle(request)["status"] == .string("queued"))
    }
    @Test func queuedChangePreventsProcessAndDuplicateRetainsOriginalOperation() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let catalogue = try await fixture.runCatalogue(), selection = try await fixture.selection(catalogue), id = UUID()
        let request = MimicBridgeRequest(method: "run_verified_tests", parameters: ["context": MimicIntegration.context(fixture.project), "selectionID": .string(selection), "requestID": .string(id.uuidString)])
        _ = try await fixture.integration.handle(request)
        try Data("queued edit".utf8).write(to: fixture.checkout.appendingPathComponent("Source.swift"))
        _ = try await fixture.integration.handle(request)
        fixture.builds.start(try #require(fixture.builds.activity(id))); try await fixture.wait(id)
        #expect(fixture.builds.activity(id)?.errorCode == "sourceChanged")
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent(id.uuidString + ".called").path))
    }
    @Test func cleanupUsesSharedQueueAndRejectsChangedPreview() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let catalogue = try await fixture.runCatalogue()
        let storage = BuildResultStore(root: fixture.builds.artifactRoot)
        var saved = try #require(try storage.load(catalogue))
        saved.artifactAvailability = "available"
        try storage.save(saved, id: catalogue)
        let original = try await fixture.builds.result(catalogue)
        let preview = try await fixture.integration.handle(.init(method: "preview_artifact_cleanup", parameters: ["activityID": .string(catalogue.uuidString)]))
        let id = UUID()
        let reply = try await fixture.integration.handle(.init(method: "cleanup_activity_artifacts", parameters: ["previewID": preview["previewID"], "requestID": .string(id.uuidString)]))
        #expect(reply["status"] == .string("queued"))
        #expect(fixture.builds.activity(id)?.sourceProvenance == nil)
        let target = try #require(fixture.builds.activity(catalogue))
        #expect(throws: WorkflowFieldError.self) { try fixture.builds.resultForDelivery(original, activity: target) }
        #expect(FileManager.default.fileExists(atPath: fixture.builds.artifactRoot.appendingPathComponent(catalogue.uuidString + ".tests.json").path))
        let source = fixture.checkout.appendingPathComponent("Source.swift")
        let edit = Data("edited after cleanup admission".utf8)
        try edit.write(to: source)
        fixture.builds.start(try #require(fixture.builds.activity(id))); try await fixture.wait(id)
        #expect(fixture.builds.activity(id)?.status == .succeeded)
        #expect(fixture.builds.activity(id)?.sourceProvenance == nil && fixture.builds.activity(id)?.changes == nil)
        #expect(try Data(contentsOf: source) == edit)
        #expect(!FileManager.default.fileExists(atPath: fixture.builds.artifactRoot.appendingPathComponent(catalogue.uuidString + ".tests.json").path))
        let again = try await fixture.integration.handle(.init(method: "cleanup_activity_artifacts", parameters: ["previewID": preview["previewID"], "requestID": .string(id.uuidString)]))
        #expect(again["activityID"] == .string(id.uuidString))

        let late = try fixture.builds.resultForDelivery(original, activity: target)
        #expect(late.artifactAvailability == "expired" && late.extractionErrors == ["resultRemoved"])
        let request = MimicBridgeRequest(method: "get_build_result", parameters: ["activityID": .string(catalogue.uuidString)])
        let queries = (0..<8).map { _ in Task { try await fixture.integration.handle(request) } }
        for query in queries {
            let result = try await query.value
            #expect(result["artifactAvailability"] == .string("expired") && result["processOutcome"] == .string("succeeded"))
            #expect(result["extractionErrors"].array == [.string("resultRemoved")])
        }
        #expect(try storage.load(catalogue) == nil)
        try await fixture.builds.flushHistory()
        let restored = BuildCoordinator(directory: fixture.root.appendingPathComponent("support"), helper: URL(fileURLWithPath: "/missing"), defaults: fixture.defaults)
        defer { restored.stop() }
        #expect(try await restored.result(catalogue).extractionErrors == ["resultRemoved"])
        #expect(try storage.load(catalogue) == nil)
    }

    @Test func busyCleanupRejectsBeforeReadingArtifacts() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let target = try await fixture.runCatalogue()
        let log = fixture.builds.artifactRoot.appendingPathComponent(target.uuidString + ".log")
        let data = Data("removable artifact".utf8)
        try data.write(to: log)
        let preview = try await fixture.integration.handle(.init(method: "preview_artifact_cleanup", parameters: ["activityID": .string(target.uuidString)]))
        let blocker = try await fixture.builds.submit(id: UUID(), project: fixture.project, parameters: fixture.parameters, source: "Fixture")

        // With an idle queue this symlink fails the artifact scanner before any admission.
        let savedLog = fixture.root.appendingPathComponent("original-build-log")
        try FileManager.default.moveItem(at: log, to: savedLog)
        try FileManager.default.createSymbolicLink(at: log, withDestinationURL: fixture.checkout.appendingPathComponent("Source.swift"))
        let id = UUID()
        let request = MimicBridgeRequest(method: "cleanup_activity_artifacts", parameters: ["previewID": preview["previewID"], "requestID": .string(id.uuidString)])
        let blocked = try await fixture.integration.handle(request)
        #expect(blocked["code"] == .string("busy") && blocked["existingActivityID"] == .string(blocker.id.uuidString))
        #expect(fixture.builds.activity(id) == nil)

        fixture.builds.cancel(blocker.id)
        await #expect(throws: BuildError.arguments) { try await fixture.integration.handle(request) }
        try FileManager.default.removeItem(at: log)
        try FileManager.default.moveItem(at: savedLog, to: log)
        #expect(try await fixture.integration.handle(request)["status"] == .string("queued"))
    }

    private actor PreviewScanGate {
        var reads = 0
        private var open = false
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func inspect(_ paths: [URL], root: URL) async throws -> [ManagedArtifact] {
            reads += 1
            if !open { await withCheckedContinuation { waiting.append($0) } }
            return try await ManagedArtifactReader.inspect(paths, root: root)
        }

        func release() {
            open = true
            for continuation in waiting { continuation.resume() }
            waiting.removeAll()
        }
    }

    @Test func concurrentCleanupPreviewsShareScanButRecheckEachBinding() async throws {
        let gate = PreviewScanGate()
        let scans = AgentCleanupPreviewScans(read: { try await gate.inspect($0, root: $1) })
        let fixture = try Fixture(cleanupPreviewScans: scans); defer { fixture.cleanup() }
        let target = try await fixture.runCatalogue()
        let first = UUID().uuidString, second = UUID().uuidString
        for session in [first, second] {
            fixture.integration.clientCheckouts["mcp-session:" + session] = fixture.project.path
        }
        func preview(_ session: String) -> MimicBridgeRequest {
            .init(method: "preview_artifact_cleanup", parameters: ["activityID": .string(target.uuidString)], clientSessionID: session)
        }

        var entered = 0
        let requests = [first, first, second, first].map { session in
            Task {
                entered += 1
                return try await fixture.integration.handle(preview(session))
            }
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while entered != requests.count, ContinuousClock.now < deadline { await Task.yield() }
        while await gate.reads == 0, ContinuousClock.now < deadline { await Task.yield() }
        #expect(entered == requests.count)
        requests[3].cancel()
        _ = try await fixture.integration.handle(.init(method: "release_client_session", clientSessionID: second))
        await gate.release()

        let original = try await requests[0].value
        let matching = try await requests[1].value
        #expect(original["artifacts"] == matching["artifacts"])
        #expect(original["previewID"] != matching["previewID"])
        await #expect(throws: BuildError.context) { try await requests[2].value }
        await #expect(throws: CancellationError.self) { try await requests[3].value }
        #expect(await gate.reads == 1)

        let changed = fixture.builds.artifactRoot.appendingPathComponent(target.uuidString + ".tests.json")
        try Data("new bytes".utf8).write(to: changed)
        let fresh = try await fixture.integration.handle(preview(first))
        #expect(fresh["artifacts"] != original["artifacts"])
        #expect(await gate.reads == 2)
    }

    @Test(arguments: [true, false])
    func cleanupReceiptPreventsResultResurrection(legacy: Bool) async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let target = try await fixture.runCatalogue()
        try await fixture.builds.flushHistory()
        let directory = fixture.root.appendingPathComponent("support")
        let historyStore = BuildHistoryStore(directory: directory)
        let path = BuildResultStore(root: historyStore.directory).url(target)
        let artifact = try ManagedArtifactReader.inspect(path, root: historyStore.directory)
        var parameters = fixture.parameters
        parameters.intent = .cleanup
        var receipt = BuildActivity(project: fixture.project, parameters: parameters, source: "Fixture")
        receipt.status = legacy ? .succeeded : .running
        receipt.cleanupActivityID = target
        receipt.cleanupArtifacts = [artifact]
        if legacy { receipt.cleanupRemoved = [artifact.id] }
        else { receipt.cleanupResultRemovalStarted = true }
        var history = try historyStore.load()
        history.append(receipt)
        try historyStore.save(history)
        try FileManager.default.removeItem(at: path)

        let restored = BuildCoordinator(directory: directory, helper: URL(fileURLWithPath: "/missing"), defaults: fixture.defaults)
        defer { restored.stop() }
        #expect(try await restored.result(target).extractionErrors == ["resultRemoved"])
        #expect(!FileManager.default.fileExists(atPath: path.path))
    }

    @Test func cleanupPreviewsRotateIndependentlyAndReleaseWithTheirSession() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let target = try await fixture.runCatalogue()
        let first = UUID().uuidString
        let second = UUID().uuidString
        for session in [first, second] {
            fixture.integration.clientCheckouts["mcp-session:" + session] = fixture.project.path
        }
        func preview(_ session: String) async throws -> BridgeValue {
            try await fixture.integration.handle(.init(method: "preview_artifact_cleanup", parameters: ["activityID": .string(target.uuidString)], clientSessionID: session))["previewID"]
        }
        func confirm(_ id: BridgeValue, _ session: String, requestID: UUID = UUID()) async throws -> BridgeValue {
            try await fixture.integration.handle(.init(method: "cleanup_activity_artifacts", parameters: ["previewID": id, "requestID": .string(requestID.uuidString)], clientSessionID: session))
        }

        let oldest = try await preview(first)
        let otherSession = try await preview(second)
        let requests = (0..<100).map { _ in Task { try await preview(first) } }
        for request in requests { #expect(try await request.value.string != nil) }
        let latest = try await preview(first)
        await #expect(throws: BuildError.context) { try await confirm(oldest, first) }
        await #expect(throws: BuildError.context) { try await confirm(otherSession, first) }
        let admitted = UUID()
        #expect(try await confirm(otherSession, second, requestID: admitted)["status"] == .string("queued"))
        #expect(try await preview(second).string != nil)

        _ = try await fixture.integration.handle(.init(method: "release_client_session", clientSessionID: first))
        fixture.integration.clientCheckouts["mcp-session:" + first] = fixture.project.path
        await #expect(throws: BuildError.context) { try await confirm(latest, first) }
        #expect(try await confirm(otherSession, second, requestID: admitted)["previewID"] == otherSession)
    }

    private actor InspectionGate {
        private var armed = false
        private var waiting: CheckedContinuation<Void, Never>?
        var entered: Bool { waiting != nil }

        func arm() { armed = true }
        func inspect(_ project: ProjectContext) async -> ProjectContext {
            if armed { await withCheckedContinuation { waiting = $0 } }
            return project
        }
        func release() {
            armed = false
            waiting?.resume()
            waiting = nil
        }
    }

    @Test func cleanupAdmissionRejectsReboundSessionAndAllowsOriginalRetry() async throws {
        let gate = InspectionGate()
        let fixture = try Fixture(inspect: { await gate.inspect($0) }); defer { fixture.cleanup() }
        let id = try await fixture.runCatalogue(), cleanupID = UUID(), session = UUID().uuidString
        let thread = "mcp-session:" + session
        fixture.integration.clientCheckouts[thread] = fixture.project.path
        let preview = try await fixture.integration.handle(.init(method: "preview_artifact_cleanup", parameters: ["activityID": .string(id.uuidString)], clientSessionID: session))
        let request = MimicBridgeRequest(method: "cleanup_activity_artifacts", parameters: ["previewID": preview["previewID"], "requestID": .string(cleanupID.uuidString)], clientSessionID: session)
        let artifact = fixture.builds.artifactRoot.appendingPathComponent(id.uuidString + ".tests.json")

        await gate.arm()
        let pending = Task { try await fixture.integration.handle(request) }
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await gate.entered), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await gate.entered)
        let second = ProjectContext(path: fixture.root.appendingPathComponent("other-checkout").path, developerDirectory: fixture.project.developerDirectory)
        fixture.model.projects.append(second)
        fixture.integration.clientCheckouts[thread] = second.path
        await gate.release()
        await #expect(throws: MimicIntegration.IntegrationError.self) { try await pending.value }
        #expect(fixture.builds.activity(cleanupID) == nil)
        #expect(FileManager.default.fileExists(atPath: artifact.path))

        fixture.integration.clientCheckouts[thread] = fixture.project.path
        #expect(try await fixture.integration.handle(request)["status"] == .string("queued"))
        fixture.builds.start(try #require(fixture.builds.activity(cleanupID)))
        try await fixture.wait(cleanupID)
        #expect(fixture.builds.activity(cleanupID)?.status == .succeeded)
        #expect(!FileManager.default.fileExists(atPath: artifact.path))
        fixture.integration.clientCheckouts[thread] = second.path
        await #expect(throws: BuildError.context) { try await fixture.integration.handle(request) }
    }

    @Test func concurrentCleanupKeepsTheOriginalPreviewAcrossRestart() async throws {
        let gate = InspectionGate()
        let fixture = try Fixture(inspect: { await gate.inspect($0) }); defer { fixture.cleanup() }
        let target = try await fixture.runCatalogue(), id = UUID()
        let previewRequest = MimicBridgeRequest(method: "preview_artifact_cleanup", parameters: ["activityID": .string(target.uuidString)])
        let first = try await fixture.integration.handle(previewRequest)
        let second = try await fixture.integration.handle(previewRequest)
        #expect(first["previewID"] != second["previewID"])
        func confirmation(_ preview: BridgeValue) -> MimicBridgeRequest {
            .init(method: "cleanup_activity_artifacts", parameters: ["previewID": preview["previewID"], "requestID": .string(id.uuidString)])
        }

        await gate.arm()
        let admitted = Task { try await fixture.integration.handle(confirmation(first)) }
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await gate.entered), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await gate.entered)
        await #expect(throws: BuildError.duplicate) { try await fixture.integration.handle(confirmation(second)) }
        let repeated = Task { try await fixture.integration.handle(confirmation(first)) }
        await gate.release()
        let reply = try await admitted.value
        #expect(try await repeated.value["activityID"] == reply["activityID"])
        #expect(reply["previewID"] == first["previewID"])
        #expect(fixture.builds.records.filter { $0.id == id }.count == 1)
        fixture.builds.start(try #require(fixture.builds.activity(id)))
        try await fixture.wait(id)
        try await fixture.builds.flushHistory()

        let directory = fixture.root.appendingPathComponent("support")
        let restored = BuildCoordinator(directory: directory, helper: URL(fileURLWithPath: "/missing"), defaults: fixture.defaults)
        defer { restored.stop() }
        let model = TaskCoordinator(directory: directory, buildCoordinator: restored, defaults: fixture.defaults)
        model.projects = [fixture.project]; model.selectedProjectPath = fixture.project.path
        let integration = MimicIntegration(model: model, defaults: fixture.defaults)
        let replay = try await integration.handle(confirmation(first))
        #expect(replay["previewID"] == first["previewID"] && replay["status"] == .string("succeeded"))
        #expect(!(replay["removed"].array ?? []).isEmpty)
        await #expect(throws: BuildError.duplicate) { try await integration.handle(confirmation(second)) }
    }
    @Test func incompatibleSchemaCannotAdmitAndCatalogueRetryPreservesOperation() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let blocked = try await fixture.integration.handle(.init(method: "start_test_catalogue", parameters: [:], helperIdentity: .init(version: "old", build: "1", toolSchemaRevision: 1)))
        #expect(blocked["code"] == .string("incompatibleToolSchema") && fixture.builds.records.isEmpty)
        let id = try await fixture.runCatalogue()
        try Data("new code".utf8).write(to: fixture.checkout.appendingPathComponent("Source.swift"))
        let again = try await fixture.integration.handle(.init(method: "start_test_catalogue", parameters: ["context": MimicIntegration.context(fixture.project), "parameters": try fixture.payload(), "requestID": .string(id.uuidString)]))
        #expect(again["id"] == .string(id.uuidString) && fixture.builds.records.count == 1)
    }
    @Test func exactRevisionReusesDerivedDataAndExecutionChangesRemainHistorical() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let catalogue = try await fixture.runCatalogue(), selection = try await fixture.selection(catalogue), id = UUID()
        _ = try await fixture.integration.handle(.init(method: "run_verified_tests", parameters: ["context": MimicIntegration.context(fixture.project), "selectionID": .string(selection), "requestID": .string(id.uuidString)]))
        let record = try #require(fixture.builds.activity(id)); #expect(record.preparedDerivedDataPath != nil)
        #expect(record.preparedDerivedDataPath == fixture.builds.activity(catalogue)?.compilationDerivedDataPath)
        #expect(record.compilationDerivedDataPath == record.preparedDerivedDataPath)
        try Data().write(to: fixture.root.appendingPathComponent("editDuringRun"))
        fixture.builds.start(record); try await fixture.wait(id)
        let finished = try #require(fixture.builds.activity(id))
        #expect(finished.processOutcome == "succeeded")
        #expect(finished.status == .failed && finished.errorCode == "testsUnverified")
        #expect(finished.sourceProvenance?.stability == "changed")
        let reload = BuildCoordinator(directory: fixture.root.appendingPathComponent("support"), helper: URL(fileURLWithPath: "/missing"), defaults: fixture.defaults)
        #expect(reload.activity(id)?.sourceProvenance?.stability == "changed"); reload.stop()
    }
    @Test func changedOrLeasedArtifactsCannotBeDeleted() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let catalogue = try await fixture.runCatalogue()
        let keep = fixture.builds.artifactRoot.appendingPathComponent(catalogue.uuidString + ".log")
        try Data("keep when another artifact changes".utf8).write(to: keep)
        fixture.builds.artifactLeases.insert(catalogue)
        await #expect(throws: BuildError.self) { try await fixture.integration.handle(.init(method: "preview_artifact_cleanup", parameters: ["activityID": .string(catalogue.uuidString)])) }
        fixture.builds.artifactLeases.remove(catalogue)
        let preview = try await fixture.integration.handle(.init(method: "preview_artifact_cleanup", parameters: ["activityID": .string(catalogue.uuidString)]))
        let id = UUID()
        _ = try await fixture.integration.handle(.init(method: "cleanup_activity_artifacts", parameters: ["previewID": preview["previewID"], "requestID": .string(id.uuidString)]))
        let artifact = fixture.builds.artifactRoot.appendingPathComponent(catalogue.uuidString + ".tests.json")
        try Data("changed after admission".utf8).write(to: artifact)
        fixture.builds.start(try #require(fixture.builds.activity(id))); try await fixture.wait(id)
        #expect(fixture.builds.activity(id)?.status == .failed && FileManager.default.fileExists(atPath: artifact.path))
        #expect(FileManager.default.fileExists(atPath: keep.path))
    }
    @Test func parallelPreparationReadsSharePendingCheckAndRefreshAfterIt() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let other = try Fixture(); defer { other.cleanup() }
        var profile = try Profile11Fixture.snapshot(directory: fixture.root).profile
        let action = try #require(profile.actions.first { $0.presentation == .preparation })
        let requirement = PreparationRequirement(actionID: action.id, platforms: [.ios], parameters: [:], inputs: ["Source.swift"], required: true)
        profile.preparation = requirement
        let revision = "shared-preparation"
        fixture.model.activeProfile = .init(profile: profile, revision: revision, directory: fixture.root.path)
        try Data("input unique to the other checkout".utf8).write(to: other.checkout.appendingPathComponent("Source.swift"))
        var receipt = PreparationReceipt(activityID: UUID(), checkout: other.project.path, platform: .ios, profileID: profile.id, profileRevision: revision, developer: "/fixture/Developer", parameters: [:], inputDigest: try requirement.inputDigest(path: other.project.path), completedAt: .now)
        receipt.toolchainIdentity = "fixture"
        receipt.completedStages = []
        fixture.model.preparationReceipts[other.project.path + "|ios"] = receipt
        var calls = 0
        var gate: CheckedContinuation<String?, Never>?
        fixture.model.identifyPreparationToolchain = { _ in
            calls += 1
            if calls == 1 { return await withCheckedContinuation { gate = $0 } }
            return "fixture"
        }
        let first = Task { await fixture.model.preparationState(project: fixture.project, platform: .ios) }
        let deadline = ContinuousClock.now + .seconds(5)
        while gate == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let paused = try #require(gate)
        var entered = 0
        let waiters = (0..<11).map { _ in Task {
            entered += 1
            return await fixture.model.preparationState(project: fixture.project, platform: .ios)
        } }
        let otherRead = Task {
            entered += 1
            return await fixture.model.preparationState(project: other.project, platform: .ios)
        }
        do {
            defer { paused.resume(returning: "fixture") }
            while entered < waiters.count + 1, ContinuousClock.now < deadline { await Task.yield() }
            #expect(entered == waiters.count + 1)
            var differentXcode = other.project
            differentXcode.developerDirectory = "/fixture/OtherDeveloper"
            #expect(await fixture.model.preparationState(project: differentXcode, platform: .ios)["status"] == .string("stale"))
            #expect(calls == 2)
        }
        #expect(await first.value["status"] == .string("missing"))
        for waiter in waiters { #expect(await waiter.value["status"] == .string("missing")) }
        #expect(await otherRead.value["status"] == .string("current"))
        #expect(calls == 2)
        _ = await fixture.model.preparationState(project: fixture.project, platform: .ios)
        #expect(calls == 3)
    }

    @Test(arguments: [false, true])
    func preparationReadSeesReceiptPublishedWhileToolchainIsLoading(replace: Bool) async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let session = UUID().uuidString
        var profile = try Profile11Fixture.snapshot(directory: fixture.root).profile
        let action = try #require(profile.actions.first { $0.presentation == .preparation })
        let requirement = PreparationRequirement(actionID: action.id, platforms: [.ios], parameters: [:], inputs: ["Source.swift"], required: true)
        profile.preparation = requirement
        let revision = "preparation-publication"
        fixture.model.activeProfile = .init(profile: profile, revision: revision, directory: fixture.root.path)
        _ = try await fixture.integration.handle(.init(method: "bind_project", parameters: ["checkout": .string(fixture.project.path)], clientSessionID: session))

        func publish() throws -> UUID {
            let id = UUID()
            var receipt = PreparationReceipt(activityID: id, checkout: fixture.project.path, platform: .ios, profileID: profile.id, profileRevision: revision, developer: "/fixture/Developer", parameters: [:], inputDigest: try requirement.inputDigest(path: fixture.project.path), completedAt: .now)
            receipt.toolchainIdentity = "fixture"
            receipt.completedStages = []
            fixture.model.preparationReceipts[fixture.project.path + "|ios"] = receipt
            return id
        }

        if replace { _ = try publish() }
        var gate: CheckedContinuation<String?, Never>?
        fixture.model.identifyPreparationToolchain = { _ in await withCheckedContinuation { gate = $0 } }
        let request = MimicBridgeRequest(method: "get_preparation_state", parameters: ["platform": .string("ios")], clientSessionID: session)
        let inFlight = Task { try await fixture.integration.handle(request) }
        let deadline = ContinuousClock.now + .seconds(5)
        while gate == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let paused = try #require(gate)
        let published: UUID
        do {
            defer { paused.resume(returning: "fixture") }
            try Data("new preparation input".utf8).write(to: fixture.checkout.appendingPathComponent("Source.swift"))
            published = try publish()
        }
        let answer = try await inFlight.value
        #expect(answer["receipt"]["activityID"] == .string(published.uuidString))
        #expect(answer["status"] == .string("current") && answer["blocking"] == .bool(false) && answer["nextStep"] == .null)
    }

    @Test func receiptsRequireSuccessfulPinnedPreparationAndIsolatePlatforms() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        var profile = try Profile11Fixture.snapshot(directory: fixture.root).profile
        let action = try #require(profile.actions.first { $0.presentation == .preparation })
        profile.preparation = .init(actionID: action.id, platforms: [.ios], parameters: [:], inputs: ["Source.swift"], required: true, stages: [0])
        let snapshot = ProfileSnapshot(profile: profile, revision: "receipt-fixture", directory: fixture.root.path)
        fixture.model.activeProfile = snapshot; fixture.model.identifyPreparationToolchain = { _ in "toolchain-v1" }
        let before = await fixture.model.preparationState(project: fixture.project, platform: .ios)
        #expect(before["status"] == .string("missing") && before["blocking"] == .bool(true))
        var record = TaskRecord(action: .bootstrap, project: fixture.project, options: .init())
        record.profileExecution = ProfileExecution(snapshot: snapshot, actionID: action.id, parameters: [:]); record.selectedDeveloperDirectory = fixture.project.developerDirectory
        await fixture.model.prepareAgentMetadata(record); record.status = .failed; await fixture.model.finishAgentMetadata(record)
        #expect(fixture.model.preparationReceipts.isEmpty)
        await fixture.model.prepareAgentMetadata(record); record.status = .succeeded; record.exitCode = 0; record.completedProfileSteps = action.steps.count; await fixture.model.finishAgentMetadata(record)
        #expect(await fixture.model.preparationState(project: fixture.project, platform: .ios)["status"] == .string("current"))
        #expect(await fixture.model.preparationState(project: fixture.project, platform: .tvos)["blocking"] == .bool(false))
        try Data("input changed".utf8).write(to: fixture.checkout.appendingPathComponent("Source.swift"))
        #expect(await fixture.model.preparationState(project: fixture.project, platform: .ios)["status"] == .string("stale"))
        fixture.model.identifyPreparationToolchain = { _ in nil }
        #expect(await fixture.model.preparationState(project: fixture.project, platform: .ios)["status"] == .string("unknown"))
    }
    @Test func simulatorProtocolPersistsOnlyMetadataAndRestartsAsInterrupted() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let session = UUID(), id = UUID(), activity = UUID()
        let revision = try SourceRevisionReader.capture(path: fixture.project.path)
        let binding = SimulatorBuildBinding(sessionID: session, deviceID: UUID(), activityID: activity, productID: "fixture-product", sourceRevision: revision, project: fixture.project)
        fixture.integration.simulatorChecks[id] = .init(id: id, owner: nil, workflowID: UUID(), binding: binding)
        var operation = SimulatorActivity(id: UUID(), project: fixture.project, developer: "/fixture", deviceID: binding.deviceID, sessionID: session, kind: .action)
        operation.status = .unknown; operation.observedRevision = 7
        fixture.integration.recordSimulatorOperation(operation)
        try fixture.integration.recordSimulatorObservation(session: session, observation: .object(["revision": .number(8), "image": .string(Data([1,2,3]).base64EncodedString()), "hierarchy": .string("PRIVATE-TYPED-TEXT")]))
        let saved = try String(contentsOf: fixture.root.appendingPathComponent("support/Agent/checks.json"), encoding: .utf8)
        #expect(!saved.contains("PRIVATE-TYPED-TEXT") && saved.contains("action:unknown"))
        let restarted = MimicIntegration(model: fixture.model, defaults: fixture.defaults)
        #expect(restarted.simulatorChecks[id]?.status == "interrupted")
        #expect(restarted.simulatorChecks[id]?.events.first?.revision == 7)
    }

    @Test func compactStateOmitsLargeHistoryAndForeignCheckoutButPreservesQueueCount() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        fixture.model.records = (0..<150).map { _ in
            var record = TaskRecord(action: .format, project: fixture.project); record.status = .succeeded; return record
        }
        var foreign = TaskRecord(action: .format, project: .init(path: "/private/tmp/FOREIGN-CHECKOUT")); foreign.status = .running
        fixture.model.records.append(foreign)
        let reply = try await fixture.integration.agentState(thread: nil, includeActions: false, helper: .current)
        let bytes = try JSONEncoder().encode(reply)
        #expect(bytes.count < 8192 && reply["active"].array?.isEmpty == true && reply["queue"]["tasks"] == .number(1))
        #expect(!String(decoding: bytes, as: UTF8.self).contains("FOREIGN-CHECKOUT"))
        fixture.model.records = []
    }

}
