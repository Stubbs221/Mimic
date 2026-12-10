//
//  PanelDrag.swift
//  Mimic
//
//  Created by Василий Маслов on 06.10.2026.
import AppKit
import Combine
import SwiftUI
import MimicCore
import os

/// Publishes at most one changed geometry snapshot per layout pass, never one Task per card per tick.
@MainActor final class PanelFrameStore: ObservableObject {
    @Published private(set) var snapshot: [String: CGRect] = [:]
    struct Change: Sendable { let old: [String: CGRect]; let next: [String: CGRect]; let rows: [PanelLayoutRow] }
    /// Input reactions receive committed geometry without subscribing the entire grid to every layout.
    let changes = PassthroughSubject<Change, Never>()
    private struct Pending: Sendable {
        var frames: [String: CGRect] = [:]
        var rows: [PanelLayoutRow] = []
        var dragging: PanelBlockKind?
        var scheduled = false
    }
    private var committedRows: [PanelLayoutRow] = []
    private nonisolated let buffer = OSAllocatedUnfairLock(initialState: Pending())
    nonisolated var logical: [String: CGRect] { buffer.withLock { $0.frames } }
    /// Frames may only be paired with the layout pass that measured them.
    nonisolated var geometry: (frames: [String: CGRect], rows: [PanelLayoutRow], dragging: PanelBlockKind?) {
        buffer.withLock { ($0.frames, $0.rows, $0.dragging) }
    }
    // SwiftUI may measure off the main actor. Only the eventual observation belongs to the UI actor.
    nonisolated func record(_ frames: [String: CGRect], rows: [PanelLayoutRow] = [], dragging: PanelBlockKind? = nil) {
        let publish = buffer.withLock { pending in
            let changed = pending.frames != frames || pending.rows != rows
            pending.dragging = dragging
            guard changed else { return false }
            pending.frames = frames
            pending.rows = rows
            guard !pending.scheduled else { return false }
            pending.scheduled = true
            return true
        }
        guard publish else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let value = buffer.withLock { pending in pending.scheduled = false; return (pending.frames, pending.rows) }
            let next = value.0
            if snapshot != next || committedRows != value.1 {
                let old = snapshot
                snapshot = next; committedRows = value.1
                changes.send(Change(old: old, next: next, rows: value.1))
            }
        }
    }
}

/// Marks hosted controls whose accessibility hit test can return only the hosting container.
/// The transparent marker never receives mouse events itself.
struct PanelControlRegion: NSViewRepresentable {
    final class MarkerView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        static func contains(_ point: NSPoint, in view: NSView) -> Bool {
            guard !view.isHidden else { return false }
            if view is MarkerView, view.bounds.intersection(view.visibleRect).contains(view.convert(point, from: nil)) { return true }
            return view.subviews.contains { contains(point, in: $0) }
        }
    }

    func makeNSView(context: Context) -> MarkerView { MarkerView() }
    func updateNSView(_ nsView: MarkerView, context: Context) {}
}

/// Only the disclosure button may bypass control exclusion; nearby controls retain their own events.
struct PanelDragHeaderRegion: NSViewRepresentable {
    final class MarkerView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        static func contains(_ point: NSPoint, in view: NSView) -> Bool {
            guard !view.isHidden else { return false }
            if view is MarkerView, view.bounds.intersection(view.visibleRect).contains(view.convert(point, from: nil)) { return true }
            return view.subviews.contains { contains(point, in: $0) }
        }
    }
    func makeNSView(context: Context) -> MarkerView { MarkerView() }
    func updateNSView(_ nsView: MarkerView, context: Context) {}
}

/// A press becomes a drag once the pointer moves, regardless of how long it was held.
struct PanelDragGesture {
    enum Phase: Equatable { case idle, waiting, dragging, cancelled }
    static let activationDistance: CGFloat = 4

    private(set) var phase: Phase = .idle
    private(set) var origin = CGPoint.zero
    var ownsPress: Bool { phase != .idle }

    mutating func press(at point: CGPoint) {
        guard phase == .idle else { return }
        origin = point
        phase = .waiting
    }

    /// Returns true exactly once, on the movement that lifts the card.
    mutating func move(to point: CGPoint) -> Bool {
        guard phase == .waiting, hypot(point.x - origin.x, point.y - origin.y) >= Self.activationDistance else { return false }
        phase = .dragging
        return true
    }

    mutating func release() -> (drop: Bool, click: Bool) {
        let result = (phase == .dragging, phase == .waiting)
        self = Self()
        return result
    }

    mutating func cancel() { if ownsPress { phase = .cancelled } }
}

/// FLIP size correction runs independently of direct pointer placement and can be retargeted.
struct PanelDragMorph {
    let from: CGSize
    let to: CGSize
    let started: TimeInterval
    let duration: TimeInterval
    func scale(at time: TimeInterval) -> CGSize {
        let progress = duration > 0 ? MimicMotionPolicy.fraction((time - started) / duration, geometry: true) : 1
        return CGSize(width: (from.width + (to.width - from.width) * progress) / max(1, to.width),
                      height: (from.height + (to.height - from.height) * progress) / max(1, to.height))
    }
}

// MARK: - Logical targets

/// Hit testing uses one set of collapsed measurements throughout a drag. Animated cards are
/// output only, so their movement cannot move a destination away from the pointer.
struct PanelDragGeometry {
    struct Cell { let row: UUID; let slot: Int; let frame: CGRect }
    struct Drop: Equatable {
        let target: PanelInsertionTarget
        let size: PanelBlockSize
        var miniSlot: Int? = nil
    }

    private struct Row {
        let id: UUID
        let size: PanelBlockSize
        let frame: CGRect
        let cells: [Cell]
    }

    private let rows: [Row]
    private let width: CGFloat

    init(rows: [PanelLayoutRow], cells: [Cell]) {
        let byRow = Dictionary(grouping: cells, by: \.row)
        self.rows = rows.compactMap { row in
            guard let cells = byRow[row.id], !cells.isEmpty else { return nil }
            return Row(id: row.id, size: row.size, frame: cells.reduce(.null) { $0.union($1.frame) }, cells: cells)
        }
        width = cells.map(\.frame.maxX).max() ?? 0
    }

    /// A row's interior accepts its existing Mini slots or a move at the source size.
    /// The gaps, including the edge of either neighbouring row, select a new row's size.
    func drop(at point: CGPoint, sourceSize: PanelBlockSize, miniOnly: Bool) -> Drop? {
        guard let last = rows.last, width > 0, (0...width).contains(point.x),
              (0...(last.frame.maxY + 32)).contains(point.y) else { return nil }
        let edge: CGFloat = 8
        let half = point.x < width / 2 ? 0 : 1
        let boundary = rows.firstIndex { point.y < $0.frame.maxY - edge }
        if let index = boundary, point.y > rows[index].frame.minY + edge {
            let row = rows[index]
            if row.size == .mini, let cell = row.cells.min(by: { distance(point, to: $0.frame) < distance(point, to: $1.frame) }) {
                return Drop(target: .slot(row: row.id, slot: cell.slot), size: .mini)
            }
            let before = point.y < row.frame.midY ? row.id : nextRow(after: index)
            return Drop(target: .boundary(before: before), size: sourceSize, miniSlot: sourceSize == .mini ? half : nil)
        }
        let sideInset = width * PanelDesignTokens.shared.metric(.dragMiniZonePercent) / 100
        let size: PanelBlockSize = miniOnly || point.x <= sideInset || point.x >= width - sideInset ? .mini : .full
        return Drop(target: .boundary(before: boundary.map { rows[$0].id }), size: size, miniSlot: size == .mini ? half : nil)
    }

    private func nextRow(after index: Int) -> UUID? {
        rows.indices.contains(index + 1) ? rows[index + 1].id : nil
    }

    private func distance(_ point: CGPoint, to frame: CGRect) -> CGFloat {
        hypot(max(frame.minX - point.x, 0, point.x - frame.maxX), max(frame.minY - point.y, 0, point.y - frame.maxY))
    }
    static func scrollSpeed(y: CGFloat, height: CGFloat) -> CGFloat {
        if y < 48 { return -400 * min(1, max(0, (48 - y) / 48)) }
        if y > height - 48 { return 400 * min(1, max(0, (y - height + 48) / 48)) }
        return 0
    }
}

// MARK: - Native event ownership

/// A scoped event bridge consumes only eligible card presses. Controls keep AppKit/SwiftUI tracking;
/// short surface clicks invoke the existing disclosure, while a captured drag follows window events.
struct PanelDragBridge: NSViewRepresentable {
    struct Candidate { let block: PanelBlockKind }
    let cancellationID: Int
    let enabled: Bool
    let candidate: (CGPoint) -> Candidate?
    let click: (PanelBlockKind) -> Void
    let lift: (PanelBlockKind, CGPoint, CGPoint, TimeInterval) -> Void
    let move: (CGPoint, CGPoint, TimeInterval, Bool) -> Void
    let end: (CGPoint, CGPoint, TimeInterval) -> Void
    let cancel: () -> Void
    func makeNSView(context: Context) -> TrackingView { TrackingView(callbacks: self) }
    func updateNSView(_ view: TrackingView, context: Context) {
        if !enabled || view.callbacks.cancellationID != cancellationID { view.abort() }
        view.callbacks = self
    }
    static func dismantleNSView(_ view: TrackingView, coordinator: ()) { view.stop() }

    @MainActor final class TrackingView: NSView {
        var callbacks: PanelDragBridge
        private var gesture = PanelDragGesture()
        private var selected: Candidate?
        private var monitor: Any?
        private var timer: Timer?
        private var resignObserver: NSObjectProtocol?
        private var windowPoint = CGPoint.zero
        private var lastTick: TimeInterval = 0
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        init(callbacks: PanelDragBridge) {
            self.callbacks = callbacks; super.init(frame: .zero)
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .keyDown]) { [weak self] event in
                guard let self else { return event }; return self.receive(event)
            }
            resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.abort() }
            }
        }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { abort() }
        }
        func stop() {
            abort()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver); self.resignObserver = nil }
        }
        func receive(_ event: NSEvent) -> NSEvent? {
            guard callbacks.enabled, let window, event.window === window else { return event }
            let now = ProcessInfo.processInfo.systemUptime
            if event.type == .keyDown {
                if event.keyCode == 53 && gesture.ownsPress {
                    let dragging = gesture.phase == .dragging
                    gesture.cancel()
                    selected = nil
                    timer?.invalidate()
                    timer = nil
                    if dragging { callbacks.cancel() }
                    return nil
                }
                return event
            }
            windowPoint = event.locationInWindow
            let point = convert(windowPoint, from: nil)
            switch event.type {
            case .leftMouseDown:
                BootstrapTerminalActivation.EventView.clearSelection(outside: event)
                guard !gesture.ownsPress, isVisible(point), let item = callbacks.candidate(point) else { return event }
                let header = window.contentView.map { PanelDragHeaderRegion.MarkerView.contains(event.locationInWindow, in: $0) } == true
                guard header || !isControl(at: event.locationInWindow) else { return event }
                // This press is consumed before the application's ordinary click monitor can see it.
                (window as? MimicPopover)?.releaseTextInputFocus(for: event)
                selected = item
                gesture.press(at: windowPoint)
            case .leftMouseDragged:
                guard gesture.ownsPress else { return event }
                if gesture.move(to: windowPoint), let selected {
                    callbacks.lift(selected.block, convert(gesture.origin, from: nil), windowPoint, now)
                    lastTick = now
                    timer = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { [weak self] _ in
                        MainActor.assumeIsolated { self?.tick() }
                    }
                }
                if gesture.phase == .dragging { callbacks.move(point, windowPoint, now, isVisible(point)) }
            case .leftMouseUp:
                guard gesture.ownsPress else { return event }
                let result = gesture.release(); timer?.invalidate(); timer = nil
                if result.drop { if isVisible(point) { callbacks.end(point, windowPoint, now) } else { callbacks.cancel() } }
                else if result.click, isVisible(point), let selected { callbacks.click(selected.block) }
                selected = nil
            default: return event
            }
            return nil
        }
        private func tick() {
            guard callbacks.enabled, let window, window.isVisible, NSEvent.pressedMouseButtons & 1 != 0 else { abort(); return }
            let now = ProcessInfo.processInfo.systemUptime, elapsed = min(0.05, now - lastTick); lastTick = now
            var point = convert(windowPoint, from: nil)
            if let scroll = enclosingScrollView, let document = scroll.documentView {
                let clip = scroll.contentView, pointer = clip.convert(windowPoint, from: nil), visible = clip.bounds
                let y = document.isFlipped ? pointer.y - visible.minY : visible.maxY - pointer.y
                let speed = PanelDragGeometry.scrollSpeed(y: y, height: visible.height)
                let direction: CGFloat = document.isFlipped ? 1 : -1
                let offset = min(max(0, document.bounds.height - visible.height), max(0, visible.minY + speed * elapsed * direction))
                if offset != visible.minY { clip.scroll(to: CGPoint(x: visible.minX, y: offset)); scroll.reflectScrolledClipView(clip) }
                point = convert(windowPoint, from: nil)
            }
            callbacks.move(point, windowPoint, now, isVisible(point))
        }
        private func isVisible(_ point: CGPoint) -> Bool {
            guard bounds.insetBy(dx: 0, dy: -32).contains(point) else { return false }
            if let clip = enclosingScrollView?.contentView { return clip.bounds.contains(clip.convert(point, from: self)) }
            return visibleRect.insetBy(dx: 0, dy: -32).contains(point)
        }
        private func isControl(at point: CGPoint) -> Bool {
            guard let window else { return true }
            if let root = window.contentView, PanelControlRegion.MarkerView.contains(point, in: root) { return true }
            let screen = window.convertPoint(toScreen: point)
            var item = window.contentView?.accessibilityHitTest(screen) as? NSAccessibilityProtocol
            let blocked: Set<NSAccessibility.Role> = [.button, .menuButton, .popUpButton, .comboBox, .textField, .textArea, .checkBox, .radioButton, .slider, .link, .table, .outline]
            for _ in 0..<16 {
                guard let current = item else { break }
                if let role = current.accessibilityRole(), blocked.contains(role) { return true }
                item = current.accessibilityParent() as? NSAccessibilityProtocol
            }
            // Native controls are also excluded when a hosted accessibility tree is unavailable.
            var view = window.contentView?.hitTest(window.contentView?.convert(point, from: nil) ?? point)
            while let current = view { if current is NSControl || current is NSTextView { return true }; view = current.superview }
            return false
        }
        func abort() {
            if gesture.ownsPress { callbacks.cancel() }
            gesture = PanelDragGesture(); selected = nil; timer?.invalidate(); timer = nil
        }
    }
}

// MARK: - Category surfaces

struct PanelCardPalette {
    static func native(_ block: PanelBlockKind) -> NSColor {
        let hex: Int = switch block {
        case .bootstrap: 0x4F7CAC
        case .builds: 0x7166A5
        case .ci, .uiTests, .qualityGates, .beta: 0x768D60
        case .simulators: 0x4F8D9E
        case .ai: 0x9675A3
        default: 0x438B82
        }
        return NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
    static func color(_ block: PanelBlockKind) -> Color { Color(nsColor: native(block)) }
}

struct PanelCardBackground: ViewModifier {
    private var theme = MimicTheme()
    let block: PanelBlockKind
    var cornerScale: CGFloat = 1
    var usesUsageCardFrame = false
    var hasRetroCaption = false
    @Environment(\.colorScheme) private var scheme
    private var accessibility = MimicAccessibility()
    private var resolvedFill: NSColor {
        var fill = NSColor.controlBackgroundColor
        NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            fill = NSColor.controlBackgroundColor.blended(withFraction: scheme == .dark ? 0.10 : 0.06, of: PanelCardPalette.native(block)) ?? .controlBackgroundColor
        }
        return fill
    }
    func body(content: Content) -> some View {
        let fill = MimicTheme.native("surface", dark: scheme == .dark)
        content.background {
            if self.usesUsageCardFrame {
                let shape = RoundedRectangle(cornerRadius: theme.retro ? 0 : theme.cardRadius)
                shape.fill(theme.color(.surface)).overlay(shape.strokeBorder(theme.color(.line), lineWidth: 1))
            } else if theme.retro {
                NativeRetroArtwork(appearance: theme.appearance, kind: hasRetroCaption ? .windowFrame : .frame)
            }
            else { RoundedRectangle(cornerRadius: theme.cardRadius * cornerScale, style: .circular).fill(Color(nsColor: fill)) }
        }
            .shadow(color: .black.opacity(!theme.retro ? 0.035 : 0), radius: 10, y: 5)
            .overlay {
                if !theme.retro || accessibility.increasedContrast {
                    let tint = Color.primary.opacity(accessibility.increasedContrast ? 0.45 : 0)
                    if hasRetroCaption && theme.appearance == .windowsXP {
                        UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8, style: .circular)
                            .strokeBorder(tint, lineWidth: 1)
                    } else {
                        RoundedRectangle(cornerRadius: theme.cardRadius * cornerScale, style: .circular)
                            .strokeBorder(tint, lineWidth: 1)
                    }
                }
            }
    }
}
