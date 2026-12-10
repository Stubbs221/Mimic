//
//  SimulatorContinuousInputTests.swift
//  MimicTests
//
//  Created by Василий Маслов on 08.10.2026.
import Foundation
import MimicCore
import Testing
@testable import AppleSimulatorMCP
@testable import Mimic

@MainActor private final class TouchDriverFixture: SimulatorInputDriver {
    var onFailure: (() -> Void)?
    var stopped = true
    var fail = false
    var failPhase: SimulatorTouchEvent.Phase?
    var delayStop = false
    var delayLeadingMove = false
    var delayStart = false
    private(set) var isStarting = false
    private(set) var isStopping = false
    var stopLeavesProcessRunning = false
    private(set) var stopAttempts = 0
    var phases: [SimulatorTouchEvent.Phase] = []
    var leadingMoves: [CGPoint] = []
    func start(device: UUID, developer: String) async throws {
        isStarting = true
        defer { isStarting = false }
        while delayStart { try await Task.sleep(for: .milliseconds(2)) }
        stopped = false
    }
    func send(phase: SimulatorTouchEvent.Phase, gesture: UUID, x: Double, y: Double,
              timestamp: Double, leadingMove: CGPoint?) async throws {
        phases.append(phase)
        if let leadingMove {
            leadingMoves.append(leadingMove)
            while delayLeadingMove && !stopped { try await Task.sleep(for: .milliseconds(2)) }
        }
        if fail || phase == failPhase { throw AppleSimulatorError.connectionLost }
    }
    func stop() async {
        stopAttempts += 1
        isStopping = true
        defer { isStopping = false }
        while delayStop { try? await Task.sleep(for: .milliseconds(5)) }
        if !stopLeavesProcessRunning { stopped = true }
    }
}

@MainActor private final class TouchAppleFixture: SimulatorNativeDriver {
    let device = UUID()
    var performed = 0
    private(set) var closed = 0
    func connect(developerDirectory: String) async throws {}
    func authorize(workspace: URL) async throws {}
    func startSession(deviceID: UUID, workspace: URL?) async throws -> AppleSimulatorDescriptor {
        let session = AppleSimulatorSession { [device] _, _ in .object(["deviceUUID": .string(device.uuidString), "deviceIsSimulator": .bool(true), "interactionSessionKey": .string("fixture")]) }
        return try await session.start(deviceID: deviceID, workspace: workspace)
    }
    func capture(_ id: UUID) async throws -> SimulatorFrame { .init(sessionID: id, revision: 1, width: 402, height: 874, jpeg: Data([1]), hierarchy: "", targets: [], applicationState: "Running") }
    func perform(_ id: UUID, action: AppleSimulatorAction, revision: UInt64) async throws -> SimulatorFrame { performed += 1; return try await capture(id) }
    func install(_ id: UUID) async throws {}
    func close(_ id: UUID) async throws { closed += 1 }
    func disconnect() async {}
}

@MainActor struct SimulatorContinuousInputTests {
    @Test func lateHIDProcessExitResumesSimulatorShutdown() async throws {
        let (owner, input, apple, _, _, _, path) = try await fixture()
        defer { input.stopLeavesProcessRunning = false; owner.stop(); try? FileManager.default.removeItem(at: path) }
        input.stopLeavesProcessRunning = true
        owner.stop()
        let deadline = ContinuousClock.now + .seconds(2)
        while input.stopAttempts == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(input.stopAttempts > 0 && !input.stopped)
        #expect(!owner.canExit && apple.closed == 0)

        input.stopped = true
        input.onFailure?()
        let exitDeadline = ContinuousClock.now + .milliseconds(350)
        while !owner.canExit, ContinuousClock.now < exitDeadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(owner.canExit && apple.closed == 1)
    }

    @Test func quittingWaitsForAnIdleHIDHelperBeforeClosingTheAppleSession() async throws {
        let (owner, input, apple, _, _, _, path) = try await fixture()
        defer { input.delayStop = false; owner.stop(); try? FileManager.default.removeItem(at: path) }
        input.delayStop = true
        owner.stop()
        let deadline = ContinuousClock.now + .seconds(2)
        while !input.isStopping, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(input.isStopping)
        try await Task.sleep(for: .milliseconds(30))
        #expect(apple.closed == 0)
        #expect(!owner.canExit)

        input.delayStop = false
        while !owner.canExit, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(owner.canExit && input.stopped && apple.closed == 1)
    }

    private func fixture(initialAccess: Bool = true) async throws -> (SimulatorCoordinator, TouchDriverFixture, TouchAppleFixture, ProjectContext, UUID, BridgeValue, URL) {
        let path = URL(fileURLWithPath: "/private/tmp/MimicTouchTests-" + UUID().uuidString)
        let workspace = path.appendingPathComponent("Fixture.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let apple = TouchAppleFixture(), input = TouchDriverFixture()
        let device = apple.device
        let project = ProjectContext(path: path.path, branch: "fixture", commit: "fixture", developerDirectory: "/fixture/Xcode27/Contents/Developer", appleTarget: AppleTarget(path: "Fixture.xcworkspace"))
        let owner = SimulatorCoordinator(directory: path, supports: { _ in true }, makeDriver: { apple }, inspect: { $0 }, catalogue: { _ in [.init(id: device, name: "Fixture", runtime: "iOS 27", state: "Booted")] }, makeInput: { input })
        owner.currentProject = { project }
        try owner.rememberAccess(workspace: workspace, developer: project.developerDirectory!)
        let record = try await owner.submit(id: UUID(), kind: .start, project: project, device: apple.device)
        owner.start(record)
        for _ in 0..<200 { if owner.activity(record.id)?.status == .succeeded { break }; try await Task.sleep(for: .milliseconds(5)) }
        let viewer = UUID()
        _ = try await owner.attachViewer(viewer, thread: "fixture", project: project, device: apple.device, request: UUID())
        let access = initialAccess ? try await owner.inputAccess(viewer, thread: "fixture") : .null
        return (owner, input, apple, project, viewer, access, path)
    }
    @Test func inputAccessCannotReachAReplacedViewerAttachment() async throws {
        let (owner, input, apple, project, viewer, _, path) = try await fixture(initialAccess: false)
        defer { input.delayStart = false; owner.stop(); try? FileManager.default.removeItem(at: path) }
        input.delayStart = true
        let pending = Task { try await owner.inputAccess(viewer, thread: "fixture") }
        let deadline = ContinuousClock.now + .seconds(2)
        while !input.isStarting, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(input.isStarting)
        owner.detachViewer(viewer, thread: "fixture")
        _ = try await owner.attachViewer(viewer, thread: "replacement", project: project, device: apple.device, request: UUID())
        input.delayStart = false

        await #expect(throws: AppleSimulatorError.noSession) { try await pending.value }
        while owner.busy, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let current = try await owner.inputAccess(viewer, thread: "replacement")
        #expect(current["generation"].string != nil)
    }
    private func event(_ access: BridgeValue, _ phase: String, _ sequence: Int, gesture: UUID, x: Double = 100, y: Double = 200, firstMoveY: Double? = nil) throws -> SimulatorTouchEvent {
        var fields: [String: BridgeValue] = ["sessionID": access["sessionID"], "generation": access["generation"], "gestureID": .string(gesture.uuidString), "phase": .string(phase), "sequence": .number(Double(sequence)), "x": .number(x), "y": .number(y), "timestamp": .number(123)]
        if let firstMoveY {
            fields["firstMove"] = .object(["x": .number(x), "y": .number(firstMoveY)])
        }
        return try SimulatorTouchEvent(.object(fields))
    }
    @Test func touchOwnsFIFOAndRejectsAppleAndOutOfOrderEvents() async throws {
        let (owner, input, apple, project, viewer, access, path) = try await fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let gesture = UUID()
        _ = try await owner.inputEvent(viewer, thread: "fixture", event: event(access, "down", 1, gesture: gesture))
        #expect(owner.busy)
        #expect(owner.viewerMetadata(thread: "fixture", project: project)["inputOwner"].string == viewer.uuidString)
        await #expect(throws: AppleSimulatorError.occupied) { try await owner.submit(id: UUID(), kind: .action, project: project, device: apple.device, sessionID: owner.descriptor?.id, action: .home, revision: 1) }
        await #expect(throws: AppleSimulatorError.arguments) { try await owner.inputEvent(viewer, thread: "fixture", event: event(access, "move", 3, gesture: gesture)) }
        _ = try await owner.inputEvent(viewer, thread: "fixture", event: event(access, "move", 2, gesture: gesture))
        _ = try await owner.inputEvent(viewer, thread: "fixture", event: event(access, "up", 3, gesture: gesture))
        #expect(!owner.busy && apple.performed == 0)
        #expect(input.phases == [.down, .move, .up])
        #expect(owner.frame == nil, "HID changes invalidate the old Apple observation")
    }

    @Test func replayOfCompletedActionDoesNotRequireTheInputQueue() async throws {
        let (owner, _, apple, project, viewer, access, path) = try await fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let session = try #require(owner.descriptor?.id)
        let id = UUID()
        let queued = try await owner.submit(id: id, kind: .action, project: project, device: apple.device, sessionID: session, action: .home, revision: 1)
        owner.start(queued)
        for _ in 0..<200 {
            if owner.activity(id)?.status.isPending == false { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(owner.activity(id)?.status == .succeeded)

        let gesture = UUID()
        _ = try await owner.inputEvent(viewer, thread: "fixture", event: event(access, "down", 1, gesture: gesture))
        #expect(owner.busy)
        let replay = try await owner.submit(id: id, kind: .action, project: project, device: apple.device, sessionID: session, action: .home, revision: 1)
        #expect(replay.status == .succeeded && apple.performed == 1)
        await #expect(throws: BuildError.duplicate) {
            try await owner.submit(id: id, kind: .action, project: project, device: apple.device, sessionID: session, action: .key(.backspace), revision: 1)
        }
        await #expect(throws: AppleSimulatorError.occupied) {
            try await owner.submit(id: UUID(), kind: .action, project: project, device: apple.device, sessionID: session, action: .home, revision: 1)
        }
        _ = try await owner.inputEvent(viewer, thread: "fixture", event: event(access, "up", 2, gesture: gesture))
    }

    @Test func leadingWheelMoveIsOrderedAndValidatedBeforeSubmission() async throws {
        let (owner, input, _, _, viewer, access, path) = try await fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let gesture = UUID()
        await #expect(throws: AppleSimulatorError.arguments) {
            try await owner.inputEvent(viewer, thread: "fixture", event: event(access, "down", 1, gesture: gesture, firstMoveY: 900))
        }
        #expect(!owner.busy && input.phases.isEmpty)
        let reply = try await owner.inputEvent(viewer, thread: "fixture", event: event(access, "down", 1, gesture: gesture, firstMoveY: 180))
        #expect(reply["sequence"].integer == 1)
        #expect(input.phases == [.down])
        #expect(input.leadingMoves == [CGPoint(x: 100, y: 180)])
        _ = try await owner.inputEvent(viewer, thread: "fixture", event: event(access, "up", 2, gesture: gesture, y: 180))
        #expect(input.phases == [.down, .up] && !owner.busy)

        let longWheel = UUID()
        _ = try await owner.inputEvent(viewer, thread: "fixture", event: event(access, "down", 1, gesture: longWheel, firstMoveY: 375))
        #expect(input.phases == [.down, .up, .down])
        #expect(input.leadingMoves.last == CGPoint(x: 100, y: 375))
        _ = try await owner.inputEvent(viewer, thread: "fixture", event: event(access, "up", 2, gesture: longWheel, y: 375))

        input.failPhase = .down
        let uncertain = try event(access, "down", 1, gesture: UUID(), firstMoveY: 180)
        await #expect(throws: AppleSimulatorError.connectionLost) {
            try await owner.inputEvent(viewer, thread: "fixture", event: uncertain)
        }
        await #expect(throws: AppleSimulatorError.noSession) {
            try await owner.inputEvent(viewer, thread: "fixture", event: uncertain)
        }
        #expect(input.phases.suffix(2).elementsEqual([.up, .down]))
    }

    @Test func hidingViewerDuringWheelPacingSuppressesRemainingMoves() async throws {
        let (owner, input, _, _, viewer, access, path) = try await fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        input.delayLeadingMove = true
        let leading = try event(access, "down", 1, gesture: UUID(), firstMoveY: 375)
        let sending = Task { try await owner.inputEvent(viewer, thread: "fixture", event: leading) }
        for _ in 0..<100 where input.phases.isEmpty { await Task.yield() }
        try #require(input.phases == [.down])
        _ = try owner.viewerHeartbeat(viewer, thread: "fixture", visible: false)
        await #expect(throws: AppleSimulatorError.connectionLost) { try await sending.value }
        #expect(input.phases == [.down])
    }
    @Test func hiddenViewerKeepsQueueUntilHelperExitAndInvalidatesGrant() async throws {
        let (owner, input, _, _, viewer, access, path) = try await fixture()
        defer { input.delayStop = false; owner.stop(); try? FileManager.default.removeItem(at: path) }
        let gesture = UUID()
        _ = try await owner.inputEvent(viewer, thread: "fixture", event: event(access, "down", 1, gesture: gesture))
        input.delayStop = true
        _ = try owner.viewerHeartbeat(viewer, thread: "fixture", visible: false)
        try await Task.sleep(for: .milliseconds(20))
        #expect(owner.busy)
        input.delayStop = false
        for _ in 0..<100 { if !owner.busy { break }; try await Task.sleep(for: .milliseconds(5)) }
        #expect(!owner.busy && input.stopped)
        _ = try owner.viewerHeartbeat(viewer, thread: "fixture", visible: true)
        await #expect(throws: AppleSimulatorError.noSession) { try await owner.inputEvent(viewer, thread: "fixture", event: event(access, "move", 2, gesture: gesture)) }
    }
    @Test func consecutiveGesturesKeepGeometryWithoutReusingAppleObservation() async throws {
        let (owner, input, apple, project, viewer, access, path) = try await fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        for _ in 0..<100 {
            let gesture = UUID()
            _ = try await owner.inputEvent(viewer, thread: "fixture", event: event(access, "down", 1, gesture: gesture))
            let reply = try await owner.inputEvent(viewer, thread: "fixture", event: event(access, "up", 2, gesture: gesture))
            #expect(reply["geometry"]["width"] == .number(402))
            #expect(reply["geometry"]["generation"] == access["generation"])
            #expect(owner.frame == nil)
        }
        #expect(input.phases.count == 200 && apple.performed == 0)
        let renewed = try await owner.inputAccess(viewer, thread: "fixture")
        #expect(renewed["generation"] == access["generation"])
        #expect(owner.viewerMetadata(thread: "fixture", project: project)["session"]["ready"] == .bool(false))
        await #expect(throws: AppleSimulatorError.noSession) { _ = try owner.viewerAction(viewer, thread: "fixture", request: UUID(), action: .home, revision: 101) }
    }

    @Test func agentReusesChatViewerAndRefreshesAfterManualTouch() async throws {
        let (owner, _, apple, project, viewer, access, path) = try await fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let session = try #require(owner.descriptor?.id)
        let changedCheckout = ProjectContext(path: project.path + "/another", branch: project.branch, commit: project.commit)
        #expect(owner.agentViewerSessions(thread: "other-chat", project: project).isEmpty)
        #expect(owner.agentViewerSessions(thread: "fixture", project: changedCheckout).isEmpty)
        #expect(!owner.sessionAllowed(session, thread: "fixture", project: changedCheckout))

        let gesture = UUID()
        _ = try await owner.inputEvent(viewer, thread: "fixture", event: event(access, "down", 1, gesture: gesture))
        _ = try await owner.inputEvent(viewer, thread: "fixture", event: event(access, "up", 2, gesture: gesture))
        let viewerState = try #require(owner.agentViewerSessions(thread: "fixture", project: project).first)
        #expect(viewerState["id"].string == session.uuidString)
        #expect(viewerState["revision"] == .null)
        await #expect(throws: AppleSimulatorError.connectionLost) {
            try await owner.submit(id: UUID(), kind: .action, project: project, device: apple.device, sessionID: session, action: .key(.backspace), revision: 1)
        }

        let refresh = try await owner.submit(id: UUID(), kind: .refresh, project: project, device: apple.device, sessionID: session)
        owner.start(refresh)
        for _ in 0..<200 {
            if owner.activity(refresh.id)?.status == .succeeded { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(owner.activity(refresh.id)?.status == .succeeded)
        let revision = try #require(try owner.observation(sessionID: session)["revision"].integer)
        #expect(revision == 2)

        let action = try await owner.submit(id: UUID(), kind: .action, project: project, device: apple.device, sessionID: session, action: .key(.backspace), revision: UInt64(revision))
        owner.start(action)
        for _ in 0..<200 {
            if owner.activity(action.id)?.status == .succeeded { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(owner.activity(action.id)?.status == .succeeded)
        #expect(apple.performed == 1)
    }
    @Test func viewerActionsUseTheWorkspaceAuthorizedByAnExistingAgentSession() async throws {
        let (owner, _, apple, project, viewer, _, path) = try await fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let session = try #require(owner.descriptor?.id)
        let revision = try #require(try owner.observation(sessionID: session)["revision"].integer)
        let id = UUID()
        _ = try owner.viewerAction(viewer, thread: "fixture", request: id, action: .home, revision: UInt64(revision))
        let activity = try #require(owner.activity(id))
        #expect(activity.project.path == project.path)
        owner.start(activity)
        for _ in 0..<200 {
            if owner.activity(id)?.status.isPending == false { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(owner.activity(id)?.status == .succeeded)
        #expect(apple.performed == 1)
    }
    @Test func uncertainSendIsNotReplayedAndRetiresHelper() async throws {
        let (owner, input, _, _, viewer, access, path) = try await fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        input.fail = true
        await #expect(throws: AppleSimulatorError.connectionLost) { try await owner.inputEvent(viewer, thread: "fixture", event: event(access, "down", 1, gesture: UUID())) }
        for _ in 0..<100 { if !owner.busy { break }; try await Task.sleep(for: .milliseconds(5)) }
        #expect(input.stopped && input.phases == [.down] && !owner.busy)
    }
    @Test func orientationInvalidatesThePreviousGeometryGrant() async throws {
        let (owner, _, apple, project, viewer, access, path) = try await fixture()
        defer { owner.stop(); try? FileManager.default.removeItem(at: path) }
        let record = try await owner.submit(id: UUID(), kind: .action, project: project, device: apple.device, sessionID: owner.descriptor?.id, action: .orientation(.landscapeLeft), revision: 1)
        owner.start(record)
        for _ in 0..<200 {
            if owner.activity(record.id)?.status == .succeeded { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(owner.activity(record.id)?.status == .succeeded)
        await #expect(throws: AppleSimulatorError.noSession) { _ = try await owner.inputEvent(viewer, thread: "fixture", event: event(access, "down", 1, gesture: UUID())) }
        let renewed = try await owner.inputAccess(viewer, thread: "fixture")
        #expect(renewed["generation"] != access["generation"])
        #expect(renewed["orientation"] == .string("landscapeLeft"))
    }
}
