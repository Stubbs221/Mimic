// Created by Василий Маслов on 04.10.2026.
import Foundation

/// Xcode 26.5's mcpbridge ignores string JSON-RPC IDs. Only the wire identity is adapted.
public struct XcodeRPCIdentity: Sendable {
    private var sequence = 1_000_000
    private var originals: [Int: String] = [:]
    public init() { }
    public mutating func outgoing(_ data: Data) throws -> Data {
        try outgoingFrame(data).data
    }
    package mutating func outgoingFrame(_ data: Data) throws -> (data: Data, toolCallID: Int?, cancellationID: Int?) {
        var object = try JSONDecoder().decode([String: BridgeValue].self, from: data)
        let method = object["method"]?.string
        let numericToolCall = method == "tools/call" ? object["id"]?.integer : nil
        let cancellation = method == "notifications/cancelled" ? object["params"]?["requestId"].integer : nil
        if method != nil, let original = object["id"]?.string {
            guard originals.count < 1000 else { throw BuildError.capacity }
            sequence += 1; originals[sequence] = original; object["id"] = .number(Double(sequence))
        }
        return (try JSONEncoder().encode(object), numericToolCall, cancellation)
    }
    public mutating func incoming(_ data: Data) throws -> Data {
        try incomingFrame(data).data
    }
    package mutating func incomingFrame(_ data: Data) throws -> (data: Data, responseID: Int?) {
        var object = try JSONDecoder().decode([String: BridgeValue].self, from: data)
        let id = object["method"] == nil ? object["id"]?.integer : nil
        if let id, let original = originals.removeValue(forKey: id) {
            object["id"] = .string(original)
            return (try JSONEncoder().encode(object), nil)
        }
        return (try JSONEncoder().encode(object), id)
    }
}
