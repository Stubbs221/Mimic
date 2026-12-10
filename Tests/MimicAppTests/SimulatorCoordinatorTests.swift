//
//  SimulatorCoordinatorTests.swift
//  MimicAppTests
//
//  Created by Василий Маслов on 05.10.2026.
import Foundation
import Combine
import Testing
import MimicCore
import os
@testable import AppleSimulatorMCP
@testable import Mimic

@MainActor private final class SimulatorDriverFixture: SimulatorNativeDriver {
    let device: UUID
    var calls: [String] = []
    var descriptor: AppleSimulatorDescriptor?
    var revision: UInt64 = 0
    var failAction = false
    var actionObservationUnavailable = false
    var failStart = false
    var failClose = false
    var pauseClose = false
    var closeContinuation: CheckedContinuation<Void, Never>?
    var captureFailure: AppleSimulatorError?
    var authorizedWorkspaces: [URL] = []
    var onAuthorize: (() -> Void)?
    var pauseCapture = false
    var captureContinuation: CheckedContinuation<Void, Never>?
    var failureStep: SimulatorConnectionDiagnostic.Step?
    var authorizationFailure = SimulatorConnectionDiagnostic.Category.authorization
    var pausedHandshake: SimulatorConnectionDiagnostic.Step?
    private(set) var handshakeContinuation: CheckedContinuation<Void, any Error>?
    init(device: UUID) { self.device = device }
    func connect(developerDirectory: String) async throws {
        calls.append("connect")
        try await pauseHandshakeIfNeeded(.connect)
        if failureStep == .connect { throw SimulatorConnectionDiagnostic(step: .connect, category: .unsupported) }
    }
    func authorize(workspace: URL) async throws {
        calls.append("authorize"); authorizedWorkspaces.append(workspace); onAuthorize?()
        try await pauseHandshakeIfNeeded(.authorize)
        if failureStep == .authorize { throw SimulatorConnectionDiagnostic(step: .authorize, category: authorizationFailure) }
    }
    func startSession(deviceID: UUID, workspace: URL?) async throws -> AppleSimulatorDescriptor {
        calls.append("start")
        try await pauseHandshakeIfNeeded(.startSession)
        if failureStep == .startSession { throw SimulatorConnectionDiagnostic(step: .startSession, category: .invalidResponse) }
        if failStart { throw AppleSimulatorError.connectionLost }
        let device = deviceID
        let session = AppleSimulatorSession { _, _ in .object(["deviceUUID": .string(device.uuidString), "deviceIsSimulator": .bool(true), "interactionSessionKey": .string("fixture-secret")]) }
        let descriptor = try await session.start(deviceID: deviceID, workspace: workspace); self.descriptor = descriptor; return descriptor
    }
    func capture(_ id: UUID) async throws -> SimulatorFrame {
        calls.append("capture")
        if failureStep == .capture { throw SimulatorConnectionDiagnostic(step: .capture, category: .transport) }
        if pauseCapture { await withCheckedContinuation { captureContinuation = $0 } }
        if let captureFailure { throw captureFailure }
        revision += 1; return frame(id)
    }
    func perform(_ id: UUID, action: AppleSimulatorAction, revision: UInt64) async throws -> SimulatorFrame {
        calls.append("perform")
        if failAction { throw AppleSimulatorError.connectionLost }
        self.revision += 1
        if actionObservationUnavailable { throw AppleSimulatorError.observationUnavailable }
        return frame(id)
    }
    func install(_ id: UUID) async throws { calls.append("install") }
    func close(_ id: UUID) async throws {
        calls.append("close")
        if pauseClose { await withCheckedContinuation { closeContinuation = $0 } }
        if failClose { throw AppleSimulatorError.connectionLost }
    }
    func disconnect() async {
        calls.append("disconnect")
        if let pausedHandshake {
            handshakeContinuation?.resume(throwing: SimulatorConnectionDiagnostic(step: pausedHandshake, category: .transport))
            handshakeContinuation = nil
        }
    }
    private func pauseHandshakeIfNeeded(_ step: SimulatorConnectionDiagnostic.Step) async throws {
        if pausedHandshake == step { try await withCheckedThrowingContinuation { handshakeContinuation = $0 } }
    }
    func resumeHandshake() {
        handshakeContinuation?.resume()
        handshakeContinuation = nil
    }
    private func frame(_ id: UUID) -> SimulatorFrame { .init(sessionID: id, revision: revision, width: 402, height: 874, jpeg: Data([1, 2, 3]), hierarchy: "private-fixture-hierarchy", targets: [], applicationState: "Running") }
}
@MainActor private final class SimulatorWorkspacePickerFixture: SimulatorWorkspaceSelecting {
    var visible = false
    var showImmediately = true
    var completion: ((URL?) -> Void)?
    var reveals = 0
    func reveal() { reveals += 1; visible = true }
    func begin(_ completion: @escaping (URL?) -> Void) { visible = showImmediately; self.completion = completion }
    func complete(_ url: URL?) { visible = false; let callback = completion; completion = nil; callback?(url) }
    func cancel() { complete(nil) }
}
private actor SimulatorCatalogueGate {
    var requested = false
    private var continuation: CheckedContinuation<Void, Never>?
    func devices(_ device: UUID) async -> [SimulatorDevice] {
        requested = true
        await withCheckedContinuation { continuation = $0 }
        return [.init(id: device, name: "Fixture", runtime: "iOS 27", state: "Booted")]
    }
    func pauseFirstLookup(_ devices: [SimulatorDevice]) async -> [SimulatorDevice] {
        if !requested {
            requested = true
            await withCheckedContinuation { continuation = $0 }
        }
        return devices
    }
    func release() { continuation?.resume(); continuation = nil }
}
@MainActor struct SimulatorCoordinatorTests {
    @Test(arguments: [SimulatorConnectionDiagnostic.Step.connect, .authorize])
    func quittingCancelsThePendingSimulatorHandshake(_ step: SimulatorConnectionDiagnostic.Step) async throws {
        let (owner, driver, project, path) = fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        driver.pausedHandshake = step
        let record = try await owner.submit(id: UUID(), kind: .start, project: project, device: driver.device)
        owner.start(record)
        let deadline = ContinuousClock.now + .seconds(2)
        while driver.handshakeContinuation == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(driver.handshakeContinuation != nil)

        owner.stop()
        let exitDeadline = ContinuousClock.now + .milliseconds(350)
        while !owner.canExit, ContinuousClock.now < exitDeadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(owner.canExit)
        #expect(driver.calls.contains("disconnect") && !driver.calls.contains("start"))
        if !owner.canExit {
            await driver.disconnect()
            try await completed(owner, record.id)
        }
    }

    @Test func quittingCancelsTheAuthorizationBeforeInstallingIntoASharedSession() async throws {
        let (owner, driver, project, path) = fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let access = path.appendingPathComponent("Access.xcworkspace")
        try FileManager.default.createDirectory(at: access, withIntermediateDirectories: true)
        try owner.rememberAccess(workspace: access, developer: try #require(project.developerDirectory), project: project)
        let viewer = UUID()
        let attached = try await owner.attachViewer(viewer, thread: "fixture", project: project, device: driver.device, request: UUID())
        let start = try #require(attached["activity"]["id"].string.flatMap(UUID.init(uuidString:)))
        owner.start(try #require(owner.activity(start))); try await completed(owner, start)
        let session = try #require(owner.viewerMetadata(thread: "fixture", project: project)["session"]["id"].string.flatMap(UUID.init(uuidString:)))

        driver.pausedHandshake = .authorize
        let install = try await owner.submit(id: UUID(), kind: .install, project: project, device: driver.device, sessionID: session)
        owner.start(install)
        let deadline = ContinuousClock.now + .seconds(2)
        while driver.handshakeContinuation == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(driver.handshakeContinuation != nil)
        owner.stop()
        let exitDeadline = ContinuousClock.now + .milliseconds(350)
        while !owner.canExit, ContinuousClock.now < exitDeadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(owner.canExit)
        #expect(!driver.calls.contains("install"))
        if !owner.canExit {
            await driver.disconnect()
            try await completed(owner, install.id)
        }
    }

    @Test func quittingClosesANewlyConfirmedSessionWithoutWaitingForAPreview() async throws {
        let (owner, driver, project, path) = fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        driver.pausedHandshake = .startSession
        driver.pauseCapture = true
        let start = try await owner.submit(id: UUID(), kind: .start, project: project, device: driver.device)
        owner.start(start)
        let deadline = ContinuousClock.now + .seconds(2)
        while driver.handshakeContinuation == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(driver.handshakeContinuation != nil)

        owner.stop()
        driver.resumeHandshake()
        let exitDeadline = ContinuousClock.now + .milliseconds(350)
        while !owner.canExit, ContinuousClock.now < exitDeadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(owner.canExit)
        #expect(driver.calls.contains("close") && !driver.calls.contains("capture"))
        if !owner.canExit {
            driver.pauseCapture = false
            driver.captureContinuation?.resume(); driver.captureContinuation = nil
            try await completed(owner, start.id)
        }
    }

    @Test func explicitRefreshInvalidatesThePreviouslyObservedRevision() async throws {
        let (owner, driver, project, path) = fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let start = try await owner.submit(id: UUID(), kind: .start, project: project, device: driver.device)
        owner.start(start); try await completed(owner, start.id)
        let sessionID = try #require(owner.descriptor?.id)
        let before = try #require(owner.observation(sessionID: sessionID)["revision"].integer)

        let refresh = try await owner.submit(id: UUID(), kind: .refresh, project: project, device: driver.device, sessionID: sessionID)
        owner.start(refresh); try await completed(owner, refresh.id)
        let after = try #require(owner.observation(sessionID: sessionID)["revision"].integer)
        #expect(after > before)
        #expect(owner.activity(refresh.id)?.resultRevision == UInt64(after))
        await #expect(throws: AppleSimulatorError.arguments) {
            try await owner.submit(id: UUID(), kind: .action, project: project, device: driver.device, sessionID: sessionID, action: .home, revision: UInt64(before))
        }
        let action = try await owner.submit(id: UUID(), kind: .action, project: project, device: driver.device, sessionID: sessionID, action: .home, revision: UInt64(after))
        owner.start(action); try await completed(owner, action.id)
        #expect(owner.activity(action.id)?.status == .succeeded)
        #expect(driver.calls.filter { $0 == "perform" }.count == 1)
    }

    @Test func statePollingRetainsHelperFreshnessInEveryChangedSnapshot() async throws {
        let (owner, _, _, path) = fixture(), suite = "MimicDelivery-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { owner.stop(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: path) }
        let model = TaskCoordinator(directory: path, simulatorCoordinator: owner, defaults: defaults)
        let facade = MimicIntegration(model: model, defaults: defaults)
        let helper = AgentHelperIdentity(version: "older", build: "old", toolSchemaRevision: AgentWorkflow.schemaRevision)
        for _ in 0..<2 {
            let result = try await facade.handle(.init(method: "panel_poll_state", parameters: ["afterRevision": .string("")], threadID: "fixture", helperIdentity: helper))
            #expect(result["changed"] == .bool(true))
            #expect(result["state"]["delivery"]["helperFreshness"] == .string("outdated"))
            #expect(result["state"]["delivery"]["compatibility"] == .string("compatible"))
        }
    }
    @Test(arguments: [SimulatorConnectionDiagnostic.Step.connect, .authorize, .startSession, .capture])
    func connectionFailuresKeepTheirStageWithoutInventingAPermissionPrompt(_ step: SimulatorConnectionDiagnostic.Step) async throws {
        let (owner, driver, project, path) = fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        driver.failureStep = step
        let id = UUID(), request = try await owner.submit(id: id, kind: .start, project: project, device: driver.device)
        owner.start(request); try await completed(owner, id)
        let record = try #require(owner.activity(id))
        #expect(record.connectionDiagnostic?.step == step)
        #expect(record.errorCode == record.connectionDiagnostic?.errorCode)
        #expect(record.status == (step == .connect || step == .authorize ? .failed : .unknown))
        #expect(record.queueReleased && !owner.busy && owner.descriptor == nil)
        let access = owner.accessMetadata(project: project, developer: project.developerDirectory!)
        #expect(access["humanDialog"] == .bool(false) && access["authorizationPending"] == .bool(false))
        #expect(access["workspaceAuthorized"] == .bool(false))
        let before = driver.calls
        let repeated = try await owner.submit(id: id, kind: .start, project: project, device: driver.device)
        owner.start(repeated)
        #expect(driver.calls == before && repeated.connectionDiagnostic == record.connectionDiagnostic)
        let saved = try JSONDecoder().decode([SimulatorActivity].self, from: Data(contentsOf: path.appendingPathComponent("SimulatorActivities.json")))
        #expect(saved.first?.connectionDiagnostic == record.connectionDiagnostic)
    }
    @Test(arguments: [false, true]) func pickerVisibilityCancellationAndSelectionDoNotClaimAppleAccess(visible: Bool) async throws {
        let (owner, driver, project, path) = fixture()
        defer { driver.onAuthorize = nil; owner.stop(); try? FileManager.default.removeItem(at: path) }
        let picker = SimulatorWorkspacePickerFixture(); picker.showImmediately = visible
        owner.makeAccessPicker = { picker }
        let developer = project.developerDirectory!
        #expect(owner.accessMetadata(project: project, developer: developer)["humanDialog"] == .bool(false))
        try await owner.chooseAccess(project: project)
        let pending = owner.accessMetadata(project: project, developer: developer)
        #expect(pending["humanDialog"] == .bool(visible) && pending["authorizationPending"] == .bool(visible))
        picker.complete(nil)
        #expect(owner.accessMetadata(project: project, developer: developer)["authorizationPending"] == .bool(false))
        let workspace = path.appendingPathComponent("Fixture.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try await owner.chooseAccess(project: project); picker.complete(workspace)
        let selected = owner.accessMetadata(project: project, developer: developer)
        #expect(selected["workspaceSelected"] == .bool(true) && selected["workspaceAuthorized"] == .bool(false))
        #expect(driver.calls.isEmpty)
        driver.onAuthorize = {
            let requesting = owner.accessMetadata(project: project, developer: developer)
            #expect(requesting["authorizationState"] == .string("requestingAccess"))
            #expect(requesting["authorizationPending"] == .bool(true) && requesting["humanDialog"] == .bool(false))
        }
        let request = try await owner.submit(id: UUID(), kind: .start, project: project, device: driver.device)
        owner.start(request); try await completed(owner, request.id)
        let ready = owner.accessMetadata(project: project, developer: developer)
        #expect(ready["workspaceAuthorized"] == .bool(true) && ready["sessionReady"] == .bool(true))
    }
    @Test func repeatedPickerRequestRevealsOneDialogAndCancelRejectsLateSelection() async throws {
        let (owner, driver, project, path) = fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let picker = SimulatorWorkspacePickerFixture(); owner.makeAccessPicker = { picker }
        try await owner.chooseAccess(project: project)
        let callback = try #require(picker.completion)
        try await owner.chooseAccess(project: project)
        #expect(picker.reveals == 1 && driver.calls.isEmpty)
        try await owner.cancelAccess(project: project)
        let workspace = path.appendingPathComponent("Late.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        callback(workspace)
        #expect(owner.accessMetadata(project: project, developer: project.developerDirectory!)["workspaceSelected"] == .bool(false))
        #expect(owner.accessMetadata(project: project, developer: project.developerDirectory!)["authorizationPending"] == .bool(false))
    }
    @Test func delayedDeviceSelectionCannotOverwriteANewerPreference() async throws {
        let path = URL(fileURLWithPath: "/private/tmp/MimicDevicePreference-" + UUID().uuidString)
        let first = UUID(), second = UUID(), developer = "/fixture/Developer", gate = SimulatorCatalogueGate()
        let project = ProjectContext(path: path.path, branch: "fixture", commit: "fixture", developerDirectory: developer)
        let devices = [first, second].map { SimulatorDevice(id: $0, name: "Fixture", runtime: "iOS 27", state: "Booted") }
        let owner = SimulatorCoordinator(directory: path, supports: { _ in true }, inspect: { $0 }, catalogue: { _ in
            await gate.pauseFirstLookup(devices)
        })
        owner.currentProject = { project }
        defer { Task { await gate.release() }; owner.stop(); try? FileManager.default.removeItem(at: path) }
        let pending = Task { try await owner.selectViewerDevice(first, project: project) }
        let deadline = ContinuousClock.now + .seconds(2)
        while await !gate.requested, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await gate.requested)
        try await owner.selectViewerDevice(second, project: project)
        await gate.release()

        await #expect(throws: BuildError.context) { try await pending.value }
        #expect(owner.accessMetadata(project: project, developer: developer)["selectedDeviceID"] == .string(second.uuidString))
        #expect(owner.records.isEmpty)
    }

    @Test(arguments: [false, true])
    func devicePreferenceIsSharedBetweenSelectionAndAttachment(selectionStartsFirst: Bool) async throws {
        let path = URL(fileURLWithPath: "/private/tmp/MimicViewerPreferenceOrdering-" + UUID().uuidString)
        let first = UUID(), second = UUID(), developer = "/fixture/Developer", gate = SimulatorCatalogueGate()
        let project = ProjectContext(path: path.path, branch: "fixture", commit: "fixture", developerDirectory: developer)
        let devices = [first, second].map { SimulatorDevice(id: $0, name: "Fixture", runtime: "iOS 27", state: "Booted") }
        let owner = SimulatorCoordinator(directory: path, supports: { _ in true }, makeDriver: { SimulatorDriverFixture(device: UUID()) }, inspect: { $0 }, catalogue: { _ in
            await gate.pauseFirstLookup(devices)
        })
        owner.currentProject = { project }
        defer { Task { await gate.release() }; owner.stop(); try? FileManager.default.removeItem(at: path) }
        let workspace = path.appendingPathComponent("Access.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try owner.rememberAccess(workspace: workspace, developer: developer, project: project)

        let viewer = UUID(), start = UUID()
        let pending = Task {
            if selectionStartsFirst { try await owner.selectViewerDevice(first, project: project) }
            else { _ = try await owner.attachViewer(viewer, thread: "fixture", project: project, device: first, request: start) }
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while await !gate.requested, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await gate.requested)
        if selectionStartsFirst { _ = try await owner.attachViewer(viewer, thread: "fixture", project: project, device: second, request: start) }
        else { try await owner.selectViewerDevice(second, project: project) }
        await gate.release()

        if selectionStartsFirst { await #expect(throws: BuildError.context) { try await pending.value } }
        else { try await pending.value }
        #expect(owner.accessMetadata(project: project, developer: developer)["selectedDeviceID"] == .string(second.uuidString))
        #expect(owner.records.map(\.id) == [start])
    }

    @Test func delayedAttachmentUsesTheLatestWorkspaceSelection() async throws {
        let (owner, driver, project, path) = fixture(), gate = SimulatorCatalogueGate()
        let coordinator = SimulatorCoordinator(directory: path, supports: { _ in true }, makeDriver: { driver }, inspect: { $0 }, catalogue: { _ in
            await gate.devices(driver.device)
        })
        coordinator.currentProject = { project }
        defer { Task { await gate.release() }; coordinator.stop(); owner.stop(); try? FileManager.default.removeItem(at: path) }
        let developer = try #require(project.developerDirectory)
        let original = path.appendingPathComponent("Original.xcworkspace")
        let replacement = path.appendingPathComponent("Replacement.xcworkspace")
        for workspace in [original, replacement] {
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        }
        try coordinator.rememberAccess(workspace: original, developer: developer, project: project)
        let viewer = UUID(), start = UUID()
        let pending = Task { try await coordinator.attachViewer(viewer, thread: "fixture", project: project, device: driver.device, request: start) }
        let deadline = ContinuousClock.now + .seconds(2)
        while await !gate.requested, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await gate.requested)
        try coordinator.rememberAccess(workspace: replacement, developer: developer, project: project)
        await gate.release()
        _ = try await pending.value
        coordinator.start(try #require(coordinator.activity(start))); try await completed(coordinator, start)

        #expect(driver.authorizedWorkspaces.map(\.path) == [replacement.resolvingSymlinksInPath().path])
        #expect(coordinator.accessMetadata(project: project, developer: developer)["workspaceName"] == .string(replacement.lastPathComponent))
    }

    @Test func choosingDevicePersistsWithoutStartingNativeDriver() async throws {
        let (owner, driver, project, path) = fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        try await owner.selectViewerDevice(driver.device, project: project)
        #expect(owner.accessMetadata(project: project, developer: project.developerDirectory!)["selectedDeviceID"] == .string(driver.device.uuidString))
        #expect(driver.calls.isEmpty && owner.records.isEmpty)
    }
    @Test func pickerResultCannotWriteAfterCheckoutChanges() async throws {
        let (owner, _, project, path) = fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let picker = SimulatorWorkspacePickerFixture(); owner.makeAccessPicker = { picker }
        try await owner.chooseAccess(project: project)
        owner.currentProject = { nil }
        let workspace = path.appendingPathComponent("Old.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        picker.complete(workspace)
        #expect(!FileManager.default.fileExists(atPath: path.appendingPathComponent("SimulatorViewers.json").path))
    }
    @Test func changedChatRejectsAttachAfterSuspendedDeviceDiscovery() async throws {
        let (original, driver, project, path) = fixture(), gate = SimulatorCatalogueGate()
        let owner = SimulatorCoordinator(directory: path, supports: { _ in true }, makeDriver: { driver }, inspect: { $0 }, catalogue: { _ in await gate.devices(driver.device) })
        owner.currentProject = { project }
        defer { original.stop(); owner.stop(); try? FileManager.default.removeItem(at: path) }
        let workspace = path.appendingPathComponent("Access.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try owner.rememberAccess(workspace: workspace, developer: project.developerDirectory!, project: project)
        var current = true
        let pending = Task { try await owner.attachViewer(UUID(), thread: "fixture", project: project, device: driver.device, request: UUID(), isCurrent: { current }) }
        while await !gate.requested { try await Task.sleep(for: .milliseconds(1)) }
        current = false; await gate.release()
        do { _ = try await pending.value; Issue.record("A superseded chat attached a viewer") }
        catch { #expect(error is BuildError) }
        #expect(driver.calls.isEmpty && owner.records.isEmpty)
    }
    @Test func checkoutChangedDuringDeviceDiscoveryDoesNotStartTheSession() async throws {
        let (original, driver, project, path) = fixture(), gate = SimulatorCatalogueGate()
        let owner = SimulatorCoordinator(directory: path, supports: { _ in true }, makeDriver: { driver }, inspect: { project in
            var actual = project
            if await gate.requested { actual.branch = "changed" }
            return actual
        }, catalogue: { _ in await gate.devices(driver.device) })
        owner.currentProject = { project }
        defer { original.stop(); owner.stop(); try? FileManager.default.removeItem(at: path) }
        let queued = try await owner.submit(id: UUID(), kind: .start, project: project, device: driver.device)
        owner.start(queued)
        let deadline = ContinuousClock.now + .seconds(2)
        while await !gate.requested, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let discovered = await gate.requested
        await gate.release()
        try #require(discovered)
        try await completed(owner, queued.id)
        #expect(driver.calls.isEmpty)
        #expect(owner.activity(queued.id)?.status == .failed)
    }
    @Test func masksFromDetachedViewerCannotReachItsReplacement() async throws {
        let (owner, driver, project, path) = fixture(deviceTypeIdentifier: "fixture-iPhone")
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let workspace = path.appendingPathComponent("Access.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try owner.rememberAccess(workspace: workspace, developer: try #require(project.developerDirectory), project: project)
        let viewer = UUID()
        let attached = try await owner.attachViewer(viewer, thread: "fixture", project: project, device: driver.device, request: UUID())
        let startID = try #require(attached["activity"]["id"].string.flatMap(UUID.init(uuidString:)))
        owner.start(try #require(owner.activity(startID)))
        try await completed(owner, startID)

        let (started, didStart) = AsyncStream<Void>.makeStream()
        let (finish, finishRendering) = AsyncStream<Void>.makeStream()
        owner.loadViewerMasks = { identifier, _ in
            didStart.yield(())
            for await _ in finish { break }
            return .string(identifier)
        }
        let pending = Task { try await owner.viewerMasks(viewer, thread: "fixture") }
        for await _ in started { break }
        owner.detachViewer(viewer, thread: "fixture")
        let replacement = try await owner.attachViewer(viewer, thread: "fixture", project: project, device: driver.device, request: UUID())
        #expect(replacement["activity"] == .null)
        finishRendering.finish()
        await #expect(throws: AppleSimulatorError.noSession) { try await pending.value }
        #expect(try await owner.viewerMasks(viewer, thread: "fixture") == .string("fixture-iPhone"))
    }
    private func fixture(deviceTypeIdentifier: String? = nil) -> (SimulatorCoordinator, SimulatorDriverFixture, ProjectContext, URL) {
        let path = URL(fileURLWithPath: "/private/tmp/MimicSimulatorTests-" + UUID().uuidString), device = UUID()
        let project = ProjectContext(path: path.path, branch: "fixture", commit: "fixture-sha", developerDirectory: "/fixture/Xcode27/Contents/Developer", appleTarget: AppleTarget(path: "Fixture.xcworkspace"))
        let driver = SimulatorDriverFixture(device: device)
        let owner = SimulatorCoordinator(directory: path, supports: { _ in true }, makeDriver: { driver }, inspect: { $0 }, catalogue: { _ in [.init(id: device, name: "iPhone Fixture", runtime: "iOS 27", state: "Booted", deviceTypeIdentifier: deviceTypeIdentifier)] })
        owner.currentProject = { project }; return (owner, driver, project, path)
    }
    private func completed(_ owner: SimulatorCoordinator, _ id: UUID) async throws {
        for _ in 0..<200 { if owner.records.first(where: { $0.id == id })?.status.isPending == false { return }; try await Task.sleep(for: .milliseconds(5)) }
        Issue.record("Fixture operation did not complete")
    }
    @Test func sharedQueueAdmissionKeepsNativeActionsAndTextPrivate() async throws {
        let (owner, driver, project, path) = fixture(); defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let id = UUID(), record = try await owner.submit(id: id, kind: .start, project: project, device: driver.device)
        #expect(driver.calls.isEmpty); #expect(record.status == .queued)
        owner.start(record); try await completed(owner, id)
        let descriptor = try #require(owner.descriptor), revision = try #require(owner.frame?.revision)
        let actionID = UUID(), action = AppleSimulatorAction.text("PRIVATE-TYPED-FIXTURE")
        let typed = try await owner.submit(id: actionID, kind: .action, project: project, device: driver.device, sessionID: descriptor.id, action: action, revision: revision)
        let duplicate = try await owner.submit(id: actionID, kind: .action, project: project, device: driver.device, sessionID: descriptor.id, action: action, revision: revision)
        #expect(typed.id == duplicate.id); owner.start(typed); try await completed(owner, actionID)
        #expect(driver.calls.filter { $0 == "perform" }.count == 1)
        let saved = try String(contentsOf: path.appendingPathComponent("SimulatorActivities.json"), encoding: .utf8)
        let metadata = String(decoding: try JSONEncoder().encode(owner.metadata), as: UTF8.self)
        for value in ["PRIVATE-TYPED-FIXTURE", "private-fixture-hierarchy", "fixture-secret", "AQID"] { #expect(!saved.contains(value)); #expect(!metadata.contains(value)) }
        #expect(try owner.observation(sessionID: descriptor.id)["hierarchy"].string == "private-fixture-hierarchy")
        let close = try await owner.submit(id: UUID(), kind: .close, project: project, device: driver.device, sessionID: descriptor.id)
        owner.start(close); try await completed(owner, close.id); #expect(owner.descriptor == nil); #expect(driver.calls.suffix(2) == ["close", "disconnect"])
    }
    @Test func failedCloseDisconnectsAndAllowsNewSession() async throws {
        let (owner, driver, project, path) = fixture(); defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let start = try await owner.submit(id: UUID(), kind: .start, project: project, device: driver.device)
        owner.start(start); try await completed(owner, start.id)
        driver.failClose = true
        let close = try await owner.submit(id: UUID(), kind: .close, project: project, device: driver.device, sessionID: try #require(owner.descriptor?.id))
        owner.start(close); try await completed(owner, close.id)
        #expect(owner.activity(close.id)?.status == .failed)
        #expect(owner.activity(close.id)?.errorCode == "connectionLost")
        #expect(!owner.busy && owner.descriptor == nil)
        #expect(driver.calls.suffix(2) == ["close", "disconnect"])
        let next = try await owner.submit(id: UUID(), kind: .start, project: project, device: driver.device)
        owner.start(next); try await completed(owner, next.id)
        #expect(owner.activity(next.id)?.status == .succeeded)
        #expect(driver.calls.filter { $0 == "start" }.count == 2)
    }
    @Test func failedExitCloseDoesNotBlockQueueAfterRestart() async throws {
        let (owner, driver, project, path) = fixture(); defer { try? FileManager.default.removeItem(at: path) }
        let start = try await owner.submit(id: UUID(), kind: .start, project: project, device: driver.device)
        owner.start(start); try await completed(owner, start.id)
        driver.failClose = true; owner.stop()
        for _ in 0..<200 { if owner.canExit { break }; try await Task.sleep(for: .milliseconds(5)) }
        #expect(owner.canExit)
        #expect(owner.records.last?.kind == .close && owner.records.last?.status == .failed)
        #expect(driver.calls.suffix(2) == ["close", "disconnect"])
        let restored = SimulatorCoordinator(directory: path)
        #expect(!restored.busy)
        #expect(restored.records.last?.status == .failed)
    }
    @Test func completedRequestRejectsChangedActionRevisionAndUnverifiableRestart() async throws {
        let (owner, driver, project, path) = fixture(); defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let start = try await owner.submit(id: UUID(), kind: .start, project: project, device: driver.device)
        owner.start(start); try await completed(owner, start.id)
        let descriptor = try #require(owner.descriptor), revision = try #require(owner.frame?.revision), id = UUID()
        let action = AppleSimulatorAction.text("PRIVATE-COMPLETED-TEXT")
        let first = try await owner.submit(id: id, kind: .action, project: project, device: driver.device, sessionID: descriptor.id, action: action, revision: revision)
        owner.start(first); try await completed(owner, id)
        let replay = try await owner.submit(id: id, kind: .action, project: project, device: driver.device, sessionID: descriptor.id, action: action, revision: revision)
        #expect(replay.status == .succeeded)
        for changed in [AppleSimulatorAction.home, .tap(x: 5, y: 5), .text("DIFFERENT-PRIVATE-TEXT")] {
            await #expect(throws: BuildError.duplicate) { try await owner.submit(id: id, kind: .action, project: project, device: driver.device, sessionID: descriptor.id, action: changed, revision: revision) }
        }
        await #expect(throws: BuildError.duplicate) { try await owner.submit(id: id, kind: .action, project: project, device: driver.device, sessionID: descriptor.id, action: action, revision: revision + 1) }
        let restarted = SimulatorCoordinator(directory: path)
        await #expect(throws: BuildError.duplicate) { try await restarted.submit(id: id, kind: .action, project: project, device: driver.device, sessionID: descriptor.id, action: action, revision: revision) }
        #expect(driver.calls.filter { $0 == "perform" }.count == 1)
        let disk = try String(contentsOf: path.appendingPathComponent("SimulatorActivities.json"), encoding: .utf8)
        #expect(!disk.contains("PRIVATE-COMPLETED-TEXT") && !disk.contains("fingerprint"))
        let close = try await owner.submit(id: UUID(), kind: .close, project: project, device: driver.device, sessionID: descriptor.id)
        owner.start(close); try await completed(owner, close.id)
    }

    @Test func lostMutationHoldsQueueSurvivesRestartAndNeverReplays() async throws {
        let (owner, driver, project, path) = fixture(); defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let record = try await owner.submit(id: UUID(), kind: .start, project: project, device: driver.device); owner.start(record); try await completed(owner, record.id)
        let descriptor = try #require(owner.descriptor), revision = try #require(owner.frame?.revision); driver.failAction = true
        let recordID = UUID(), action = try await owner.submit(id: recordID, kind: .action, project: project, device: driver.device, sessionID: descriptor.id, action: .home, revision: revision)
        owner.start(action); try await completed(owner, recordID)
        #expect(owner.records.last?.status == .unknown); #expect(owner.busy); #expect(owner.frame == nil)
        #expect(owner.descriptor == nil && driver.calls.last == "disconnect")
        _ = try await owner.submit(id: recordID, kind: .action, project: project, device: driver.device, sessionID: descriptor.id, action: .home, revision: revision)
        #expect(driver.calls.filter { $0 == "perform" }.count == 1)
        let restarted = SimulatorCoordinator(directory: path)
        #expect(restarted.busy); #expect(restarted.records.last?.status == .unknown)
        driver.failClose = true
        var scheduledAfterRelease = false
        owner.schedule = { scheduledAfterRelease = !owner.busy }
        try await owner.releaseUnknown(recordID)
        owner.schedule = {}
        #expect(scheduledAfterRelease && !owner.busy && owner.descriptor == nil)
        let callsAfterRelease = driver.calls
        try await owner.releaseUnknown(recordID)
        #expect(driver.calls == callsAfterRelease)
        #expect(!driver.calls.contains("close"))
        let restored = SimulatorCoordinator(directory: path)
        #expect(restored.activity(recordID)?.status == .unknown)
        #expect(restored.activity(recordID)?.queueReleased == true)
        #expect(!restored.busy)
    }

    @Test(arguments: [SimulatorActivity.Kind.action, .install])
    func missingObservationAfterAcknowledgementDoesNotBlockBootstrap(kind: SimulatorActivity.Kind) async throws {
        let (owner, driver, project, path) = fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let start = try await owner.submit(id: UUID(), kind: .start, project: project, device: driver.device)
        owner.start(start); try await completed(owner, start.id)
        let session = try #require(owner.descriptor?.id)
        driver.actionObservationUnavailable = true
        driver.captureFailure = .connectionLost
        let record = try await owner.submit(id: UUID(), kind: kind, project: project, device: driver.device, sessionID: session,
                                            action: kind == .action ? .home : nil, revision: kind == .action ? 1 : nil)
        let bootstrap = TaskRecord(action: .bootstrap, project: project)
        owner.start(record); try await completed(owner, record.id)
        #expect(owner.activity(record.id)?.status == .failed)
        #expect(owner.activity(record.id)?.errorCode == "observationUnavailable")
        #expect(owner.descriptor == nil && driver.calls.last == "disconnect")
        #expect(driver.calls.filter { $0 == (kind == .action ? "perform" : "install") }.count == 1)
        let expected = QueuePolicy.Activity.legacy(bootstrap.id)
        #expect(QueuePolicy.nextActivity(in: [bootstrap], builds: [], simulators: owner.records) == expected)
        let restored = SimulatorCoordinator(directory: path)
        #expect(QueuePolicy.nextActivity(in: [bootstrap], builds: [], simulators: restored.records) == expected)
    }

    @Test(arguments: [false, true]) func lostSessionStartReleasesQueueWithoutReplay(failStart: Bool) async throws {
        let (owner, driver, project, path) = fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        driver.failStart = failStart
        if !failStart { driver.captureFailure = .connectionLost }
        let id = UUID(), record = try await owner.submit(id: id, kind: .start, project: project, device: driver.device)
        #expect(owner.hasPendingOperations)
        owner.start(record); try await completed(owner, id)
        #expect(owner.activity(id)?.status == .unknown)
        #expect(owner.activity(id)?.queueReleased == true)
        #expect(!owner.busy && !owner.hasPendingOperations && owner.descriptor == nil)
        #expect(driver.calls.last == "disconnect")
        let replay = try await owner.submit(id: id, kind: .start, project: project, device: driver.device)
        #expect(replay.status == .unknown && replay.queueReleased)
        #expect(driver.calls.filter { $0 == "start" }.count == 1)
        let restarted = SimulatorCoordinator(directory: path)
        #expect(!restarted.hasPendingOperations && restarted.activity(id)?.status == .unknown)
        driver.failStart = false; driver.captureFailure = nil
        let next = try await owner.submit(id: UUID(), kind: .start, project: project, device: driver.device)
        owner.start(next); try await completed(owner, next.id)
        #expect(owner.activity(next.id)?.status == .succeeded)
    }

    @Test func failedExplicitFrameRefreshDisconnectsAndReleasesQueue() async throws {
        let (owner, driver, project, path) = fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let start = try await owner.submit(id: UUID(), kind: .start, project: project, device: driver.device)
        owner.start(start); try await completed(owner, start.id)
        let session = try #require(owner.descriptor?.id)
        driver.captureFailure = .connectionLost
        let refresh = try await owner.submit(id: UUID(), kind: .refresh, project: project, device: driver.device, sessionID: session)
        owner.start(refresh); try await completed(owner, refresh.id)
        #expect(owner.activity(refresh.id)?.status == .unknown && owner.activity(refresh.id)?.queueReleased == true)
        #expect(!owner.hasPendingOperations && owner.descriptor == nil && driver.calls.last == "disconnect")
        let replay = try await owner.submit(id: refresh.id, kind: .refresh, project: project, device: driver.device, sessionID: session)
        #expect(replay.status == .unknown && driver.calls.filter { $0 == "capture" }.count == 2)
    }

    @Test(arguments: [SimulatorActivity.Kind.start, .refresh, .close, .install, .action, .launch, .deeplink],
          [BuildStatus.queued, .preparing, .running, .unknown, .succeeded, .failed, .cancelled, .interrupted])
    func recoveredSimulatorHistoryOnlyRetainsUncertainMutations(kind: SimulatorActivity.Kind, status: BuildStatus) throws {
        let path = URL(fileURLWithPath: "/private/tmp/MimicSimulatorRecovery-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        let project = ProjectContext(path: path.path)
        var record = SimulatorActivity(id: UUID(), project: project, developer: "/fixture/Developer", deviceID: UUID(), sessionID: nil, kind: kind)
        record.status = status
        try JSONEncoder().encode([record]).write(to: path.appendingPathComponent("SimulatorActivities.json"))
        let owner = SimulatorCoordinator(directory: path)
        let uncertain = [.preparing, .running, .unknown].contains(status)
        let mutating = ![SimulatorActivity.Kind.start, .refresh, .close].contains(kind)
        #expect(owner.hasPendingOperations == (uncertain && mutating))
        #expect(owner.activity(record.id)?.status == (status == .queued ? .cancelled : uncertain ? .unknown : status))
    }

    @Test(arguments: [BuildStatus.unknown, .running, .preparing]) func recoveredViewerStartAllowsBranchSwitch(status: BuildStatus) async throws {
        let (initial, driver, fixtureProject, path) = fixture()
        defer { initial.stop(); try? FileManager.default.removeItem(at: path) }
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        for args in [["init", "-b", "fixture"], ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "--allow-empty", "-m", "fixture"], ["branch", "target"]] {
            try #require(EnvironmentInspector.capture("/usr/bin/git", args, directory: path.path).0 == 0)
        }
        let project = try EnvironmentInspector.project(path: path.path, developerDirectory: fixtureProject.developerDirectory)
        let childPath = path.appendingPathComponent("Devices/" + String(repeating: "a", count: 64))
        try FileManager.default.createDirectory(at: childPath, withIntermediateDirectories: true)
        var record = SimulatorActivity(id: UUID(), project: project, developer: project.developerDirectory!, deviceID: driver.device, sessionID: nil, kind: .start)
        record.status = status; record.deviceOnly = true; record.errorCode = "connectionLost"
        let ledger = childPath.appendingPathComponent("SimulatorActivities.json")
        try JSONEncoder().encode([record]).write(to: ledger)
        let owner = SimulatorCoordinator(directory: path)
        defer { owner.stop() }
        #expect(!owner.busy && !owner.hasPendingOperations)
        #expect(owner.activity(record.id)?.status == .unknown && owner.activity(record.id)?.queueReleased == true)
        let persisted = try JSONDecoder().decode([SimulatorActivity].self, from: Data(contentsOf: ledger))
        #expect(persisted.first?.queueReleased == true && persisted.first?.status == .unknown)
        let duplicate = try await owner.submit(id: record.id, kind: .start, project: project, device: driver.device)
        #expect(duplicate.queueReleased && duplicate.status == .unknown && driver.calls.isEmpty)
        let suite = "RecoveredViewer-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = TaskCoordinator(directory: path.appendingPathComponent("model"), simulatorCoordinator: owner, defaults: defaults)
        model.projects = [project]; model.selectedProjectPath = project.path; model.gitSummary = GitSummary(porcelain: "")
        #expect(model.canSwitchBranch && model.branchSwitchBlocker == nil)
        #expect(model.switchBranch("target"))
        let deadline = ContinuousClock.now + .seconds(10)
        while model.branchSwitch.isExecuting && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.branchSwitch.operations.last?.phase == .succeeded)
        #expect(EnvironmentInspector.capture("/usr/bin/git", ["branch", "--show-current"], directory: path.path).1 == "target")
    }
    @Test func tenThousandCompletedRequestsKeepAdmissionReplayAndRecovery() async throws {
        let (initial, driver, project, path) = fixture(); defer { initial.stop(); try? FileManager.default.removeItem(at: path) }
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        let date = Date(timeIntervalSince1970: 0)
        let saved = (0..<10_000).map { index in
            var record = SimulatorActivity(id: UUID(), project: project, developer: project.developerDirectory!, deviceID: driver.device, sessionID: nil, kind: .start, createdAt: date.addingTimeInterval(Double(index)))
            record.status = .succeeded; return record
        }
        let url = path.appendingPathComponent("SimulatorActivities.json")
        try JSONEncoder().encode(saved).write(to: url)
        let owner = SimulatorCoordinator(directory: path, supports: { _ in true }, makeDriver: { driver }, inspect: { $0 }, catalogue: { _ in [.init(id: driver.device, name: "Fixture", runtime: "iOS 27", state: "Booted")] })
        owner.currentProject = { project }
        #expect(owner.records.count == 100 && !owner.busy)
        let old = try #require(saved.first)
        #expect(owner.activity(old.id)?.status == .succeeded)
        let replay = try await owner.submit(id: old.id, kind: .start, project: project, device: driver.device)
        #expect(replay.id == old.id && driver.calls.isEmpty)
        let new = try await owner.submit(id: UUID(), kind: .start, project: project, device: driver.device)
        owner.start(new); try await completed(owner, new.id)
        #expect(driver.calls.filter { $0 == "start" }.count == 1 && owner.records.count == 100)
        let close = try await owner.submit(id: UUID(), kind: .close, project: project, device: driver.device, sessionID: try #require(owner.descriptor?.id))
        owner.start(close); try await completed(owner, close.id)
        let restarted = SimulatorCoordinator(directory: path)
        #expect(restarted.records.count == 100 && !restarted.busy)
        #expect(try await restarted.submit(id: old.id, kind: .start, project: project, device: driver.device).status == .succeeded)
        #expect(try JSONDecoder().decode([SimulatorActivity].self, from: Data(contentsOf: url)).count == 10_002)
    }
    @Test func activeCapacityHasSpecificErrorAndUnknownSurvivesRetention() async throws {
        let (initial, driver, project, path) = fixture(); defer { initial.stop(); try? FileManager.default.removeItem(at: path) }
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        let unknowns = (0..<100).map { _ in
            var record = SimulatorActivity(id: UUID(), project: project, developer: project.developerDirectory!, deviceID: driver.device, sessionID: nil, kind: .install)
            record.status = .unknown; return record
        }
        try JSONEncoder().encode(unknowns).write(to: path.appendingPathComponent("SimulatorActivities.json"))
        let owner = SimulatorCoordinator(directory: path); owner.currentProject = { project }
        await #expect(throws: BuildError.capacity) { try await owner.submit(id: UUID(), kind: .start, project: project, device: driver.device) }
        #expect(owner.busy && owner.records.count == 100)
        try await owner.releaseUnknown(unknowns[0].id)
        #expect(owner.activity(unknowns[0].id)?.queueReleased == true && owner.busy)
        let restarted = SimulatorCoordinator(directory: path)
        #expect(restarted.busy && restarted.records.count == 100)
        #expect(restarted.activity(unknowns[0].id)?.queueReleased == true)
    }
    @Test func malformedReplayStorageCannotBeOverwrittenOrAdmitWork() async throws {
        let (initial, driver, project, path) = fixture(); defer { initial.stop(); try? FileManager.default.removeItem(at: path) }
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        let url = path.appendingPathComponent("SimulatorActivities.json"), data = Data("malformed-fixture".utf8)
        try data.write(to: url)
        let owner = SimulatorCoordinator(directory: path); owner.currentProject = { project }
        await #expect(throws: BuildError.unavailable) { try await owner.submit(id: UUID(), kind: .start, project: project, device: driver.device) }
        owner.stop()
        #expect(try Data(contentsOf: url) == data && driver.calls.isEmpty)
    }

    @Test func privatePanelAliasPerformsOneActionWithoutClosingSession() async throws {
        let (owner, driver, initialProject, path) = fixture()
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        let project = ProjectContext(path: initialProject.path, branch: initialProject.branch, commit: initialProject.commit, developerDirectory: initialProject.developerDirectory, appleTarget: initialProject.appleTarget)
        let suite = "MimicSimulatorAlias-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { owner.stop(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: path) }
        let model = TaskCoordinator(directory: path, simulatorCoordinator: owner, defaults: defaults)
        model.projects = [project]; model.selectedProjectPath = project.path
        let facade = MimicIntegration(model: model, defaults: defaults)
        let context = MimicIntegration.context(project)
        let start = try await facade.handle(.init(method: "start_simulator_session", parameters: ["context": context, "deviceID": .string(driver.device.uuidString), "requestID": .string(UUID().uuidString)]))
        let startID = try #require(start["id"].string.flatMap(UUID.init(uuidString:))); try await completed(owner, startID)
        let descriptor = try #require(owner.descriptor), revision = try #require(owner.frame?.revision)
        let id = UUID()
        let result = try await facade.handle(.init(method: "simulator_ui_action", parameters: ["context": context, "sessionID": .string(descriptor.id.uuidString), "requestID": .string(id.uuidString), "revision": .number(Double(revision)), "action": .object(["type": .string("text"), "text": .string("PRIVATE-ALIAS-TEXT")])]))
        #expect(result["kind"].string == "action"); try await completed(owner, id)
        #expect(driver.calls.filter { $0 == "perform" }.count == 1); #expect(!driver.calls.contains("close")); #expect(owner.descriptor?.id == descriptor.id)
        let metadata = try await facade.handle(.init(method: "get_state"))
        #expect(!String(decoding: try JSONEncoder().encode(metadata), as: UTF8.self).contains("PRIVATE-ALIAS-TEXT"))
    }
    @Test func simulatorBridgeReplaysCompletedCloseAfterTheSessionDisappears() async throws {
        let (owner, driver, project, path) = fixture()
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        let suite = "MimicSimulatorReplay-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { owner.stop(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: path) }
        let model = TaskCoordinator(directory: path, simulatorCoordinator: owner, defaults: defaults)
        model.projects = [project]; model.selectedProjectPath = project.path
        let facade = MimicIntegration(model: model, defaults: defaults)
        let context = MimicIntegration.context(project)
        let start = try await facade.handle(.init(method: "start_simulator_session", parameters: ["context": context, "deviceID": .string(driver.device.uuidString), "requestID": .string(UUID().uuidString)]))
        let startID = try #require(start["id"].string.flatMap(UUID.init(uuidString:)))
        try await completed(owner, startID)
        let session = try #require(owner.descriptor?.id)

        let id = UUID()
        let parameters: [String: BridgeValue] = ["context": context, "sessionID": .string(session.uuidString), "requestID": .string(id.uuidString)]
        _ = try await facade.handle(.init(method: "close_simulator_session", parameters: parameters))
        try await completed(owner, id)
        try #require(owner.descriptor == nil)
        let replay = try await facade.handle(.init(method: "close_simulator_session", parameters: parameters))
        #expect(replay["id"].string == id.uuidString && replay["status"].string == "succeeded")
        #expect(driver.calls.filter { $0 == "close" }.count == 1)

        var different = parameters
        different["sessionID"] = .string(UUID().uuidString)
        await #expect(throws: BuildError.duplicate) { try await facade.handle(.init(method: "close_simulator_session", parameters: different)) }
        different["requestID"] = .string(UUID().uuidString)
        await #expect(throws: BuildError.context) { try await facade.handle(.init(method: "close_simulator_session", parameters: different)) }
    }
    @Test func defaultViewerMetadataSharesOneLookupOffMain() async throws {
        let (owner, _, project, directory) = fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let calls = OSAllocatedUnfairLock(initialState: [Bool]())
        owner.defaultViewerVersionLookup = {
            calls.withLock { $0.append(Thread.isMainThread) }
            return "27.2"
        }
        await owner.prepareViewerMetadata(for: project)
        #expect(calls.withLock { $0 }.isEmpty)
        async let first: Void = owner.prepareViewerMetadata(for: nil)
        async let second: Void = owner.prepareViewerMetadata(for: nil)
        _ = await (first, second)
        await owner.prepareViewerMetadata(for: nil)
        #expect(calls.withLock { $0 } == [false])
        let metadata = owner.viewerMetadata(thread: "unbound", project: nil)
        #expect(metadata["version"] == .string("27.2") && metadata["visible"] == .bool(true))
    }

    @Test func viewerActionBridgeReplaysAPendingRequestWithoutAdmittingAnother() async throws {
        let (owner, driver, project, path) = fixture()
        let suite = "MimicViewerReplay-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { owner.stop(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: path) }
        let workspace = path.appendingPathComponent("Access.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try owner.rememberAccess(workspace: workspace, developer: try #require(project.developerDirectory), project: project)
        let model = TaskCoordinator(directory: path, simulatorCoordinator: owner, defaults: defaults)
        model.projects = [project]; model.selectedProjectPath = project.path
        owner.schedule = { }
        let facade = MimicIntegration(model: model, defaults: defaults), viewer = UUID()
        let attached = try await owner.attachViewer(viewer, thread: "", project: project, device: driver.device, request: UUID())
        let startID = try #require(attached["activity"]["id"].string.flatMap(UUID.init(uuidString:)))
        owner.start(try #require(owner.activity(startID))); try await completed(owner, startID)

        let request = UUID()
        let parameters: [String: BridgeValue] = ["viewerID": .string(viewer.uuidString), "requestID": .string(request.uuidString), "revision": .number(1), "action": .object(["type": .string("home")])]
        let message = MimicBridgeRequest(method: "simulator_ui_viewer_action", parameters: parameters)
        let admitted = try await facade.handle(message)
        #expect(admitted["status"].string == "queued")
        let replay = try await facade.handle(message)
        #expect(replay == admitted)
        var changed = parameters
        changed["action"] = .object(["type": .string("tap"), "x": .number(5), "y": .number(5)])
        await #expect(throws: BuildError.duplicate) { try await facade.handle(.init(method: message.method, parameters: changed)) }
        changed["requestID"] = .string(UUID().uuidString)
        await #expect(throws: AppleSimulatorError.occupied) { try await facade.handle(.init(method: message.method, parameters: changed)) }
        #expect(driver.calls.filter { $0 == "perform" }.isEmpty)
    }

    @Test func checkoutViewerManualActionUsesPinnedOwnerAndRejectsHiddenViewer() async throws {
        let (owner, driver, project, path) = fixture()
        let suite = "MimicViewerAction-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { owner.stop(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: path) }
        let workspace = path.appendingPathComponent("Access.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try owner.rememberAccess(workspace: workspace, developer: project.developerDirectory!, project: project)
        let model = TaskCoordinator(directory: path, simulatorCoordinator: owner, defaults: defaults)
        model.projects = [project]; model.selectedProjectPath = project.path
        let facade = MimicIntegration(model: model, defaults: defaults), viewer = UUID()
        let attached = try await owner.attachViewer(viewer, thread: "", project: project, device: driver.device, request: UUID())
        let startID = try #require(attached["activity"]["id"].string.flatMap(UUID.init(uuidString:)))
        owner.start(try #require(owner.activity(startID))); try await completed(owner, startID)
        let actionID = UUID()
        let parameters: [String: BridgeValue] = ["viewerID": .string(viewer.uuidString), "requestID": .string(actionID.uuidString), "revision": .number(1), "action": .object(["type": .string("home")])]
        let result = try await facade.handle(.init(method: "simulator_ui_viewer_action", parameters: parameters))
        #expect(result["id"].string == actionID.uuidString)
        let action = try #require(owner.activity(actionID)); #expect(action.deviceOnly == true)
        owner.start(action); try await completed(owner, actionID)
        #expect(driver.calls.filter { $0 == "perform" }.count == 1)
        _ = try owner.viewerHeartbeat(viewer, thread: "", visible: false)
        await #expect(throws: AppleSimulatorError.occupied) { try await facade.handle(.init(method: "simulator_ui_viewer_action", parameters: parameters)) }
        #expect(driver.calls.filter { $0 == "perform" }.count == 1)
    }
    @Test func staleRevisionAndChangedCheckoutDoNotReachApple() async throws {
        let (owner, driver, project, path) = fixture(); defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let record = try await owner.submit(id: UUID(), kind: .start, project: project, device: driver.device)
        owner.currentProject = { ProjectContext(path: project.path, branch: "changed") }; owner.start(record); try await completed(owner, record.id)
        #expect(driver.calls.isEmpty); #expect(owner.records.last?.status == .failed)
        owner.currentProject = { project }
        let second = try await owner.submit(id: UUID(), kind: .start, project: project, device: driver.device); owner.start(second); try await completed(owner, second.id)
        let id = try #require(owner.descriptor?.id)
        await #expect(throws: AppleSimulatorError.arguments) { try await owner.submit(id: UUID(), kind: .action, project: project, device: driver.device, sessionID: id, action: .home, revision: 0) }
        #expect(!driver.calls.contains("perform"))
    }

    @Test func sharedViewersKeepIndependentLeasesAndPassiveFramesDoNotInvalidateCommands() async throws {
        let (owner, driver, project, path) = fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let workspace = path.appendingPathComponent("Access.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try owner.rememberAccess(workspace: workspace, developer: project.developerDirectory!, project: project)
        let first = UUID(), second = UUID()
        let attached = try await owner.attachViewer(first, thread: "first", project: project, device: driver.device, request: UUID())
        let activityID = try #require(attached["activity"]["id"].string.flatMap(UUID.init(uuidString:)))
        owner.start(try #require(owner.activity(activityID))); try await completed(owner, activityID)
        let shared = try await owner.attachViewer(second, thread: "second", project: project, device: driver.device, request: UUID())
        #expect(shared["activity"] == .null)
        let initial = owner.viewerMetadata(thread: "first", project: project)
        let sessionID = try #require(initial["session"]["id"].string.flatMap(UUID.init(uuidString:)))
        let revision = try #require(initial["session"]["revision"].integer)
        let frame = try await owner.viewerObservation(first, thread: "first", refresh: true)
        #expect(frame["revision"].integer == revision)
        #expect(driver.calls.filter { $0 == "start" }.count == 1)
        #expect(driver.calls.filter { $0 == "capture" }.count == 2)
        owner.detachViewer(first, thread: "first")
        #expect(owner.viewerMetadata(thread: "second", project: project)["session"]["id"].string == sessionID.uuidString)
        #expect(!driver.calls.contains("close"))
        #expect(throws: AppleSimulatorError.noSession) { try owner.viewerHeartbeat(second, thread: "foreign", visible: false) }
        let action = try await owner.submit(id: UUID(), kind: .action, project: project, device: driver.device, sessionID: sessionID, action: .tap(x: 5, y: 5), revision: UInt64(revision))
        owner.start(action); try await completed(owner, action.id)
        #expect(driver.calls.filter { $0 == "perform" }.count == 1)
        #expect(owner.viewerMetadata(thread: "second", project: project)["session"]["revision"].integer == revision + 1)
    }

    @Test(arguments: [AppleSimulatorError.connectionLost, .noSession, .invalidResponse, nil])
    func failedPassiveCaptureRetiresSessionAndExplicitAttachReconnects(failure: AppleSimulatorError?) async throws {
        let (owner, driver, project, path) = fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let workspace = path.appendingPathComponent("Access.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try owner.rememberAccess(workspace: workspace, developer: project.developerDirectory!, project: project)
        let viewer = UUID()
        let attached = try await owner.attachViewer(viewer, thread: "first", project: project, device: driver.device, request: UUID())
        let activityID = try #require(attached["activity"]["id"].string.flatMap(UUID.init(uuidString:)))
        owner.start(try #require(owner.activity(activityID))); try await completed(owner, activityID)
        let original = try #require(owner.viewerMetadata(thread: "first", project: project)["session"]["id"].string)
        if let failure {
            driver.captureFailure = failure
            await #expect(throws: failure) { try await owner.viewerObservation(viewer, thread: "first", refresh: true) }
        } else {
            driver.failureStep = .capture
            await #expect(throws: SimulatorConnectionDiagnostic(step: .capture, category: .transport)) {
                try await owner.viewerObservation(viewer, thread: "first", refresh: true)
            }
        }
        #expect(owner.viewerMetadata(thread: "first", project: project)["session"] == .null)
        #expect(driver.calls.filter { $0 == "disconnect" }.count == 1)
        #expect(!driver.calls.contains("perform") && !driver.calls.contains("close"))
        driver.captureFailure = nil
        driver.failureStep = nil
        owner.mayAdmit = { false }
        let replay = try await owner.attachViewer(viewer, thread: "first", project: project, device: driver.device, request: activityID)
        #expect(replay["activity"]["id"].string == activityID.uuidString)
        #expect(replay["activity"]["status"].string == "succeeded")
        #expect(driver.calls.filter { $0 == "start" }.count == 1)
        owner.mayAdmit = { true }
        let replacement = try await owner.attachViewer(viewer, thread: "first", project: project, device: driver.device, request: UUID())
        let replacementID = try #require(replacement["activity"]["id"].string.flatMap(UUID.init(uuidString:)))
        owner.start(try #require(owner.activity(replacementID))); try await completed(owner, replacementID)
        let fresh = try await owner.viewerObservation(viewer, thread: "first", refresh: true)
        let replacementSession = try #require(fresh["sessionID"].string)
        #expect(replacementSession != original)
        #expect(driver.calls.filter { $0 == "start" }.count == 2)
    }

    @Test func viewerActionReplayCannotMatchAnotherSessionOnTheSameDevice() async throws {
        let (owner, driver, project, path) = fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let workspace = path.appendingPathComponent("Access.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try owner.rememberAccess(workspace: workspace, developer: try #require(project.developerDirectory), project: project)
        let viewer = UUID()
        let initial = try await owner.attachViewer(viewer, thread: "fixture", project: project, device: driver.device, request: UUID())
        let start = try #require(initial["activity"]["id"].string.flatMap(UUID.init(uuidString:)))
        owner.start(try #require(owner.activity(start))); try await completed(owner, start)
        let session = try #require(owner.viewerMetadata(thread: "fixture", project: project)["session"]["id"].string)
        let request = UUID()
        _ = try owner.viewerAction(viewer, thread: "fixture", request: request, action: .home, revision: 1)
        owner.start(try #require(owner.activity(request))); try await completed(owner, request)
        #expect(owner.activity(request)?.status == .succeeded)

        driver.captureFailure = .connectionLost
        await #expect(throws: AppleSimulatorError.connectionLost) {
            try await owner.viewerObservation(viewer, thread: "fixture", refresh: true)
        }
        driver.captureFailure = nil
        let replacement = try await owner.attachViewer(viewer, thread: "fixture", project: project, device: driver.device, request: UUID())
        let restart = try #require(replacement["activity"]["id"].string.flatMap(UUID.init(uuidString:)))
        owner.start(try #require(owner.activity(restart))); try await completed(owner, restart)
        let current = owner.viewerMetadata(thread: "fixture", project: project)["session"]
        #expect(current["id"].string != session && current["revision"].integer == 1)
        #expect(throws: BuildError.duplicate) {
            try owner.viewerAction(viewer, thread: "fixture", request: request, action: .home, revision: 1)
        }
        #expect(driver.calls.filter { $0 == "perform" }.count == 1)
    }

    @Test(arguments: [false, true])
    func quittingClosesTheAppleSessionWithoutPublishingAnotherFrame(captureAlreadyStarted: Bool) async throws {
        let (owner, driver, project, path) = fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let workspace = path.appendingPathComponent("Access.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try owner.rememberAccess(workspace: workspace, developer: try #require(project.developerDirectory), project: project)
        let viewer = UUID()
        let attached = try await owner.attachViewer(viewer, thread: "fixture", project: project, device: driver.device, request: UUID())
        let start = try #require(attached["activity"]["id"].string.flatMap(UUID.init(uuidString:)))
        owner.start(try #require(owner.activity(start))); try await completed(owner, start)
        defer { driver.captureContinuation?.resume(); driver.captureContinuation = nil }
        let deadline = ContinuousClock.now + .seconds(2)
        if captureAlreadyStarted {
            driver.pauseCapture = true
            let observation = Task { try await owner.viewerObservation(viewer, thread: "fixture", refresh: true) }
            while driver.captureContinuation == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            try #require(driver.captureContinuation != nil)
            owner.stop()
            driver.captureContinuation?.resume(); driver.captureContinuation = nil
            await #expect(throws: AppleSimulatorError.noSession) { try await observation.value }
        } else {
            owner.stop()
            await #expect(throws: AppleSimulatorError.noSession) {
                try await owner.viewerObservation(viewer, thread: "fixture", refresh: true)
            }
        }
        while !owner.canExit, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(owner.canExit)
        #expect(driver.calls.filter { $0 == "capture" }.count == (captureAlreadyStarted ? 2 : 1))
        #expect(driver.calls.suffix(2) == ["close", "disconnect"])
    }

    @Test func passiveFrameCannotReachAReplacedViewerAttachment() async throws {
        let (owner, driver, project, path) = fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let workspace = path.appendingPathComponent("Access.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try owner.rememberAccess(workspace: workspace, developer: project.developerDirectory!, project: project)
        let viewer = UUID()
        let attached = try await owner.attachViewer(viewer, thread: "first", project: project, device: driver.device, request: UUID())
        let activityID = try #require(attached["activity"]["id"].string.flatMap(UUID.init(uuidString:)))
        owner.start(try #require(owner.activity(activityID))); try await completed(owner, activityID)

        driver.pauseCapture = true
        defer { driver.captureContinuation?.resume(); driver.captureContinuation = nil }
        let pending = Task { try await owner.viewerObservation(viewer, thread: "first", refresh: true) }
        let deadline = ContinuousClock.now + .seconds(2)
        while driver.captureContinuation == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(driver.captureContinuation != nil)
        owner.detachViewer(viewer, thread: "first")
        let replacement = try await owner.attachViewer(viewer, thread: "second", project: project, device: driver.device, request: UUID())
        #expect(replacement["activity"] == .null)
        driver.pauseCapture = false
        driver.captureContinuation?.resume(); driver.captureContinuation = nil

        await #expect(throws: AppleSimulatorError.noSession) { try await pending.value }
        let current = try await owner.viewerObservation(viewer, thread: "second", refresh: false)
        #expect(current["sessionID"].string != nil)
        #expect(driver.calls.filter { $0 == "start" }.count == 1)
    }

    @Test func busyPassiveCaptureKeepsHealthySession() async throws {
        let (owner, driver, project, path) = fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let workspace = path.appendingPathComponent("Access.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try owner.rememberAccess(workspace: workspace, developer: project.developerDirectory!, project: project)
        let viewer = UUID()
        let attached = try await owner.attachViewer(viewer, thread: "first", project: project, device: driver.device, request: UUID())
        let activityID = try #require(attached["activity"]["id"].string.flatMap(UUID.init(uuidString:)))
        owner.start(try #require(owner.activity(activityID))); try await completed(owner, activityID)
        let original = owner.viewerMetadata(thread: "first", project: project)["session"]["id"]
        driver.captureFailure = .occupied
        await #expect(throws: AppleSimulatorError.occupied) { try await owner.viewerObservation(viewer, thread: "first", refresh: true) }
        #expect(owner.viewerMetadata(thread: "first", project: project)["session"]["id"] == original)
        #expect(!driver.calls.contains("disconnect"))
    }

    @Test(arguments: [false, true]) func concurrentViewersShareCaptureAndDetachedViewerRejectsLateFrame(panel: Bool) async throws {
        let (owner, driver, fixtureProject, path) = fixture()
        defer { driver.captureContinuation?.resume(); owner.stop(); try? FileManager.default.removeItem(at: path) }
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        for args in [["init", "-b", "fixture"], ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "--allow-empty", "-m", "fixture"], ["branch", "target"]] {
            try #require(EnvironmentInspector.capture("/usr/bin/git", args, directory: path.path).0 == 0)
        }
        let project = try EnvironmentInspector.project(path: path.path, developerDirectory: fixtureProject.developerDirectory, appleTarget: fixtureProject.appleTarget)
        owner.currentProject = { project }
        let workspace = path.appendingPathComponent("Access.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try owner.rememberAccess(workspace: workspace, developer: project.developerDirectory!, project: project)
        let first = UUID(), second = UUID()
        let attached = try await owner.attachViewer(first, thread: "first", project: project, device: driver.device, request: UUID())
        let activityID = try #require(attached["activity"]["id"].string.flatMap(UUID.init(uuidString:)))
        #expect(owner.hasPendingOperations, "Queued simulator operations still reserve the checkout")
        owner.start(try #require(owner.activity(activityID))); try await completed(owner, activityID)
        _ = try await owner.attachViewer(second, thread: "second", project: project, device: driver.device, request: UUID())
        let revision = owner.viewerMetadata(thread: "second", project: project)["session"]["revision"]
        let suite = "BranchCapture-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = TaskCoordinator(directory: path.appendingPathComponent("model"), simulatorCoordinator: owner, defaults: defaults)
        model.projects = [project]; model.selectedProjectPath = project.path; model.gitSummary = GitSummary(porcelain: "")
        model.expandedSection = .branches; model.branchSearch = "target"
        #expect(model.canSwitchBranch, "An idle simulator session does not own the checkout queue")
        var changes = 0
        let subscription = model.objectWillChange.sink { changes += 1 }
        defer { subscription.cancel() }
        driver.pauseCapture = true
        let firstFrame = Task { try await owner.viewerObservation(first, thread: "first", refresh: true) }
        while driver.captureContinuation == nil { await Task.yield() }
        #expect(changes > 0 && owner.hasPending && !owner.hasPendingOperations)
        #expect(model.canSwitchBranch && model.branchSwitchBlocker == nil)
        if panel {
            _ = try model.startBranchSwitch("target", project: project, requestID: UUID(), threadID: "second")
        } else {
            #expect(model.switchBranch("target"))
        }
        let deadline = ContinuousClock.now + .seconds(10)
        while model.branchSwitch.isExecuting && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.branchSwitch.operations.last?.phase == .succeeded)
        #expect(EnvironmentInspector.capture("/usr/bin/git", ["branch", "--show-current"], directory: path.path).1 == "target")
        #expect(owner.busy && driver.captureContinuation != nil, "Git finishes without waiting for the frame")
        let beforeCaptureFinished = changes
        var secondStarted = false
        let secondFrame = Task { secondStarted = true; return try await owner.viewerObservation(second, thread: "second", refresh: true) }
        while !secondStarted { await Task.yield() }
        #expect(driver.calls.filter { $0 == "capture" }.count == 2)
        owner.detachViewer(first, thread: "first")
        driver.pauseCapture = false; driver.captureContinuation?.resume(); driver.captureContinuation = nil
        await #expect(throws: AppleSimulatorError.noSession) { try await firstFrame.value }
        let frame = try await secondFrame.value
        #expect(frame["revision"] == revision)
        #expect(driver.calls.filter { $0 == "capture" }.count == 2)
        #expect(!driver.calls.contains("close"))
        #expect(!owner.busy)
        #expect(changes > beforeCaptureFinished && model.canSwitchBranch)
    }

    @Test(arguments: [false, true])
    func viewerRequestCannotBeAdmittedByTwoDevices(openingSession: Bool) async throws {
        let path = URL(fileURLWithPath: "/private/tmp/MimicMultiSimulatorTests-" + UUID().uuidString)
        let first = UUID(), second = UUID()
        let project = ProjectContext(path: path.path, branch: "fixture", commit: "fixture", developerDirectory: "/fixture/Developer")
        let owner = SimulatorCoordinator(directory: path, supports: { _ in true }, makeDriver: { SimulatorDriverFixture(device: UUID()) }, inspect: { $0 }, catalogue: { _ in
            [first, second].map { .init(id: $0, name: "Fixture", runtime: "iOS 27", state: "Booted") }
        })
        owner.currentProject = { project }
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let workspace = path.appendingPathComponent("Access.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try owner.rememberAccess(workspace: workspace, developer: try #require(project.developerDirectory), project: project)
        let firstViewer = UUID(), secondViewer = UUID()
        let request = UUID()
        if openingSession {
            _ = try await owner.attachViewer(firstViewer, thread: "fixture", project: project, device: first, request: request)
            await #expect(throws: BuildError.duplicate) {
                try await owner.attachViewer(secondViewer, thread: "fixture", project: project, device: second, request: request)
            }
            #expect(owner.records.filter { $0.id == request }.count == 1)
            return
        }
        for (device, viewer) in [(first, firstViewer), (second, secondViewer)] {
            let attached = try await owner.attachViewer(viewer, thread: "fixture", project: project, device: device, request: UUID())
            let start = try #require(attached["activity"]["id"].string.flatMap(UUID.init(uuidString:)))
            owner.start(try #require(owner.activity(start))); try await completed(owner, start)
        }

        _ = try owner.viewerAction(firstViewer, thread: "fixture", request: request, action: .home, revision: 1)
        #expect(throws: BuildError.duplicate) {
            try owner.viewerAction(secondViewer, thread: "fixture", request: request, action: .home, revision: 1)
        }
        #expect(owner.records.filter { $0.id == request }.count == 1)
    }

    @Test(arguments: [false, true])
    func viewerSelectionSurvivesAnUnadmittedOrReplayedDeviceSwitch(replayAfterSwitch: Bool) async throws {
        let path = URL(fileURLWithPath: "/private/tmp/MimicViewerSelection-" + UUID().uuidString)
        let first = UUID(), second = UUID(), developer = "/fixture/Developer"
        let project = ProjectContext(path: path.path, branch: "fixture", commit: "fixture", developerDirectory: developer)
        let owner = SimulatorCoordinator(directory: path, supports: { _ in true }, makeDriver: { SimulatorDriverFixture(device: UUID()) }, inspect: { $0 }, catalogue: { _ in
            [first, second].map { .init(id: $0, name: "Fixture", runtime: "iOS 27", state: "Booted") }
        })
        owner.currentProject = { project }
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let workspace = path.appendingPathComponent("Access.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try owner.rememberAccess(workspace: workspace, developer: developer, project: project)
        let viewer = UUID()
        let attached = try await owner.attachViewer(viewer, thread: "fixture", project: project, device: first, request: UUID())
        let start = try #require(attached["activity"]["id"].string.flatMap(UUID.init(uuidString:)))
        owner.start(try #require(owner.activity(start))); try await completed(owner, start)
        let session = try #require(owner.viewerMetadata(thread: "fixture", project: project)["session"]["id"].string)

        if replayAfterSwitch {
            let switched = try await owner.attachViewer(viewer, thread: "fixture", project: project, device: second, request: UUID())
            let next = try #require(switched["activity"]["id"].string.flatMap(UUID.init(uuidString:)))
            owner.start(try #require(owner.activity(next))); try await completed(owner, next)
            let current = try #require(owner.viewerMetadata(thread: "fixture", project: project)["session"]["id"].string)
            try #require(session != current)
            let replay = try await owner.attachViewer(viewer, thread: "fixture", project: project, device: first, request: start)
            #expect(replay["activity"]["id"].string == start.uuidString)
            #expect(replay["state"]["session"]["id"].string == current)
            #expect(owner.accessMetadata(project: project, developer: developer)["selectedDeviceID"] == .string(second.uuidString))
            #expect(owner.records.count == 2)
            return
        }

        owner.mayAdmit = { false }
        await #expect(throws: AppleSimulatorError.unsupported) {
            try await owner.attachViewer(viewer, thread: "fixture", project: project, device: second, request: UUID())
        }
        #expect(owner.viewerMetadata(thread: "fixture", project: project)["session"]["id"].string == session)
        #expect(owner.accessMetadata(project: project, developer: developer)["selectedDeviceID"] == .string(first.uuidString))
        #expect(owner.records.map(\.id) == [start])
    }

    @Test(arguments: [false, true])
    func delayedDeviceDiscoveryCannotOverrideANewerViewerAction(detachesInsteadOfSwitching: Bool) async throws {
        let path = URL(fileURLWithPath: "/private/tmp/MimicViewerSwitch-" + UUID().uuidString)
        let first = UUID(), second = UUID(), developer = "/fixture/Developer", gate = SimulatorCatalogueGate()
        let project = ProjectContext(path: path.path, branch: "fixture", commit: "fixture", developerDirectory: developer)
        let devices = [first, second].map { SimulatorDevice(id: $0, name: "Fixture", runtime: "iOS 27", state: "Booted") }
        let owner = SimulatorCoordinator(directory: path, supports: { _ in true }, makeDriver: { SimulatorDriverFixture(device: UUID()) }, inspect: { $0 }, catalogue: { _ in
            await gate.pauseFirstLookup(devices)
        })
        owner.currentProject = { project }
        defer { Task { await gate.release() }; owner.stop(); try? FileManager.default.removeItem(at: path) }
        let workspace = path.appendingPathComponent("Access.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try owner.rememberAccess(workspace: workspace, developer: developer, project: project)
        let viewer = UUID(), older = UUID(), newer = UUID()
        let pending = Task { try await owner.attachViewer(viewer, thread: "fixture", project: project, device: first, request: older) }
        let deadline = ContinuousClock.now + .seconds(2)
        while await !gate.requested, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await gate.requested)
        if detachesInsteadOfSwitching {
            owner.detachViewer(viewer, thread: "fixture")
            await gate.release()
            await #expect(throws: BuildError.context) { try await pending.value }
            #expect(owner.records.isEmpty)
            #expect(owner.accessMetadata(project: project, developer: developer)["selectedDeviceID"] == .null)
            return
        }
        _ = try await owner.attachViewer(viewer, thread: "fixture", project: project, device: second, request: newer)
        owner.start(try #require(owner.activity(newer))); try await completed(owner, newer)
        await gate.release()

        await #expect(throws: BuildError.context) { try await pending.value }
        #expect(owner.activity(older) == nil)
        #expect(owner.viewerMetadata(thread: "fixture", project: project)["session"]["deviceID"].string == second.uuidString)
        #expect(owner.accessMetadata(project: project, developer: developer)["selectedDeviceID"] == .string(second.uuidString))
    }

    @Test func independentDevicesAndRestartedChildUnknownRemainDiscoverable() async throws {
        let path = URL(fileURLWithPath: "/private/tmp/MimicMultiSimulatorTests-" + UUID().uuidString)
        let first = UUID(), second = UUID(), project = ProjectContext(path: path.path, branch: "fixture", commit: "fixture-sha", developerDirectory: "/fixture/Developer")
        var drivers: [SimulatorDriverFixture] = []
        let owner = SimulatorCoordinator(directory: path, supports: { _ in true }, makeDriver: { let driver = SimulatorDriverFixture(device: UUID()); drivers.append(driver); return driver }, inspect: { $0 }, catalogue: { _ in [first,second].map { .init(id: $0, name: "iPhone", runtime: "iOS 27", state: "Booted") } })
        owner.currentProject = { project }
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let workspace = path.appendingPathComponent("Access.xcworkspace"); try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try owner.rememberAccess(workspace: workspace, developer: project.developerDirectory!, project: project)
        for (device, thread) in [(first,"first"),(second,"second")] {
            let result = try await owner.attachViewer(UUID(), thread: thread, project: project, device: device, request: UUID())
            let id = try #require(result["activity"]["id"].string.flatMap(UUID.init(uuidString:)))
            owner.start(try #require(owner.activity(id))); try await completed(owner, id)
        }
        #expect(drivers.count == 2)
        let one = owner.viewerMetadata(thread: "first", project: project), two = owner.viewerMetadata(thread: "second", project: project)
        #expect(one["session"]["deviceID"].string == first.uuidString)
        #expect(two["session"]["deviceID"].string == second.uuidString)
        let session = try #require(one["session"]["id"].string.flatMap(UUID.init(uuidString:)))
        drivers[0].failAction = true
        let action = try await owner.submit(id: UUID(), kind: .action, project: project, device: first, sessionID: session, action: .home, revision: 1)
        owner.start(action); try await completed(owner, action.id)
        let restarted = SimulatorCoordinator(directory: path)
        #expect(restarted.busy)
        #expect(restarted.activity(action.id)?.status == .unknown)
        #expect(restarted.viewerMetadata(thread: "unrelated", project: project)["activities"].array?.contains { $0["id"].string == action.id.uuidString } == true)
        try await restarted.releaseUnknown(action.id)
        #expect(!restarted.busy)
    }

    @Test func heartbeatExpiryClosesOnlyAfterLastViewerLeaseWithoutStoppingDevice() async throws {
        let (owner, driver, project, path) = fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        var clock = Date(); owner.now = { clock }
        let workspace = path.appendingPathComponent("Access.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try owner.rememberAccess(workspace: workspace, developer: project.developerDirectory!, project: project)
        let first = UUID(), second = UUID()
        let attached = try await owner.attachViewer(first, thread: "same-chat", project: project, device: driver.device, request: UUID())
        let activityID = try #require(attached["activity"]["id"].string.flatMap(UUID.init(uuidString:)))
        owner.start(try #require(owner.activity(activityID))); try await completed(owner, activityID)
        _ = try await owner.attachViewer(second, thread: "same-chat", project: project, device: driver.device, request: UUID())
        clock = clock.addingTimeInterval(25)
        _ = try owner.viewerHeartbeat(second, thread: "same-chat", visible: false)
        clock = clock.addingTimeInterval(10); owner.expireViewers()
        #expect(throws: AppleSimulatorError.noSession) { try owner.viewerHeartbeat(first, thread: "same-chat", visible: true) }
        let hidden = try owner.viewerHeartbeat(second, thread: "same-chat", visible: false)
        #expect(hidden["session"]["deviceID"].string == driver.device.uuidString)
        owner.detachViewer(second, thread: "same-chat")
        clock = clock.addingTimeInterval(59); await owner.expireIdleSessions()
        #expect(!owner.records.contains { $0.kind == .close })
        clock = clock.addingTimeInterval(1); await owner.expireIdleSessions()
        let close = try #require(owner.records.first { $0.kind == .close })
        owner.start(close); try await completed(owner, close.id)
        #expect(driver.calls.suffix(2) == ["close", "disconnect"])
    }

    @Test func xcode26DiscoveryNeverInvokesDeviceCatalogueOrNativeDriver() async throws {
        let path = URL(fileURLWithPath: "/private/tmp/MimicXcode26-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let contents = path.appendingPathComponent("Xcode.app/Contents")
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("Developer"), withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "fixture.Xcode", "CFBundleShortVersionString": "26.0", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        let project = ProjectContext(path: path.path, branch: "fixture", commit: "fixture", developerDirectory: contents.appendingPathComponent("Developer").path)
        let driver = SimulatorDriverFixture(device: UUID())
        let owner = SimulatorCoordinator(directory: path, makeDriver: { driver }, inspect: { $0 }, catalogue: { _ in Issue.record("Unsupported Xcode must not enumerate devices"); return [] })
        owner.currentProject = { project }
        let config = try await owner.configuration(project: project)
        #expect(config["visible"] == .bool(false) && config["devices"].array?.isEmpty == true)
        await #expect(throws: AppleSimulatorError.unsupported) { try await owner.attachViewer(UUID(), thread: "chat", project: project, device: driver.device, request: UUID()) }
        #expect(driver.calls.isEmpty)
    }

    @Test func projectlessViewerUsesExplicitWorkspaceAndManualControlWithoutCheckoutAuthority() async throws {
        let (owner, driver, _, path) = fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        owner.currentProject = { nil }
        let developer = EnvironmentInspector.capture("/usr/bin/xcode-select", ["-p"]).1
        let workspace = path.appendingPathComponent("Access.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try owner.rememberAccess(workspace: workspace, developer: developer)
        let viewer = UUID()
        let attached = try await owner.attachViewer(viewer, thread: "projectless", project: nil, device: driver.device, request: UUID())
        let startID = try #require(attached["activity"]["id"].string.flatMap(UUID.init(uuidString:)))
        let start = try #require(owner.activity(startID)); #expect(start.deviceOnly == true && start.profileID == nil)
        owner.start(start); try await completed(owner, startID)
        #expect(try owner.viewerHeartbeat(viewer, thread: "projectless", visible: true)["session"]["deviceID"].string == driver.device.uuidString)
        let action = try owner.viewerAction(viewer, thread: "projectless", request: UUID(), action: .tap(x: 5, y: 5), revision: 1)
        let id = try #require(action["id"].string.flatMap(UUID.init(uuidString:)))
        owner.start(try #require(owner.activity(id))); try await completed(owner, id)
        #expect(driver.calls.filter { $0 == "perform" }.count == 1)
        #expect(!driver.calls.contains("install"))
    }

    @Test func installationRechecksPinnedProfileImmediatelyBeforeNativeExecution() async throws {
        let (owner, driver, project, path) = fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let profile = try JSONDecoder().decode(MimicProfile.self, from: Data(#"{"schemaVersion":1,"id":"fixture","version":"1","title":"Fixture","requiredFiles":[],"actions":[]}"#.utf8))
        var snapshot = ProfileSnapshot(profile: profile, revision: "one", directory: path.path)
        owner.currentProfile = { snapshot }
        let start = try await owner.submit(id: UUID(), kind: .start, project: project, device: driver.device)
        owner.start(start); try await completed(owner, start.id)
        #expect(owner.metadata["session"]["context"]["profileID"].string == "fixture")
        #expect(owner.metadata["session"]["context"]["profileRevision"].string == "one")
        let install = try await owner.submit(id: UUID(), kind: .install, project: project, device: driver.device, sessionID: try #require(owner.descriptor?.id))
        snapshot = ProfileSnapshot(profile: profile, revision: "two", directory: path.path)
        owner.start(install); try await completed(owner, install.id)
        #expect(owner.activity(install.id)?.status == .failed)
        #expect(owner.activity(install.id)?.errorCode == "context")
        #expect(!driver.calls.contains("install"))
    }

    @Test(arguments: [SimulatorConnectionDiagnostic.Category.transport, .authorization])
    func failedInstallAuthorizationOnlyRetiresABrokenViewerBridge(_ category: SimulatorConnectionDiagnostic.Category) async throws {
        let (owner, driver, project, path) = fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let access = path.appendingPathComponent("Access.xcworkspace")
        try FileManager.default.createDirectory(at: access, withIntermediateDirectories: true)
        try owner.rememberAccess(workspace: access, developer: try #require(project.developerDirectory), project: project)
        let viewer = UUID()
        let attached = try await owner.attachViewer(viewer, thread: "fixture", project: project, device: driver.device, request: UUID())
        let start = try #require(attached["activity"]["id"].string.flatMap(UUID.init(uuidString:)))
        owner.start(try #require(owner.activity(start))); try await completed(owner, start)
        let session = try #require(owner.viewerMetadata(thread: "fixture", project: project)["session"]["id"].string.flatMap(UUID.init(uuidString:)))

        driver.failureStep = .authorize
        driver.authorizationFailure = category
        let install = try await owner.submit(id: UUID(), kind: .install, project: project, device: driver.device, sessionID: session)
        owner.start(install); try await completed(owner, install.id)

        let diagnostic = SimulatorConnectionDiagnostic(step: .authorize, category: category)
        #expect(owner.activity(install.id)?.status == .failed)
        #expect(owner.activity(install.id)?.errorCode == diagnostic.errorCode)
        #expect(owner.activity(install.id)?.connectionDiagnostic == diagnostic)
        #expect(!driver.calls.contains("install"))
        #expect(driver.calls.contains("disconnect") == (category == .transport))
        #expect((owner.viewerMetadata(thread: "fixture", project: project)["session"] == .null) == (category == .transport))
    }

    @Test(arguments: [false, true])
    func quittingDuringWorkspaceSwitchClosesOnlyTheSessionsAppleConfirmed(replacementAlreadyStarted: Bool) async throws {
        let (owner, driver, project, path) = fixture()
        defer {
            driver.pauseClose = false; driver.closeContinuation?.resume(); driver.closeContinuation = nil
            driver.resumeHandshake()
            owner.stop(); try? FileManager.default.removeItem(at: path)
        }
        let access = path.appendingPathComponent("Access.xcworkspace")
        try FileManager.default.createDirectory(at: access, withIntermediateDirectories: true)
        try owner.rememberAccess(workspace: access, developer: try #require(project.developerDirectory), project: project)
        let viewer = UUID()
        let attached = try await owner.attachViewer(viewer, thread: "fixture", project: project, device: driver.device, request: UUID())
        let start = try #require(attached["activity"]["id"].string.flatMap(UUID.init(uuidString:)))
        owner.start(try #require(owner.activity(start))); try await completed(owner, start)
        let session = try #require(owner.viewerMetadata(thread: "fixture", project: project)["session"]["id"].string.flatMap(UUID.init(uuidString:)))

        if replacementAlreadyStarted { driver.pausedHandshake = .startSession }
        else { driver.pauseClose = true }
        let install = try await owner.submit(id: UUID(), kind: .install, project: project, device: driver.device, sessionID: session)
        owner.start(install)
        let deadline = ContinuousClock.now + .seconds(2)
        if replacementAlreadyStarted {
            while driver.handshakeContinuation == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            try #require(driver.handshakeContinuation != nil)
            owner.stop()
            driver.resumeHandshake()
        } else {
            while driver.closeContinuation == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            try #require(driver.closeContinuation != nil)
            owner.stop()
            driver.pauseClose = false
            driver.closeContinuation?.resume(); driver.closeContinuation = nil
        }
        while !owner.canExit, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(owner.canExit)
        let sessionCount = replacementAlreadyStarted ? 2 : 1
        #expect(driver.calls.filter { $0 == "start" }.count == sessionCount)
        #expect(driver.calls.filter { $0 == "close" }.count == sessionCount)
        #expect(!driver.calls.contains("install"))
    }

    @Test func sharedDeviceInstallRebindsToCurrentChatWorkspaceAndRejectsAuthorizationRace() async throws {
        let (owner, driver, project, path) = fixture()
        var closedSessions: [UUID] = []
        owner.onAgentSessionClosed = { closedSessions.append($0) }
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let access = path.appendingPathComponent("Access.xcworkspace")
        try FileManager.default.createDirectory(at: access, withIntermediateDirectories: true)
        try owner.rememberAccess(workspace: access, developer: project.developerDirectory!, project: project)
        let viewer = UUID(), attached = try await owner.attachViewer(viewer, thread: "first", project: project, device: driver.device, request: UUID())
        let startID = try #require(attached["activity"]["id"].string.flatMap(UUID.init(uuidString:)))
        owner.start(try #require(owner.activity(startID))); try await completed(owner, startID)
        let session = try #require(owner.viewerHeartbeat(viewer, thread: "first", visible: true)["session"]["id"].string.flatMap(UUID.init(uuidString:)))
        let install = try await owner.submit(id: UUID(), kind: .install, project: project, device: driver.device, sessionID: session)
        owner.start(install); try await completed(owner, install.id)
        #expect(owner.activity(install.id)?.status == .succeeded)
        #expect(driver.authorizedWorkspaces.last?.path == project.workspace)

        let other = ProjectContext(path: path.path, branch: project.branch, commit: project.commit, developerDirectory: project.developerDirectory, appleTarget: AppleTarget(path: "Other.xcworkspace"))
        owner.currentProject = { other }
        let nextSession = try #require(owner.viewerHeartbeat(viewer, thread: "first", visible: true)["session"]["id"].string.flatMap(UUID.init(uuidString:)))
        let second = try await owner.submit(id: UUID(), kind: .install, project: other, device: driver.device, sessionID: nextSession)
        owner.start(second); try await completed(owner, second.id)
        #expect(owner.activity(second.id)?.status == .succeeded)
        #expect(driver.authorizedWorkspaces.last?.path == other.workspace)
        #expect(driver.calls.filter { $0 == "install" }.count == 2)
        #expect(closedSessions == [session, nextSession])

        owner.currentProject = { project }
        let finalSession = try #require(owner.viewerHeartbeat(viewer, thread: "first", visible: true)["session"]["id"].string.flatMap(UUID.init(uuidString:)))
        let raced = try await owner.submit(id: UUID(), kind: .install, project: project, device: driver.device, sessionID: finalSession)
        driver.onAuthorize = { owner.currentProject = { other } }
        owner.start(raced); try await completed(owner, raced.id)
        #expect(owner.activity(raced.id)?.status == .failed)
        #expect(owner.activity(raced.id)?.errorCode == "context")
        #expect(driver.calls.filter { $0 == "install" }.count == 2)
    }

}
