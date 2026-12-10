// Created by Василий Маслов on 04.10.2026.
import Foundation
import Logging
import MCP
import MimicCore

/// Keeps SDK request correlation intact while using Xcode's supported numeric wire IDs.
public actor XcodeRPCTransport: Transport {
    public nonisolated let logger = Logger(label: "Mimic.XcodeRPC", factory: { _ in SwiftLogNoOpLogHandler() })
    private let base: any Transport
    private let ordersToolCancellations: Bool
    private let onConnectionLoss: (@Sendable () -> Void)?
    private var identity = XcodeRPCIdentity()
    private struct TrackedRequest {
        enum WriteState { case waiting, writing, sent }
        let preservesReplyOnLoss: Bool
        var write = WriteState.waiting
        var retired = false
        var cancellationRequested = false
        var deferredCancellation: Data?
    }
    private var trackedRequests: [Int: TrackedRequest] = [:]
    private var receivedLaunchReplies: [Int: Data] = [:]
    private var writing = false
    private var writeWaiters: [CheckedContinuation<Void, any Error>] = []
    private var closed = false
    private var connectionWasLost = false
    private var reader: Task<Void, Never>?
    private let stream: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    public init(base: any Transport, ordersToolCancellations: Bool = false, onConnectionLoss: (@Sendable () -> Void)? = nil) {
        self.base = base
        self.ordersToolCancellations = ordersToolCancellations
        self.onConnectionLoss = onConnectionLoss
        let channel = AsyncThrowingStream<Data, Error>.makeStream(); stream = channel.stream; continuation = channel.continuation
    }
    public func connect() async throws {
        guard !closed else { throw MCPError.connectionClosed }
        try await base.connect()
        // Disconnect can run while the underlying transport is still opening.
        guard !closed else {
            await base.disconnect()
            throw MCPError.connectionClosed
        }
        reader = Task { [base] in
            do {
                for try await message in await base.receive() {
                    let frame = try identity.incomingFrame(message)
                    if let id = frame.responseID, let request = trackedRequests.removeValue(forKey: id),
                       request.preservesReplyOnLoss, !request.retired, request.write != .waiting {
                        receivedLaunchReplies[id] = frame.data
                    }
                    continuation.yield(frame.data)
                }
                await close(error: MCPError.connectionClosed)
            }
            catch { await close(error: error) }
        }
    }
    public func disconnect() async {
        await close(error: nil)
    }
    private func close(error: (any Error)?) async {
        guard !closed else { return }
        closed = true
        connectionWasLost = error != nil
        reader?.cancel(); reader = nil; trackedRequests.removeAll()
        let waiting = writeWaiters
        writeWaiters.removeAll()
        for waiter in waiting { waiter.resume(throwing: error ?? MCPError.connectionClosed) }
        continuation.finish(throwing: error)
        if error != nil { onConnectionLoss?() }
        await base.disconnect()
    }
    package func trackToolCall(_ id: Int, preservesReplyOnLoss: Bool = false) {
        trackedRequests[id] = TrackedRequest(preservesReplyOnLoss: preservesReplyOnLoss)
    }
    package func finishToolCall(_ id: Int) {
        receivedLaunchReplies[id] = nil
        guard var request = trackedRequests[id] else { return }
        if request.write == .waiting || request.write == .sent && request.cancellationRequested && request.deferredCancellation == nil {
            trackedRequests[id] = nil
        } else {
            // The SDK can finish its local waiter before its cancellation notification reaches the wire.
            request.retired = true
            trackedRequests[id] = request
        }
    }
    package func awaitToolCall(_ request: RequestContext<CallTool.Result>) async throws -> CallTool.Result {
        do { return try await request.value }
        catch {
            // EOF may disconnect the SDK before its consumer drains a completed RunProject reply.
            guard connectionWasLost, case let .number(id) = request.requestID,
                  let data = receivedLaunchReplies.removeValue(forKey: id),
                  let response = try? JSONDecoder().decode(Response<CallTool>.self, from: data) else { throw error }
            return try response.result.get()
        }
    }
    public func send(_ data: Data) async throws {
        guard !closed else { throw MCPError.connectionClosed }
        let frame = try identity.outgoingFrame(data)
        let cancellationID = ordersToolCancellations ? frame.cancellationID : nil
        let toolCallID = ordersToolCancellations ? frame.toolCallID : nil
        if let id = cancellationID {
            guard var request = trackedRequests[id], !request.cancellationRequested else { return }
            request.cancellationRequested = true
            request.deferredCancellation = frame.data
            trackedRequests[id] = request
            // The request's writer sends the queued advisory after the full request reaches the wire.
            if request.write != .sent { return }
        }
        // StdioTransport can suspend after writing only part of a JSON frame.
        if writing {
            try await withCheckedThrowingContinuation { writeWaiters.append($0) }
        } else {
            writing = true
        }
        defer {
            if writeWaiters.isEmpty { writing = false }
            else { writeWaiters.removeFirst().resume() }
        }
        guard !closed else { throw MCPError.connectionClosed }
        if let id = cancellationID {
            try await writeDeferredCancellation(id)
            return
        }
        try Task.checkCancellation()
        if let id = toolCallID {
            // The SDK writes in another task. A retired request must not start later.
            guard var request = trackedRequests[id], request.write == .waiting else { throw CancellationError() }
            request.write = .writing
            trackedRequests[id] = request
        }
        try await writeFrame(frame.data)
        if let id = toolCallID, var request = trackedRequests[id] {
            request.write = .sent
            trackedRequests[id] = request
            try await writeDeferredCancellation(id)
        }
    }
    private func writeDeferredCancellation(_ id: Int) async throws {
        guard var request = trackedRequests[id], let cancellation = request.deferredCancellation else { return }
        request.deferredCancellation = nil
        trackedRequests[id] = request.retired ? nil : request
        try await writeFrame(cancellation)
    }
    private func writeFrame(_ data: Data) async throws {
        do { try await base.send(data) }
        catch {
            // A failed write may already have sent a partial frame.
            await close(error: error)
            throw error
        }
    }
    public func receive() -> AsyncThrowingStream<Data, Error> { stream }
}
