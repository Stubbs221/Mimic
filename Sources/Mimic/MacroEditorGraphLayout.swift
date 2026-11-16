//
//  MacroEditorGraphLayout.swift
//  Mimic
//
//  Created by Василий Маслов on 16.11.2026.
import CoreGraphics
import Foundation

/// Lays out a sequence of freely positioned editor cards. The array order is the run order.
struct MacroEditorGraphLayout {
    static let cardSize = CGSize(width: 132, height: 68)
    static let insertSize = CGSize(width: 32, height: 28)
    private static let clearance: CGFloat = 4
    // Keep a visible connector on each side of the insertion control in the default row.
    static let columnSpacing = cardSize.width + insertSize.width + 2 * (clearance + 8)

    struct Segment: Equatable {
        let start: CGPoint
        let end: CGPoint

        var length: CGFloat { hypot(end.x - start.x, end.y - start.y) }

        func point(_ fraction: CGFloat) -> CGPoint {
            CGPoint(x: start.x + (end.x - start.x) * fraction,
                    y: start.y + (end.y - start.y) * fraction)
        }

        /// The portion of this segment inside a rect, in the segment's 0...1 coordinates.
        func range(inside rect: CGRect) -> ClosedRange<CGFloat>? {
            var first: CGFloat = 0
            var last: CGFloat = 1
            for (origin, delta, low, high) in [
                (start.x, end.x - start.x, rect.minX, rect.maxX),
                (start.y, end.y - start.y, rect.minY, rect.maxY)
            ] {
                if delta == 0 {
                    if origin < low || origin > high { return nil }
                    continue
                }
                let a = (low - origin) / delta
                let b = (high - origin) / delta
                first = max(first, min(a, b))
                last = min(last, max(a, b))
                if first > last { return nil }
            }
            return first...last
        }

        func excluding(_ rects: [CGRect]) -> [Segment] {
            var cursor: CGFloat = 0
            var visible: [Segment] = []
            let blocked = rects.compactMap { range(inside: $0) }.sorted { $0.lowerBound < $1.lowerBound }
            for range in blocked {
                if cursor < range.lowerBound {
                    visible.append(Segment(start: point(cursor), end: point(range.lowerBound)))
                }
                cursor = max(cursor, range.upperBound)
            }
            if cursor < 1 { visible.append(Segment(start: point(cursor), end: end)) }
            return visible.filter { $0.length >= 1 }
        }
    }

    struct Connection {
        let insertFrame: CGRect
        let segments: [Segment]
        let arrow: [Segment]
    }

    let cards: [CGRect]
    let connections: [Connection]
    let size: CGSize

    init(centers: [CGPoint]) {
        let cards = centers.map { Self.rect(center: $0, size: Self.cardSize) }
        self.cards = cards
        var slots: [CGRect] = []
        let pairs = zip(centers, centers.dropFirst())
        for (start, end) in pairs {
            let line = Segment(start: start, end: end)
            let occupied = cards + slots
            let candidates = [0.5, 0.4, 0.6, 0.3, 0.7, 0.2, 0.8].map(line.point)
            slots.append(Self.insertionFrame(near: candidates, avoiding: occupied))
        }
        let clearance = Self.clearance
        let obstacles = cards + slots.map { $0.insetBy(dx: -clearance, dy: -clearance) }
        self.connections = zip(pairs, slots).map { pair, slot in
            let center = CGPoint(x: slot.midX, y: slot.midY)
            let outgoing = Segment(start: pair.0, end: center).excluding(obstacles)
            let incoming = Segment(start: center, end: pair.1).excluding(obstacles)
            let arrow = incoming.last.map { Self.arrow(at: $0).flatMap { $0.excluding(obstacles) } } ?? []
            return Connection(insertFrame: slot, segments: outgoing + incoming, arrow: arrow)
        }
        let frames = cards + slots
        size = CGSize(width: (frames.map(\.maxX).max() ?? 0) + 12,
                      height: (frames.map(\.maxY).max() ?? 0) + 12)
    }

    private static func rect(center: CGPoint, size: CGSize) -> CGRect {
        CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
               width: size.width, height: size.height)
    }

    private static func insertionFrame(near candidates: [CGPoint], avoiding occupied: [CGRect]) -> CGRect {
        if let slot = candidates.lazy.map({ rect(center: $0, size: insertSize) }).first(where: { slot in
            let padded = slot.insetBy(dx: -clearance, dy: -clearance)
            return !occupied.contains { $0.intersects(padded) }
        }) { return slot }

        // Reserve a free lane below occupied content when the connection passes through a dense group.
        let middle = candidates[0]
        let left = max(12, middle.x - insertSize.width / 2)
        let band = CGRect(x: left - clearance, y: 0, width: insertSize.width + clearance * 2, height: .greatestFiniteMagnitude)
        let bottom = occupied.filter { $0.intersects(band) }.map(\.maxY).max() ?? 0
        return CGRect(x: left, y: bottom + clearance * 2, width: insertSize.width, height: insertSize.height)
    }

    private static func arrow(at segment: Segment) -> [Segment] {
        let length = min(6, segment.length / 2)
        let dx = (segment.end.x - segment.start.x) / segment.length
        let dy = (segment.end.y - segment.start.y) / segment.length
        let base = CGPoint(x: segment.end.x - dx * length, y: segment.end.y - dy * length)
        return [-1.0, 1.0].map { side in
            Segment(start: CGPoint(x: base.x - dy * length * side / 2,
                                   y: base.y + dx * length * side / 2), end: segment.end)
        }
    }
}
