// Created by Василий Маслов on 29.10.2026.
import Foundation

/// Millisecond durations and Bézier control points consumed by both presentation adapters.
public struct PanelMotionTokens: Decodable, Sendable {
    public let disclosureMS, statusMS, enterMS, exitMS, progressMS, feedbackMS, reducedMS, geometryMS, dragGeometryMS: Double
    public let easeOut, geometryCurve: [Double]
}
