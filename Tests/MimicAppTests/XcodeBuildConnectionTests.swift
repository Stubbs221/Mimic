//
//  XcodeBuildConnectionTests.swift
//  MimicAppTests
//
//  Created by Василий Маслов on 27.10.2026.
import Foundation
import Logging
import MCP
import Testing
import MimicCore
import XcodeMCPTransport
@testable import AppleSimulatorMCP
@testable import Mimic

@MainActor struct XcodeBuildConnectionTests {
    @Test func simulatorBridgeDoesNotInheritAnExistingXcodeToolSession() {
        let environment = Xcode27SimulatorConnection.bridgeEnvironment(developerDirectory: "/fixture/Xcode.app/Contents/Developer", base: [
            "MCP_XCODE_PID": "123", "MCP_XCODE_SESSION_ID": UUID().uuidString, "DEVELOPER_DIR": "/old", "LANG": "C"
        ])
        #expect(environment["MCP_XCODE_PID"] == nil)
        #expect(environment["MCP_XCODE_SESSION_ID"] == nil)
        #expect(environment["DEVELOPER_DIR"] == "/fixture/Xcode.app/Contents/Developer")
        #expect(environment["LANG"] == "en_US.UTF-8")
    }

    @Test(.timeLimit(.minutes(1)))
    func simulatorHandshakeFinishesWhenTheBridgeClosesItsOutput() async throws {
        let connection = Xcode27SimulatorConnection()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-u", "-c", "import os, sys; sys.stdin.readline(); os.close(1); sys.stdin.read()"]
        var completed = false
        let attempt = Task {
            defer { completed = true }
            try await connection.connect(bridge: child)
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while !completed, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(completed)
        await connection.disconnect()
        await #expect(throws: (any Error).self) { try await attempt.value }
    }

    @Test(.timeLimit(.minutes(1)))
    func disconnectingASimulatorBridgeDoesNotTerminateItsReplacement() async throws {
        let connection = Xcode27SimulatorConnection()
        let oldClient = Client(name: "Mimic fixtures", version: "1")
        let gate = SimulatorProgressGate()
        await oldClient.onNotification(ProgressNotification.self) { _ in await gate.pause() }
        let oldBridge = simulatorBridge(version: "old", sendsProgress: true)
        let replacement = simulatorBridge(version: "replacement")
        defer {
            Task { await gate.release() }
            for process in [oldBridge, replacement] where process.isRunning { process.terminate() }
        }

        try await connection.connect(bridge: oldBridge, client: oldClient)
        var entered = gate.entered.makeAsyncIterator()
        _ = await entered.next()
        let disconnect = Task { await connection.disconnect() }
        let deadline = ContinuousClock.now + .seconds(2)
        while !connection.supportedTools.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(connection.supportedTools.isEmpty)
        try await connection.connect(bridge: replacement)
        await gate.release()
        await disconnect.value

        #expect(replacement.isRunning)
        #expect(connection.version == "replacement")
        let device = UUID()
        let session = try await connection.startSession(deviceID: device)
        #expect(session.deviceID == device)
        await connection.disconnect()
    }

    private actor SimulatorProgressGate {
        nonisolated let entered: AsyncStream<Void>
        private let signal: AsyncStream<Void>.Continuation
        private var waiter: CheckedContinuation<Void, Never>?
        private var released = false

        init() { (entered, signal) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1)) }

        func pause() async {
            guard !released else { return }
            await withCheckedContinuation { continuation in
                waiter = continuation
                signal.yield()
            }
        }

        func release() {
            released = true
            waiter?.resume()
            waiter = nil
            signal.finish()
        }
    }

    private func simulatorBridge(version: String, sendsProgress: Bool = false) -> Process {
        let schemas = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("MimicCoreTests/Fixtures/Xcode27DeviceTools.json")
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-u", "-c", """
        import json, sys
        version, schemas, progress = sys.argv[1:]
        for line in sys.stdin:
            request = json.loads(line)
            if "id" not in request:
                continue
            method = request["method"]
            if method == "initialize":
                result = {"protocolVersion": request["params"]["protocolVersion"], "capabilities": {"tools": {}}, "serverInfo": {"name": "fixture", "version": version}}
            elif method == "tools/list":
                with open(schemas) as fixture:
                    result = {"tools": json.load(fixture)["tools"]}
            else:
                device = request["params"]["arguments"]["deviceIdentifier"]
                result = {"content": [], "structuredContent": {"deviceUUID": device, "deviceIsSimulator": True, "interactionSessionKey": "fixture-key"}}
            print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": result}), flush=True)
            if method == "tools/list" and progress == "1":
                print(json.dumps({"jsonrpc": "2.0", "method": "notifications/progress", "params": {"progressToken": "fixture", "progress": 1}}), flush=True)
        """, version, schemas.path, sendsProgress ? "1" : "0"]
        return child
    }

    @Test(arguments: [true, false])
    func runCancellationFollowsItsRequestOnTheWire(_ cancelEarly: Bool) async throws {
        let (base, peer) = await InMemoryTransport.createConnectedPair()
        let transport = XcodeRPCTransport(base: base, ordersToolCancellations: true)
        try await transport.connect()
        try await peer.connect()
        var received = await peer.receive().makeAsyncIterator()
        var replies = await transport.receive().makeAsyncIterator()
        let run = Data(#"{"jsonrpc":"2.0","id":17,"method":"tools/call","params":{"name":"RunProject","arguments":{"tabIdentifier":"fixture"}}}"#.utf8)
        let cancel = Data(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":17}}"#.utf8)
        let reply = Data(#"{"jsonrpc":"2.0","id":17,"result":{}}"#.utf8)
        let marker = Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)
        await transport.trackToolCall(17)
        // The SDK can start sending the advisory before its asynchronous request task writes RunProject.
        if cancelEarly { try await transport.send(cancel) }
        try await transport.send(run)
        if !cancelEarly {
            await transport.finishToolCall(17)
            try await transport.send(cancel)
        }
        try await transport.send(cancel)
        let first = try #require(try await received.next())
        let second = try #require(try await received.next())
        #expect(try JSONDecoder().decode(BridgeValue.self, from: first)["method"].string == "tools/call")
        #expect(try JSONDecoder().decode(BridgeValue.self, from: second)["method"].string == "notifications/cancelled")
        try await peer.send(reply)
        _ = try #require(try await replies.next())
        try await transport.send(cancel)
        try await transport.send(marker)
        let last = try #require(try await received.next())
        #expect(try JSONDecoder().decode(BridgeValue.self, from: last)["method"].string == "notifications/initialized")
        await #expect(throws: CancellationError.self) { try await transport.send(run) }
        await transport.disconnect()
        await peer.disconnect()
    }

    @Test(.timeLimit(.minutes(1)))
    func closingTheTransportWhileItConnectsClosesALateConnection() async throws {
        let base = PausedConnection()
        let transport = XcodeRPCTransport(base: base)
        var started = base.connectStarted.makeAsyncIterator()
        let connection = Task { try await transport.connect() }
        defer { base.allowConnect.finish() }
        _ = await started.next()
        await transport.disconnect()
        base.allowConnect.yield()
        await #expect(throws: MCPError.self) { try await connection.value }
        #expect(await !base.isOpen)
        await #expect(throws: MCPError.self) { try await transport.connect() }
    }

    private actor PausedConnection: Transport {
        nonisolated let logger = Logger(label: "Mimic.Tests.PausedConnection")
        nonisolated let connectStarted: AsyncStream<Void>
        nonisolated let allowConnect: AsyncStream<Void>.Continuation
        private let started: AsyncStream<Void>.Continuation
        private let gate: AsyncStream<Void>
        private(set) var isOpen = false

        init() {
            (connectStarted, started) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
            (gate, allowConnect) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        }

        func connect() async throws {
            var permit = gate.makeAsyncIterator()
            started.yield()
            _ = await permit.next()
            isOpen = true
        }

        func disconnect() async { isOpen = false }
        func send(_ data: Data) async throws { }
        func receive() -> AsyncThrowingStream<Data, Error> { AsyncThrowingStream { $0.finish() } }
    }

    @Test(.timeLimit(.minutes(1)))
    func completedLaunchReplySurvivesBridgeLossWhileSDKIsHandlingProgress() async throws {
        let (base, peer) = await InMemoryTransport.createConnectedPair()
        let client = Client(name: "Mimic test", version: "1")
        let transport = XcodeRPCTransport(base: base, ordersToolCancellations: true, onConnectionLoss: {
            Task { await client.disconnect() }
        })
        try await peer.connect()
        var requests = await peer.receive().makeAsyncIterator()
        let connect = Task { try await client.connect(transport: transport) }
        let handshake = try #require(try await requests.next())
        let initialize = try JSONDecoder().decode(BridgeValue.self, from: handshake)
        let handshakeReply = BridgeValue.object([
            "jsonrpc": .string("2.0"), "id": initialize["id"],
            "result": .object([
                "protocolVersion": initialize["params"]["protocolVersion"], "capabilities": .object([:]),
                "serverInfo": .object(["name": .string("fixture"), "version": .string("1")])
            ])
        ])
        try await peer.send(JSONEncoder().encode(handshakeReply))
        _ = try await connect.value
        _ = try #require(try await requests.next())
        let progress = AsyncStream<Void>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        await client.onNotification(ProgressNotification.self) { _ in
            progress.continuation.yield()
            var wait = gate.stream.makeAsyncIterator()
            _ = await wait.next()
        }
        await transport.trackToolCall(17, preservesReplyOnLoss: true)
        let request = try await client.send(CallTool.request(id: .number(17), .init(name: "RunProject", arguments: [:])))
        _ = try #require(try await requests.next())
        try await peer.send(Data(#"{"jsonrpc":"2.0","method":"notifications/progress","params":{"progressToken":"run","progress":1}}"#.utf8))
        var entered = progress.stream.makeAsyncIterator()
        _ = await entered.next()
        try await peer.send(Data(#"{"jsonrpc":"2.0","id":17,"result":{"content":[],"structuredContent":{"processIdentifier":4321}}}"#.utf8))
        await peer.disconnect()
        let result = try await transport.awaitToolCall(request)
        #expect(result.structuredContent?.objectValue?["processIdentifier"] == .int(4321))
        await transport.finishToolCall(17)
    }

    @Test(arguments: [true, false])
    func cancellingDuringAWriteSurvivesRetiringTheLocalWaiter(_ cancelEarly: Bool) async throws {
        let (base, peer) = await InMemoryTransport.createConnectedPair()
        let gated = PausedFirstWrite(base: base)
        let transport = XcodeRPCTransport(base: gated, ordersToolCancellations: true)
        try await transport.connect()
        try await peer.connect()
        var received = await peer.receive().makeAsyncIterator()
        var gate = gated.writing.makeAsyncIterator()
        let run = Data(#"{"jsonrpc":"2.0","id":23,"method":"tools/call","params":{"name":"RunProject"}}"#.utf8)
        let cancel = Data(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":23}}"#.utf8)
        await transport.trackToolCall(23)
        let write = Task { try await transport.send(run) }
        defer { gated.allowWrite.finish() }
        _ = await gate.next()
        if cancelEarly { try await transport.send(cancel) }
        await transport.finishToolCall(23)
        if !cancelEarly { try await transport.send(cancel) }
        gated.allowWrite.yield()
        try await write.value
        let first = try #require(try await received.next())
        let second = try #require(try await received.next())
        #expect(try JSONDecoder().decode(BridgeValue.self, from: first)["id"].integer == 23)
        #expect(try JSONDecoder().decode(BridgeValue.self, from: second)["params"]["requestId"].integer == 23)
        await transport.disconnect()
        await peer.disconnect()
    }

    private actor PausedFirstWrite: Transport {
        nonisolated let logger = Logger(label: "Mimic.Tests.XcodeWire")
        nonisolated let writing: AsyncStream<Void>
        nonisolated let allowWrite: AsyncStream<Void>.Continuation
        private let writingStarted: AsyncStream<Void>.Continuation
        private let writeGate: AsyncStream<Void>
        private let base: InMemoryTransport
        private var inbound: AsyncThrowingStream<Data, Error>?
        private var didPause = false

        init(base: InMemoryTransport) {
            self.base = base
            (writing, writingStarted) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
            (writeGate, allowWrite) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        }

        func connect() async throws {
            try await base.connect()
            inbound = await base.receive()
        }
        func disconnect() async { await base.disconnect() }
        func receive() -> AsyncThrowingStream<Data, Error> { inbound ?? AsyncThrowingStream { $0.finish() } }

        func send(_ data: Data) async throws {
            if !didPause {
                didPause = true
                var gate = writeGate.makeAsyncIterator()
                writingStarted.yield()
                _ = await gate.next()
            }
            try await base.send(data)
        }
    }

    @Test(arguments: [true, false])
    func anotherFrameCannotOvertakeAWriteSuspendedByPipeBackpressure(_ ordersCancellation: Bool) async throws {
        let (base, peer) = await InMemoryTransport.createConnectedPair()
        let gated = PausedFirstWrite(base: base)
        let transport = XcodeRPCTransport(base: gated, ordersToolCancellations: ordersCancellation)
        try await transport.connect()
        try await peer.connect()
        let run = Data(#"{"jsonrpc":"2.0","id":24,"method":"tools/call","params":{"name":"RunProject"}}"#.utf8)
        let other = Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)
        await transport.trackToolCall(24)
        var gate = gated.writing.makeAsyncIterator()
        let write = Task { try await transport.send(run) }
        defer { gated.allowWrite.finish() }
        _ = await gate.next()
        let unblock = Task {
            try await Task.sleep(for: .milliseconds(100))
            gated.allowWrite.yield()
        }
        try await transport.send(other)
        try await unblock.value
        try await write.value
        var received = await peer.receive().makeAsyncIterator()
        let first = try #require(try await received.next())
        let second = try #require(try await received.next())
        #expect(try JSONDecoder().decode(BridgeValue.self, from: first)["method"].string == "tools/call")
        #expect(try JSONDecoder().decode(BridgeValue.self, from: second)["method"].string == "notifications/initialized")
        await transport.disconnect()
        await peer.disconnect()
    }

    @Test func nativeRunDoesNotReadOrRequestAccessibilityPermission() throws {
        try XcodeRunAccess.requireDebuggerAccess(native: true) {
            Issue.record("Native Run queried a permission needed only for toolbar progress")
            return false
        }
        #expect(throws: BuildError.xcodeDebuggerAccess) {
            try XcodeRunAccess.requireDebuggerAccess(native: false, hasAccess: { false })
        }
        try XcodeRunAccess.requireDebuggerAccess(native: false, hasAccess: { true })
    }

    @Test func branchAndCommitChangesReuseTheAuthorizedBridgeButXcodeRestartDoesNot() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MimicXcodeConnection-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = root.appendingPathComponent("App.xcworkspace").path
        let script = root.appendingPathComponent("bridge.py")
        // This process only speaks fixture MCP. It never opens Xcode, requests permission or runs a compiler.
        try """
        # Created by Василий Маслов on 27.10.2026.
        import json, sys
        workspace = sys.argv[1]
        schema = {"type": "object", "properties": {}}
        tools = [
            {"name": "XcodeListWindows", "inputSchema": schema,
             "outputSchema": {"type": "object", "properties": {"message": {"type": "string"}}}},
            {"name": "BuildProject", "inputSchema": {"type": "object", "properties": {"tabIdentifier": {"type": "string"}}},
             "outputSchema": {"type": "object", "properties": {"buildResult": {"type": "string"}, "errors": {"type": "array"}}}}
        ]
        for line in sys.stdin:
            request = json.loads(line)
            if "id" not in request:
                continue
            method = request["method"]
            if method == "initialize":
                result = {"protocolVersion": request["params"]["protocolVersion"], "capabilities": {"tools": {}}, "serverInfo": {"name": "fixture", "version": "1"}}
            elif method == "tools/list":
                result = {"tools": tools}
            elif method == "tools/call":
                result = {"content": [], "structuredContent": {"message": "tabIdentifier: fixture-tab, workspacePath: " + workspace}, "isError": False}
            else:
                result = {}
            print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": result}), flush=True)
        """.write(to: script, atomically: true, encoding: .utf8)

        let fixture = FixtureState()
        let connection = XcodeBuildConnection(makeBridge: {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            child.arguments = ["-u", script.path, workspace]
            fixture.children.append(child)
            return child
        }, runningXcode: { _ in fixture.processID })
        let developer = EnvironmentInspector.capture("/usr/bin/xcode-select", ["-p"]).1
        let first = ProjectContext(path: root.path, branch: "main", commit: "one", developerDirectory: developer, appleTarget: .init(path: "App.xcworkspace"))
        await connection.connect(project: first)
        try #require(connection.project == first, "Fixture handshake failed: \(connection.connectionFailure)")
        #expect(fixture.children.count == 1)
        var changed = first; changed.branch = "feature/test"; changed.commit = "two"
        await connection.connect(project: changed)
        #expect(connection.project == changed)
        #expect(fixture.children.count == 1, "A Git change created another agent and permission handshake")
        await connection.connect(project: changed)
        #expect(fixture.children.count == 1, "An explicit connection to the same workspace created another agent")
        #expect(fixture.children.first?.environment?["MCP_XCODE_SESSION_ID"] == nil)

        fixture.processID = 456
        await connection.connect(project: changed)
        #expect(connection.project == changed)
        #expect(fixture.children.count == 2, "A different Xcode process reused a stale connection")
        // Let the old bridge's termination handler arrive after the replacement is ready.
        try await Task.sleep(for: .milliseconds(150))
        #expect(connection.project == changed)
        #expect(fixture.children.last?.isRunning == true)
        await connection.disconnect()
        for _ in 0..<100 where fixture.children.contains(where: \.isRunning) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(fixture.children.allSatisfy { !$0.isRunning })
        #expect(connection.project == nil)
    }

    @MainActor private final class FixtureState {
        var processID: Int32 = 123
        var children: [Process] = []
    }

    @Test func buildDoesNotDispatchThroughAReplacementXcodeConnection() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MimicXcodeDispatch-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let dispatched = root.appendingPathComponent("dispatched")
        let script = root.appendingPathComponent("bridge.py")
        try """
        import json, sys
        workspace, dispatched = sys.argv[1:]
        schema = {"type": "object", "properties": {}}
        tools = [
            {"name": "XcodeListWindows", "inputSchema": schema,
             "outputSchema": {"type": "object", "properties": {"message": {"type": "string"}}}},
            {"name": "BuildProject", "inputSchema": {"type": "object", "properties": {"tabIdentifier": {"type": "string"}}},
             "outputSchema": {"type": "object", "properties": {"buildResult": {"type": "string"}, "errors": {"type": "array"}}}}
        ]
        for line in sys.stdin:
            request = json.loads(line)
            if "id" not in request:
                continue
            method = request["method"]
            if method == "initialize":
                result = {"protocolVersion": request["params"]["protocolVersion"], "capabilities": {"tools": {}}, "serverInfo": {"name": "fixture", "version": "1"}}
            elif method == "tools/list":
                result = {"tools": tools}
            elif request.get("params", {}).get("name") == "BuildProject":
                with open(dispatched, "w") as log:
                    log.write(workspace)
                result = {"content": [], "structuredContent": {"buildResult": "The project built successfully.", "errors": []}, "isError": False}
            else:
                result = {"content": [], "structuredContent": {"message": "tabIdentifier: fixture-tab, workspacePath: " + workspace}, "isError": False}
            print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": result}), flush=True)
        """.write(to: script, atomically: true, encoding: .utf8)
        let developer = EnvironmentInspector.capture("/usr/bin/xcode-select", ["-p"]).1
        let first = ProjectContext(path: root.path, branch: "main", commit: "one", developerDirectory: developer, appleTarget: .init(path: "First.xcworkspace"))
        let second = ProjectContext(path: root.path, branch: "main", commit: "one", developerDirectory: developer, appleTarget: .init(path: "Second.xcworkspace"))
        var workspace = first.workspace
        var pid: Int32 = 123
        let connection = XcodeBuildConnection(makeBridge: {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            child.arguments = ["-u", script.path, workspace, dispatched.path]
            return child
        }, runningXcode: { _ in pid })
        await connection.connect(project: first)
        try #require(connection.project == first && connection.supports(.build), "Fixture handshake failed: \(connection.connectionFailure)")
        let parameters = BuildParameters(backend: .xcodeMCP, configuration: "", workspaceTab: "fixture-tab")
        let record = BuildActivity(project: first, parameters: parameters, source: "Fixture")
        do {
            _ = try await connection.run(record, beforeDispatch: { validate in
                workspace = second.workspace
                pid = 456
                await connection.connect(project: second)
                try #require(connection.project == second)
                try await validate()
            }, requestStarted: { _ in }, progress: { _ in })
            Issue.record("Dispatch reached a replacement connection")
        } catch BuildError.context { }
        let target = try? String(contentsOf: dispatched, encoding: .utf8)
        #expect(target == nil)
        let replacement = BuildActivity(project: second, parameters: parameters, source: "Fixture")
        let result = try await connection.run(replacement, beforeDispatch: { try await $0() }, requestStarted: { _ in }, progress: { _ in })
        #expect(result.status == .succeeded)
        let dispatchedWorkspace = try String(contentsOf: dispatched, encoding: .utf8)
        #expect(dispatchedWorkspace == second.workspace)
        await connection.disconnect()
    }
}
