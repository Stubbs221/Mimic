//
//  XcodeRunRecoveryTests.swift
//  MimicAppTests
//
//  Created by Василий Маслов on 29.10.2026.
import Foundation
import AppKit
import SwiftUI
import Testing
import MimicCore
@testable import Mimic

@Suite(.serialized) @MainActor struct XcodeRunRecoveryTests {
    @Test func missingToolbarDoesNotConvertAnUnknownRunToIdle() {
        #expect(XcodeBuildConnection.recoveryAfterIdleCheck(toolbar: nil).state == .unavailable)
        #expect(XcodeBuildConnection.recoveryAfterIdleCheck(toolbar: .init(operation: nil, fraction: nil)).state == .unavailable)
        #expect(XcodeBuildConnection.recoveryAfterIdleCheck(toolbar: .init(operation: nil, fraction: 0.8)).state == .busy)
        #expect(XcodeBuildConnection.recoveryAfterIdleCheck(toolbar: .init(operation: nil, fraction: 1)).state == .idle)
    }
    private func fixture() throws -> (BuildCoordinator, BuildActivity, URL, UserDefaults, String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MimicRunRecovery-" + UUID().uuidString)
        let suite = "MimicRunRecovery-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        var parameters = BuildParameters(backend: .xcodeMCP, scheme: "Fixture", destinationID: UUID().uuidString)
        parameters.intent = .run
        var record = BuildActivity(project: .init(path: root.path, branch: "fixture", commit: "one"), parameters: parameters, source: "fixture")
        record.status = .unknown; record.selectedDeveloperDirectory = "/fixture/Xcode.app/Contents/Developer"
        record.startedAt = Date(); record.finishedAt = Date()
        try BuildHistoryStore(directory: root).save([record])
        return (BuildCoordinator(directory: root, helper: URL(fileURLWithPath: "/missing"), defaults: defaults), record, root, defaults, suite)
    }
    @Test(arguments: ["original-process", "reused-pid", "lookup-failed", "old-history"])
    func recoveredRunDistinguishesProcessLifetimeFromItsPID(_ scenario: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MimicRecoveredPID-" + UUID().uuidString)
        let suite = root.lastPathComponent
        let defaults = try #require(UserDefaults(suiteName: suite))
        var parameters = BuildParameters(backend: .xcodeMCP, scheme: "Fixture", destinationID: UUID().uuidString)
        parameters.intent = .run
        var record = BuildActivity(project: .init(path: root.path, branch: "fixture", commit: "one"), parameters: parameters, source: "fixture")
        let birth = XcodeRunProcessBirth(seconds: 10, microseconds: 4)
        record.status = .unknown
        record.startedAt = .now
        record.finishedAt = .now
        record.selectedDeveloperDirectory = "/fixture/Xcode.app/Contents/Developer"
        record.debuggerProcessID = 4321
        if scenario != "old-history" { record.debuggerProcessBirth = birth }
        try BuildHistoryStore(directory: root).save([record])
        let reusedBirth = XcodeRunProcessBirth(seconds: 20, microseconds: 4)
        let otherExecutable = "/Library/Developer/CoreSimulator/Devices/" + parameters.destinationID + "/data/Other.app/Other"
        let connection = XcodeBuildConnection(observeProcess: { _ in
            switch scenario {
            case "reused-pid": return .running(reusedBirth, executable: otherExecutable)
            case "lookup-failed": return .unavailable
            default: return .running(birth, executable: nil)
            }
        })
        let builds = BuildCoordinator(directory: root, helper: URL(fileURLWithPath: "/missing"), defaults: defaults, xcode: connection)
        defer { builds.stop(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        #expect(builds.activity(record.id)?.debuggerProcessBirth == record.debuggerProcessBirth)
        builds.inspectXcodeState = { _ in .init(.idle) }
        let observation = try await builds.checkUnknown(record.id)
        let expected: XcodeRecoveryObservation.State
        switch scenario {
        case "original-process": expected = .busy
        case "reused-pid": expected = .idle
        default: expected = .unavailable
        }
        #expect(observation.state == expected)
        #expect(builds.busy == (expected != .idle))
    }

    @Test(arguments: ["dispatch", "request", "legacy"])
    func restartBeforeReceivingRunPIDDoesNotInferExitFromAnIdleWorkspace(_ evidence: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MimicPendingRun-" + UUID().uuidString)
        let suite = root.lastPathComponent
        let defaults = try #require(UserDefaults(suiteName: suite))
        var parameters = BuildParameters(backend: .xcodeMCP, scheme: "Fixture", destinationID: UUID().uuidString)
        parameters.intent = .run
        var record = BuildActivity(project: .init(path: root.path, branch: "fixture", commit: "one"), parameters: parameters, source: "fixture")
        record.status = .running
        record.startedAt = .now
        record.selectedDeveloperDirectory = "/fixture/Xcode.app/Contents/Developer"
        if evidence == "dispatch" { record.xcodeDispatchRecorded = true }
        else if evidence == "request" { record.xcodeRequestID = "previous-session-request" }
        try BuildHistoryStore(directory: root).save([record])
        let builds = BuildCoordinator(directory: root, helper: URL(fileURLWithPath: "/missing"), defaults: defaults)
        defer { builds.stop(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        try #require(builds.activity(record.id)?.status == .unknown)
        builds.inspectXcodeState = { _ in .init(.idle) }
        #expect(try await builds.checkUnknown(record.id).state == .unavailable)
        #expect(builds.busy)
    }

    @Test(arguments: [XcodeRecoveryObservation.State.idle, .busy, .unavailable])
    func checkPreservesOutcomeAndOnlyConfirmedIdleReleasesQueue(_ state: XcodeRecoveryObservation.State) async throws {
        let (builds, record, root, defaults, suite) = try fixture()
        defer { builds.stop(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        var calls = 0
        builds.inspectXcodeState = { observed in
            #expect(observed.id == record.id && observed.selectedDeveloperDirectory == record.selectedDeveloperDirectory)
            calls += 1; return .init(state, message: "Fixture state")
        }
        builds.markResultViewed(record.id)
        #expect(builds.busy)
        let observation = try await builds.checkUnknown(record.id)
        #expect(observation.state == state && calls == 1)
        let current = try #require(builds.activity(record.id))
        #expect(current.status == .unknown)
        #expect((current.queueReleased == true) == (state == .idle))
        if state == .unavailable {
            #expect(throws: BuildError.context) { try builds.releaseUnknown(record.id, confirmed: false) }
            try builds.releaseUnknown(record.id, confirmed: true)
            #expect(!builds.busy)
            #expect(builds.activity(record.id)?.status == .unknown)
        } else if state == .busy {
            #expect(throws: BuildError.context) { try builds.releaseUnknown(record.id, confirmed: true) }
        }
        #expect(calls == 1, "Recovery replayed an operation")
    }
    @Test func concurrentChecksShareOneObservationAndStopDiscardsLateReply() async throws {
        let (builds, record, root, defaults, suite) = try fixture()
        defer { builds.stop(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        var calls = 0
        var reply: CheckedContinuation<XcodeRecoveryObservation, Never>?
        builds.inspectXcodeState = { _ in calls += 1; return await withCheckedContinuation { reply = $0 } }
        let first = Task { try await builds.checkUnknown(record.id) }
        for _ in 0..<100 where reply == nil { await Task.yield() }
        let second = Task { try await builds.checkUnknown(record.id) }
        for _ in 0..<10 { await Task.yield() }
        #expect(calls == 1)
        #expect(builds.presentation(record).xcodeCheckInProgress == true)
        builds.stop()
        try #require(reply).resume(returning: .init(.idle))
        _ = try await first.value; _ = try await second.value
        #expect(builds.activity(record.id)?.queueReleased != true)
        #expect(builds.activity(record.id)?.xcodeRecovery == nil)
    }
    @Test func diagnosticSeparatesLaunchBuildAndDebuggerAndBoundsUntrustedText() throws {
        let raw = #"{"type":"error","data":"Failed to track run action. The run wasn't triggered or the build failed."}"#
        let response = try JSONDecoder().decode(BridgeValue.self, from: Data(raw.utf8))
        let launch = XcodeRunVerification.launchDiagnostic(response, text: raw)
        #expect(launch.category == .launch)
        #expect(launch.message == response["data"].string)
        #expect(throws: BuildError.runUnconfirmed) { try XcodeRunVerification.launchedProcess(response, isError: true) }
        #expect(XcodeRunFailure(step: launch.step, code: .runUnconfirmed, detail: launch.message).summary.hasPrefix("Xcode Run was not confirmed"))
        let errors: BridgeValue = .object(["buildErrors": .array([.object(["classification": .string("error"), "message": .string("Fixture compiler error")])])])
        #expect(XcodeRunVerification.launchDiagnostic(errors, text: "failed").category == .build)
        #expect(XcodeRunFailure(step: "lldb.processStatus", code: .debuggerVerificationFailed, detail: "Missing PID").diagnostic.category == .debugger)
        #expect(XcodeRunFailure(step: "mcp.runProject.transport", code: .xcodeConnection, detail: "Lost").diagnostic.category == .connection)
        let clean = XcodeRunDiagnostic(category: .launch, step: "mcp.runProject", message: "TOKEN=glpat-fixture-secret\n" + String(repeating: "x", count: 2000))
        #expect(clean.message.count <= 480 && !clean.message.contains("glpat-fixture-secret"))
    }
    @Test func oldHistoryAndNewDiagnosticRoundTripWithoutMigration() throws {
        let (builds, record, root, defaults, suite) = try fixture()
        defer { builds.stop(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        var data = try #require(BridgeValue.encode(record).object)
        data["runDiagnostic"] = nil; data["xcodeRecovery"] = nil; data["xcodeCheckInProgress"] = nil
        var decoded = try JSONDecoder().decode(BuildActivity.self, from: JSONEncoder().encode(BridgeValue.object(data)))
        #expect(decoded.runDiagnostic == nil && decoded.xcodeRecovery == nil)
        decoded.runDiagnostic = .init(category: .launch, step: "mcp.runProject", message: "Failed to track run action")
        let restored = try JSONDecoder().decode(BuildActivity.self, from: JSONEncoder().encode(decoded))
        #expect(restored.runDiagnostic == decoded.runDiagnostic)
        #expect(BuildBridge.summary(restored)["runDiagnostic"]["category"].string == "launch")
        #expect(BuildResultReader.read(record: restored, output: Data()).runDiagnostic == restored.runDiagnostic)
    }
    @Test func lifecycleReservationsReachPollingAndNewOwnersHaveNewIdentities() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MimicLifecycle-" + UUID().uuidString)
        let suite = "MimicLifecycle-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let model = TaskCoordinator(directory: root, defaults: defaults)
        defer { model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let bridge = MimicIntegration(model: model, defaults: defaults)
        func poll(_ token: String = "") async throws -> BridgeValue {
            try await bridge.handle(.init(method: "panel_poll_state", parameters: ["afterRevision": .string(token)], threadID: "lifecycle-fixture"))
        }
        let first = try await poll(), token = try #require(first["revision"].string)
        #expect(first["state"]["lifecycle"]["updateReserved"] == .bool(false))
        #expect(try await poll(token)["changed"] == .bool(false))
        let owner = UUID()
        #expect(model.reserveUpdate(owner: owner))
        let reserved = try await poll(token)
        #expect(reserved["changed"] == .bool(true))
        #expect(reserved["state"]["lifecycle"]["updateReserved"] == .bool(true))
        #expect(try await bridge.handle(.init(method: "get_state"))["lifecycle"] == model.lifecycleMetadata)
        model.releaseUpdate(owner: owner)
        #expect(try await poll(try #require(reserved["revision"].string))["state"]["lifecycle"]["updateReserved"] == .bool(false))
        let restarted = TaskCoordinator(directory: root.appendingPathComponent("restarted"), defaults: defaults)
        defer { restarted.stopAndExit() }
        #expect(restarted.instanceID != model.instanceID)
    }
    @Test func panelRecoveryRequiresTheExactContextAndExplicitConfirmation() async throws {
        let (builds, record, root, defaults, suite) = try fixture()
        let model = TaskCoordinator(directory: root.appendingPathComponent("model"), buildCoordinator: builds, defaults: defaults)
        defer { model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        model.projects = [record.project]; model.selectedProjectPath = record.project.path
        let bridge = MimicIntegration(model: model, defaults: defaults), owner = "mcp-session:" + UUID().uuidString
        bridge.clientCheckouts[owner] = record.project.path
        builds.inspectXcodeState = { _ in .init(.unavailable, message: "Fixture permission denied") }
        func request(_ operation: String, confirmed: Bool = false, context: BridgeValue? = nil) -> MimicBridgeRequest {
            .init(method: "panel_build_control", parameters: ["context": context ?? MimicIntegration.context(record.project), "operation": .string(operation),
                  "parameters": confirmed ? .object(["confirmed": .bool(true)]) : .object([:]), "requestID": .string(""), "activityID": .string(record.id.uuidString), "productID": .string("")], threadID: owner)
        }
        await #expect(throws: (any Error).self) { _ = try await bridge.handle(request("checkUnknown", context: .null)) }
        let checked = try await bridge.handle(request("checkUnknown"))
        #expect(checked["xcodeRecovery"]["state"] == .string("unavailable"))
        _ = try await bridge.handle(request("viewed"))
        #expect(builds.busy)
        await #expect(throws: (any Error).self) { _ = try await bridge.handle(request("releaseUnknown")) }
        let released = try await bridge.handle(request("releaseUnknown", confirmed: true))
        #expect(released["queueReleased"] == .bool(true) && released["status"] == .string("unknown"))
    }
    @Test func sameNamedCheckoutsKeepTheirOwnHistoryAndDesktopSelectionDuringRecovery() async throws {
        let (builds, record, root, defaults, suite) = try fixture()
        let a = ProjectContext(path: root.appendingPathComponent("task/ivi-ios").path, branch: "feature/task", commit: "one")
        let b = ProjectContext(path: root.appendingPathComponent("main/ivi-ios").path, branch: "feature/main", commit: "two")
        var first = BuildActivity(project: a, parameters: record.parameters, source: "Codex")
        first.status = .unknown; first.selectedDeveloperDirectory = record.selectedDeveloperDirectory
        var second = BuildActivity(project: b, parameters: record.parameters, source: "Mimic")
        second.status = .unknown; second.selectedDeveloperDirectory = record.selectedDeveloperDirectory; second.queueReleased = true
        builds.stop()
        try BuildHistoryStore(directory: root).save([first, second])
        let scoped = BuildCoordinator(directory: root, helper: URL(fileURLWithPath: "/missing"), defaults: defaults)
        let model = TaskCoordinator(directory: root.appendingPathComponent("model"), buildCoordinator: scoped, defaults: defaults)
        defer { model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        model.projects = [a, b]; model.selectedProjectPath = b.path
        let bridge = MimicIntegration(model: model, defaults: defaults), owner = "mcp-session:" + UUID().uuidString
        bridge.clientCheckouts[owner] = a.path
        scoped.inspectXcodeState = { observed in
            #expect(observed.project == a)
            return .init(.busy)
        }
        func request(_ id: UUID) -> MimicBridgeRequest { .init(method: "get_build_activity", parameters: ["activityID": .string(id.uuidString)], threadID: owner) }
        let read = try await bridge.handle(request(first.id))
        #expect(read["context"]["checkoutId"] == .string(a.path))
        await #expect(throws: (any Error).self) { _ = try await bridge.handle(request(second.id)) }
        _ = try await scoped.checkUnknown(first.id)
        #expect(scoped.activity(second.id)?.xcodeRecovery == nil)
        #expect(model.selectedProjectPath == b.path && bridge.project(owner) == a)
    }
    @Test func repeatedUpdatePreparationReusesBackupAndCannotStealAnotherOwner() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MimicUpdateRetry-" + UUID().uuidString)
        let suite = "MimicUpdateRetry-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let model = TaskCoordinator(directory: root, defaults: defaults)
        defer { model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let bridge = MimicIntegration(model: model, defaults: defaults), owner = UUID(), other = UUID()
        bridge.developmentExit = { }
        var backups = 0
        bridge.prepareUpdateBackup = { backups += 1; await Task.yield() }
        let first = Task { try await bridge.prepareUpdate(owner: owner) }
        let second = Task { try await bridge.prepareUpdate(owner: owner) }
        let firstResult = try await first.value, secondResult = try await second.value
        #expect(firstResult && secondResult)
        #expect(backups == 1)
        #expect(try await bridge.prepareUpdate(owner: owner))
        #expect(try await !bridge.prepareUpdate(owner: other))
        #expect(backups == 1 && model.updateOwner == owner)
        bridge.releaseUpdate(owner: owner)
        #expect(!model.updateReserved)
        #expect(try await bridge.prepareUpdate(owner: other))
        #expect(backups == 2)
        bridge.releaseUpdate(owner: other)
    }
    @Test(arguments: [false, true]) func unknownRecoveryFitsMiniAndFullInBothThemes(full: Bool) async throws {
        let (builds, original, root, defaults, suite) = try fixture()
        defer { builds.stop(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        var record = original
        record.errorCode = "runUnconfirmed"
        record.runDiagnostic = .init(category: .launch, step: "mcp.runProject", message: "Failed to track run action. " + String(repeating: "ДлиннаяСтрока🙂", count: 35))
        builds.inspectXcodeState = { _ in .init(.unavailable, message: "Fixture: no permission to inspect Xcode") }
        _ = try await builds.checkUnknown(record.id)
        record.xcodeRecovery = builds.activity(record.id)?.xcodeRecovery
        let output = URL(fileURLWithPath: "/private/tmp/MimicRunRecoveryRenders")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let width: CGFloat = full ? 640 : 304
        for dark in [false, true] {
            let host = NSHostingView(rootView: BuildInlineStatus(builds: builds, record: record, compact: true, full: full)
                .environment(\.mimicPanelAppearance, .tileGrid).environment(\.colorScheme, dark ? .dark : .light)
                .padding(16).frame(width: width).background(dark ? Color(red: 0.13, green: 0.13, blue: 0.15) : Color(red: 0.99, green: 0.98, blue: 0.96)))
            let height = host.fittingSize.height
            #expect(height > 150 && height < 850)
            let window = NSWindow(contentRect: .init(x: -10000, y: -10000, width: width, height: height), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host
            host.frame = .init(x: 0, y: 0, width: width, height: height); host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds)); host.cacheDisplay(in: host.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent("\(full ? "full" : "mini")-\(dark ? "dark" : "light").png"))
            #expect(host.fittingSize.width <= width + 1)
            window.contentView = nil; window.close()
        }
    }
}
