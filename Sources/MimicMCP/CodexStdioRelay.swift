//
//  CodexStdioRelay.swift
//  MimicMCP
//
//  Created by Василий Маслов on 17.11.2026.
import Darwin
import Foundation
import MCP
import MimicCore
#if canImport(System)
import System
#else
import SystemPackage
#endif

/// Owns the Codex stdio connection and swaps only the child that serves Mimic tools.
actor CodexStdioRelay {
    static let argument = "--codex-stdio"
    static let workerArgument = "--codex-stdio-worker"
    static let reconnectTool = "reconnect_codex_plugin"
    private static let recovery = Tool(
        name: reconnectTool,
        description: "Replace the helper on this Mimic connection after an explicit request to reconnect the plugin. Wait for other Mimic tool calls to finish. Then verify get_agent_state delivery and the host tool catalogue. Codex needs mcp_tool_list_changed enabled to receive catalogue updates.",
        inputSchema: .object([
            "type": .string("object"), "properties": .object([:]), "additionalProperties": .bool(false)
        ]),
        annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false),
        _meta: .init(additionalFields: ["ui": .object(["visibility": .array([.string("model")])])])
    )

    private let executable: URL
    private let fixture: Bool
    private let sessionID = UUID().uuidString
    private let macroCatalogue = MacroCatalogueWatch()
    private var worker: Worker?
    private var tools: [Tool] = []
    private var inFlight = 0
    private var replacing = false

    init(executable: URL, fixture: Bool) {
        self.executable = executable
        self.fixture = fixture
    }

    // MARK: - Host connection

    func run() async throws {
        // A child can exit between writing a request and detecting EOF. Keep the host pipe open.
        signal(SIGPIPE, SIG_IGN)
        if let initial = try? await Worker.start(executable: executable, sessionID: sessionID, fixture: fixture) {
            worker = initial
            tools = initial.tools
        }
        let server = Server(name: "mimic", version: worker?.version ?? MimicVersion.version,
                            instructions: worker?.instructions,
                            capabilities: .init(resources: .init(listChanged: true), tools: .init(listChanged: true)))
        await server.withMethodHandler(ListTools.self) { _ in
            await .init(tools: self.catalogue())
        }
        await server.withMethodHandler(ListResources.self) { params in
            try await self.forward(ListResources.request(params))
        }
        await server.withMethodHandler(ReadResource.self) { params in
            try await self.forward(ReadResource.request(params))
        }
        await server.withMethodHandler(CallTool.self) { [weak server] params in
            if params.name == Self.reconnectTool {
                guard params.arguments?.isEmpty != false else { throw MCPError.invalidParams("Unexpected reconnect arguments") }
                guard let server else { throw MCPError.internalError("Mimic connection closed") }
                return try await self.reconnect(server: server)
            }
            return try await self.forward(CallTool.request(params))
        }
        do {
            try await server.start(transport: MimicInitializationTransport())
            let watcher = fixture ? nil : Task { await macroCatalogue.run(server: server) }
            defer { watcher?.cancel() }
            await server.waitUntilCompleted()
        } catch {
            await close()
            throw error
        }
        await close()
    }

    private func catalogue() async -> [Tool] { await macroCatalogue.tools(tools + [Self.recovery]) }

    private func forward<M: MCP.Method>(_ request: Request<M>) async throws -> M.Result {
        guard !replacing else { throw MCPError.internalError("Mimic helper reconnect in progress") }
        guard let worker, worker.process.isRunning else {
            throw MCPError.internalError("Mimic helper unavailable. Call reconnect_codex_plugin before further actions.")
        }
        inFlight += 1
        defer { inFlight -= 1 }
        let client = worker.client
        let context = try await client.send(request)
        return try await withTaskCancellationHandler {
            try await context.value
        } onCancel: {
            // Cancels observation, not the native operation. Recovery never replays a forwarded call.
            Task { try? await client.cancelRequest(context.requestID) }
        }
    }

    // MARK: - Worker replacement

    private func reconnect(server: Server) async throws -> CallTool.Result {
        guard inFlight == 0, !replacing else { return try Self.result("busy", notified: false, failed: true) }
        replacing = true
        defer { replacing = false }
        let candidate: Worker
        do {
            candidate = try await Worker.start(executable: executable, sessionID: sessionID, fixture: fixture)
        } catch {
            return try Self.result("helperLaunchFailed", notified: false, failed: true)
        }
        let previous = worker
        worker = candidate
        tools = candidate.tools
        await previous?.stop()
        do {
            try await server.notify(ToolListChangedNotification.message())
        } catch {
            return try Self.result("helperReloaded", notified: false, failed: true)
        }
        try? await server.notify(ResourceListChangedNotification.message())
        return try Self.result("helperReloaded", notified: true, failed: false)
    }

    private static func result(_ status: String, notified: Bool, failed: Bool) throws -> CallTool.Result {
        let value: BridgeValue = .object([
            "status": .string(status), "catalogueNotificationSent": .bool(notified),
            "hostCatalogueVerified": .bool(false)
        ])
        return try .init(content: [.text(text: String(decoding: JSONEncoder().encode(value), as: UTF8.self),
                                         annotations: nil, _meta: nil)], structuredContent: value, isError: failed)
    }

    private func close() async {
        await worker?.stop()
        worker = nil
        if !fixture {
            _ = try? await MimicSocket.call(.init(method: "release_client_session", clientSessionID: sessionID))
        }
    }
}

// MARK: - Child stdio

private extension CodexStdioRelay {
    struct Worker: Sendable {
        let process: Process
        let client: Client
        let input: FileHandle
        let output: FileHandle
        let version: String
        let instructions: String?
        let tools: [Tool]

        static func start(executable: URL, sessionID: String, fixture: Bool) async throws -> Self {
            let input = Pipe(), output = Pipe()
            let process = Process()
            process.executableURL = executable
            process.arguments = [workerArgument, sessionID] + (fixture ? ["--fixture"] : [])
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            let client = Client(name: "Codex Mimic Relay", version: MimicVersion.version)
            process.terminationHandler = { _ in Task { await client.disconnect() } }
            try process.run()
            try? input.fileHandleForReading.close()
            try? output.fileHandleForWriting.close()

            let transport = MimicInitializationTransport(stdio: StdioTransport(
                input: FileDescriptor(rawValue: output.fileHandleForReading.fileDescriptor),
                output: FileDescriptor(rawValue: input.fileHandleForWriting.fileDescriptor)
            ))
            let timeout = Task {
                try await Task.sleep(for: .seconds(5))
                await client.disconnect()
            }
            defer { timeout.cancel() }
            do {
                let info = try await client.connect(transport: transport)
                let catalogue = try await client.listTools()
                guard info.serverInfo.name == "mimic", process.isRunning, catalogue.nextCursor == nil,
                      catalogue.tools.contains(where: { $0.name == "get_agent_state" }),
                      !catalogue.tools.contains(where: { $0.name == reconnectTool }) else {
                    throw MimicBridgeError.invalidMessage
                }
                try Task.checkCancellation()
                return Self(process: process, client: client, input: input.fileHandleForWriting,
                            output: output.fileHandleForReading, version: info.serverInfo.version,
                            instructions: info.instructions, tools: catalogue.tools)
            } catch {
                await stop(process, client: client, input: input.fileHandleForWriting, output: output.fileHandleForReading)
                throw error
            }
        }

        func stop() async { await Self.stop(process, client: client, input: input, output: output) }

        private static func stop(_ process: Process, client: Client, input: FileHandle, output: FileHandle) async {
            await client.disconnect()
            try? input.close()
            try? output.close()
            if process.isRunning { process.terminate() }
        }
    }
}
