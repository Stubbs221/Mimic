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
    // Leave room for the insertion control between cards in the default row.
    static let columnSpacing = cardSize.width + insertSize.width + 2 * (clearance + 8)
    static let layoutVersion = 1
    static let padding: CGFloat = 12
    static let workspaceMargin: CGFloat = 1024

    // MARK: - Saved coordinates

    private static func origin(at index: Int) -> CGPoint {
        CGPoint(x: 105 + CGFloat(index) * columnSpacing, y: 58)
    }

    static func bounded(_ center: CGPoint) -> CGPoint {
        CGPoint(x: max(padding + cardSize.width / 2 - workspaceMargin, center.x),
                y: max(padding + cardSize.height / 2 - workspaceMargin, center.y))
    }

    static func center(of node: MacroPreviewModel.Node, at index: Int, legacy: Bool = false) -> CGPoint {
        let origin = origin(at: index)
        let x = origin.x + CGFloat(node.x)
        let y = origin.y + CGFloat(node.y)
        if legacy {
            return CGPoint(x: max(padding + cardSize.width / 2, x),
                           y: min(260, max(padding + cardSize.height / 2, y)))
        }
        return bounded(CGPoint(x: x, y: y))
    }

    static func setCenter(_ point: CGPoint, of node: inout MacroPreviewModel.Node, at index: Int) {
        let origin = origin(at: index)
        let point = bounded(point)
        node.x = Double(point.x - origin.x)
        node.y = Double(point.y - origin.y)
    }

    /// Rebase the legacy index-relative offsets when nodes are inserted or removed.
    static func rebaseCenters(in nodes: inout [MacroPreviewModel.Node], from centers: [UUID: CGPoint]) {
        for index in nodes.indices {
            if let center = centers[nodes[index].id] { setCenter(center, of: &nodes[index], at: index) }
        }
    }

    static func insertionCenter(at index: Int, among centers: [CGPoint]) -> CGPoint {
        guard let previous = centers.last, index > 0 else { return origin(at: 0) }
        let candidate: CGPoint
        if index < centers.count {
            candidate = Segment(start: centers[index - 1], end: centers[index]).point(0.5)
        } else {
            candidate = CGPoint(x: previous.x + columnSpacing, y: previous.y)
        }
        let newCard = rect(center: candidate, size: cardSize)
        let band = newCard.insetBy(dx: -clearance, dy: 0)
        let nearby = centers.map { rect(center: $0, size: cardSize) }
            .filter { $0.maxX > band.minX && $0.minX < band.maxX }
        if nearby.contains(where: { $0.insetBy(dx: -clearance, dy: -clearance).intersects(newCard) }) {
            let bottom = nearby.map(\.maxY).max() ?? newCard.maxY
            return CGPoint(x: candidate.x, y: bottom + padding + cardSize.height / 2)
        }
        return candidate
    }

    // MARK: - Connections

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
    let bounds: CGRect?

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
        self.connections = zip(pairs, slots).map { pair, slot in
            let center = CGPoint(x: slot.midX, y: slot.midY)
            // The plus is drawn over the connection. Only cards occlude the line itself.
            let outgoing = Segment(start: pair.0, end: center).excluding(cards)
            let incoming = Segment(start: center, end: pair.1).excluding(cards)
            let arrow = incoming.last.map { Self.arrow(at: $0).flatMap { $0.excluding(cards) } } ?? []
            return Connection(insertFrame: slot, segments: outgoing + incoming, arrow: arrow)
        }
        let frames = cards + slots
        bounds = frames.first.map { first in frames.dropFirst().reduce(first) { $0.union($1) } }
        size = CGSize(width: max(0, bounds?.maxX ?? 0) + Self.padding,
                      height: max(0, bounds?.maxY ?? 0) + Self.padding)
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
        let minimum = padding - workspaceMargin
        let left = max(minimum, middle.x - insertSize.width / 2)
        let band = CGRect(x: left - clearance, y: minimum, width: insertSize.width + clearance * 2,
                          height: .greatestFiniteMagnitude)
        let bottom = occupied.filter { $0.intersects(band) }.map(\.maxY).max() ?? minimum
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
