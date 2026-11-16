//
//  SimulatorTouch.swift
//  MimicCore
//
//  Created by Василий Маслов on 08.10.2026.
import Foundation

/// App-only single-contact input. A geometry grant belongs to one viewer and is
/// invalidated by cancellation, device/session replacement or rotation.
public struct SimulatorTouchEvent: Sendable {
    public enum Phase: String, Sendable { case down, move, up, cancel, heartbeat }
    /// An optional first wheel movement may accompany its contact down.
    private struct Point: Sendable {
        let x: Double
        let y: Double
    }
    public let sessionID: UUID
    public let generation: UUID
    public let gestureID: UUID
    public let sequence: UInt64
    public let phase: Phase
    public let x: Double
    public let y: Double
    public let timestamp: Double
    private let firstMove: Point?

    public init(_ value: BridgeValue) throws {
        let required: Set<String> = ["sessionID", "generation", "gestureID", "sequence", "phase", "x", "y", "timestamp"]
        guard let fields = value.object,
              Set(fields.keys).subtracting(["firstMove"]) == required,
              let session = value["sessionID"].string.flatMap(UUID.init(uuidString:)),
              let generation = value["generation"].string.flatMap(UUID.init(uuidString:)),
              let gesture = value["gestureID"].string.flatMap(UUID.init(uuidString:)),
              let phase = value["phase"].string.flatMap(Phase.init(rawValue:)),
              case let .number(sequence) = value["sequence"], sequence >= 1, sequence <= 9_007_199_254_740_991, sequence.rounded(.down) == sequence,
              case let .number(x) = value["x"], x.isFinite, x >= 0,
              case let .number(y) = value["y"], y.isFinite, y >= 0,
              case let .number(timestamp) = value["timestamp"], timestamp.isFinite, timestamp >= 0 else { throw AppleSimulatorError.arguments }
        sessionID = session; self.generation = generation; gestureID = gesture
        self.sequence = UInt64(sequence); self.phase = phase; self.x = x; self.y = y; self.timestamp = timestamp
        if let move = fields["firstMove"] {
            guard phase == .down, sequence == 1, let point = move.object, Set(point.keys) == ["x", "y"],
                  case let .number(moveX) = move["x"], moveX.isFinite, moveX >= 0,
                  case let .number(moveY) = move["y"], moveY.isFinite, moveY >= 0,
                  moveX != x || moveY != y else { throw AppleSimulatorError.arguments }
            firstMove = Point(x: moveX, y: moveY)
        } else {
            firstMove = nil
        }
    }

    /// The framebuffer is physically portrait; the panel displays the oriented
    /// image. Invert that display transform before passing points to DTUHID.
    public func physicalPoint(width: Double, height: Double, orientation: String) throws -> (x: Double, y: Double) {
        try Self.physicalPoint(x: x, y: y, width: width, height: height, orientation: orientation)
    }

    /// Validate the second point before admitting either event to the helper.
    public func physicalFirstMove(width: Double, height: Double, orientation: String) throws -> (x: Double, y: Double)? {
        guard let firstMove else { return nil }
        return try Self.physicalPoint(x: firstMove.x, y: firstMove.y, width: width, height: height, orientation: orientation)
    }

    private static func physicalPoint(x: Double, y: Double, width: Double, height: Double, orientation: String) throws -> (x: Double, y: Double) {
        guard width > 0, height > 0, x < width, y < height else { throw AppleSimulatorError.arguments }
        switch orientation {
        case "portrait": return (x, y)
        case "portraitUpsideDown": return (max(0, width - x - 0.001), max(0, height - y - 0.001))
        case "landscapeLeft": return (max(0, height - y - 0.001), x)
        case "landscapeRight": return (y, max(0, width - x - 0.001))
        default: throw AppleSimulatorError.arguments
        }
    }
}
