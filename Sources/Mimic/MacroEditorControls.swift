//
//  MacroEditorControls.swift
//  Mimic
//
//  Created by Василий Маслов on 02.12.2026.
import AppKit
import MimicCore
import SwiftUI

// MARK: - Appearance picker

extension MacroLauncherAppearance.Tone {
    var previewTitle: String {
        switch self {
        case .lavender: "Лаванда"
        case .teal: "Бирюза"
        case .amber: "Янтарь"
        case .blue: "Голубой"
        case .rose: "Розовый"
        case .olive: "Оливковый"
        case .peach: "Персик"
        case .green: "Зелёный"
        case .indigo: "Индиго"
        case .pink: "Пудровый"
        }
    }
}

struct MacroEditorAppearancePicker: View {
    static let width: CGFloat = 324
    private static let emojis = ["🚀", "⚡", "🧪", "🛠️", "📦", "✅", "🔀", "🔍", "🧩", "📱", "🐞", "🎯"]

    @Binding var appearance: MacroLauncherAppearance
    let showSystemPicker: () -> Void
    private var theme = MimicTheme()

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Эмодзи").mimicFont(.caption, weight: .semibold)
                LazyVGrid(columns: columns(6), spacing: 3) {
                    ForEach(Self.emojis, id: \.self) { emoji in
                        let selected = emoji == appearance.emoji
                        choice(emoji, selected: selected, identifier: "macro.editor.emoji." + emoji) {
                            select(emoji: emoji, tone: appearance.tone)
                        } label: {
                            Text(emoji).font(.system(size: 15))
                        }
                    }
                }
                Button("Другие эмодзи…", action: showSystemPicker)
                    .buttonStyle(MimicAuxiliaryButtonStyle())
                    .accessibilityIdentifier("macro.editor.emoji.system")
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Цвет плитки").mimicFont(.caption, weight: .semibold)
                LazyVGrid(columns: columns(5), spacing: 3) {
                    ForEach(MacroLauncherAppearance.Tone.allCases, id: \.self) { tone in
                        let selected = tone == appearance.tone
                        choice(tone.previewTitle, selected: selected, identifier: "macro.editor.color." + tone.rawValue) {
                            select(emoji: appearance.emoji, tone: tone)
                        } label: {
                            Rectangle().fill(Color(nsColor: NativeRetro.rgb(tone.previewRGB)))
                                .overlay {
                                    if selected {
                                        Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(Color.black.opacity(0.75))
                                    }
                                }
                                .frame(width: 20, height: 20)
                                .clipShape(RoundedRectangle(cornerRadius: theme.retro ? 0 : 4))
                        }
                    }
                }
            }
        }
        .padding(10)
        .frame(width: Self.width, alignment: .leading)
    }

    private func columns(_ count: Int) -> [GridItem] {
        Array(repeating: GridItem(.fixed(24), spacing: 3), count: count)
    }

    private func choice<Label: View>(_ name: String, selected: Bool, identifier: String, action: @escaping () -> Void,
                                     @ViewBuilder label: () -> Label) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.retro ? 0 : 5)
        return Button(action: action) {
            label()
                .accessibilityHidden(true)
                .frame(width: 24, height: 24)
                .background(theme.color(selected ? .accentSoft : .surface), in: shape)
                .overlay {
                    shape.strokeBorder(theme.color(.accent).opacity(selected ? 1 : 0)).allowsHitTesting(false)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    private func select(emoji: String, tone: MacroLauncherAppearance.Tone) {
        if let selected = try? MacroLauncherAppearance(emoji: emoji, tone: tone) {
            appearance = selected
        }
    }
}

/// Character Viewer delivers the selection through the AppKit text input responder.
struct MacroEditorEmojiInput: NSViewRepresentable {
    let request: UUID?
    let insert: (String) -> Void
    let cancel: () -> Void

    func makeNSView(context: Context) -> Receiver {
        let receiver = Receiver(frame: .zero)
        receiver.setAccessibilityElement(false)
        receiver.drawsBackground = false
        return receiver
    }

    func updateNSView(_ view: Receiver, context: Context) {
        view.accept = insert
        view.cancel = cancel
        guard view.request != request else { return }
        view.request = request
        if let request {
            // Present after the emoji and color popover has released focus to its sheet.
            DispatchQueue.main.async { [weak view] in
                guard let view, view.request == request else { return }
                guard let window = view.window else {
                    view.cancel()
                    return
                }
                NSApp.activate()
                window.makeKey()
                guard window.makeFirstResponder(view) else {
                    view.cancel()
                    return
                }
                NSApp.orderFrontCharacterPalette(view)
            }
        } else if let window = view.window, window.firstResponder === view {
            window.makeFirstResponder(nil)
        }
    }

    final class Receiver: NSTextView {
        var request: UUID?
        var accept: (String) -> Void = { _ in }
        var cancel: () -> Void = {}

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func insertText(_ insertString: Any, replacementRange: NSRange) {
            guard request != nil else { return }
            if let emoji = insertString as? String { accept(emoji) }
            else if let emoji = insertString as? NSAttributedString { accept(emoji.string) }
        }

        override func keyDown(with event: NSEvent) {
            // User typing in the sheet ends the palette session instead of editing the icon.
            cancel()
        }
    }
}

// MARK: - Graph input and background

/// Uses AppKit magnification so the visible rect and pointer use the same document coordinates.
@MainActor final class MacroEditorViewport: ObservableObject {
    private static let levels: [CGFloat] = [0.5, 0.67, 0.8, 1, 1.25, 1.6, 2]
    private weak var scroll: NSScrollView?
    private weak var grid: MacroEditorGrid.GridView?
    private var observers: [NSObjectProtocol] = []
    @Published private(set) var magnification: CGFloat = 1

    var canZoomOut: Bool { magnification > Self.levels[0] }
    var canZoomIn: Bool { magnification < Self.levels[Self.levels.count - 1] }

    func attach(to scroll: NSScrollView, startingAt origin: CGPoint) {
        guard let document = scroll.documentView, document.bounds.width > 2 * MacroEditorGraphLayout.workspaceMargin else { return }
        if self.scroll === scroll {
            refreshGrid()
            return
        }
        self.scroll = scroll
        scroll.minMagnification = Self.levels[0]
        scroll.maxMagnification = Self.levels[Self.levels.count - 1]
        scroll.allowsMagnification = true
        scroll.magnification = magnification
        let notifications = NotificationCenter.default
        observers.forEach(notifications.removeObserver)
        scroll.contentView.postsBoundsChangedNotifications = true
        observers = [
            notifications.addObserver(forName: NSView.boundsDidChangeNotification,
                                      object: scroll.contentView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshGrid() }
            },
            notifications.addObserver(forName: NSScrollView.didEndLiveMagnifyNotification,
                                      object: scroll, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.finishMagnification() }
            }
        ]
        scrollTo(topLeft: origin)
    }

    func attachGrid(_ grid: MacroEditorGrid.GridView) {
        self.grid = grid
        refreshGrid()
    }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    func zoomIn() {
        if let next = Self.levels.first(where: { $0 > magnification }) { zoom(to: next) }
    }

    func zoomOut() {
        if let next = Self.levels.last(where: { $0 < magnification }) { zoom(to: next) }
    }

    func center(on point: CGPoint) {
        guard let visible = scroll?.documentVisibleRect else { return }
        scrollTo(topLeft: CGPoint(x: point.x - visible.width / 2, y: point.y - visible.height / 2))
    }

    private func zoom(to value: CGFloat) {
        guard let scroll else { return }
        let visible = scroll.contentView.bounds
        scroll.setMagnification(value, centeredAt: CGPoint(x: visible.midX, y: visible.midY))
        finishMagnification()
    }

    /// AppKit draws the live pinch through bounds notifications. Update the buttons once the gesture ends.
    private func finishMagnification() {
        guard let scroll else { return }
        magnification = min(scroll.maxMagnification, max(scroll.minMagnification, scroll.magnification))
        refreshGrid()
    }

    private func scrollTo(topLeft point: CGPoint) {
        guard let scroll, let document = scroll.documentView else { return }
        let visible = scroll.documentVisibleRect
        let y = document.isFlipped ? point.y : document.bounds.maxY - point.y - visible.height
        document.scroll(CGPoint(x: point.x, y: y))
        refreshGrid()
    }

    private func refreshGrid() {
        guard let scroll, let document = scroll.documentView else { return }
        let visible = scroll.documentVisibleRect
        let y = document.isFlipped ? visible.minY : document.bounds.maxY - visible.maxY
        grid?.update(origin: CGPoint(x: visible.minX, y: y), magnification: scroll.magnification)
    }
}

struct MacroEditorScrollAttachment: NSViewRepresentable {
    let viewport: MacroEditorViewport
    let initialOrigin: CGPoint

    func makeNSView(context: Context) -> AttachmentView {
        let view = AttachmentView()
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: AttachmentView, context: Context) {
        view.attach = { [weak viewport] scroll in viewport?.attach(to: scroll, startingAt: initialOrigin) }
        view.scheduleAttachment()
    }

    final class AttachmentView: NSView {
        var attach: (NSScrollView) -> Void = { _ in }
        private var pending = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleAttachment()
        }

        override func layout() {
            super.layout()
            scheduleAttachment()
        }

        func scheduleAttachment() {
            guard !pending, enclosingScrollView != nil else { return }
            pending = true
            // SwiftUI must finish sizing the scroll document before we set its initial offset.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                pending = false
                if let scroll = enclosingScrollView { attach(scroll) }
            }
        }
    }
}

/// Owns a mouse press through mouse-up while SwiftUI redraws and repositions the card.
struct MacroEditorCardPointer: NSViewRepresentable {
    let click: () -> Void
    let move: (CGSize, Bool) -> Void

    func makeNSView(context: Context) -> PointerView {
        let view = PointerView()
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: PointerView, context: Context) {
        view.click = click
        view.move = move
    }

    final class PointerView: NSView {
        var click: () -> Void = {}
        var move: (CGSize, Bool) -> Void = { _, _ in }
        private var press: (window: CGPoint, document: CGPoint)?
        private var dragging = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            let point = event.locationInWindow
            press = (point, documentPoint(for: point))
            dragging = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let press else { return }
            let point = event.locationInWindow
            guard dragging || hypot(point.x - press.window.x, point.y - press.window.y) >= 4 else { return }
            dragging = true
            _ = autoscroll(with: event)
            move(translation(from: press.document, to: point), false)
        }

        override func mouseUp(with event: NSEvent) {
            guard let press else { return }
            self.press = nil
            if dragging {
                dragging = false
                move(translation(from: press.document, to: event.locationInWindow), true)
            } else if bounds.contains(convert(event.locationInWindow, from: nil)) {
                click()
            }
        }

        private func documentPoint(for windowPoint: CGPoint) -> CGPoint {
            guard let document = enclosingScrollView?.documentView else {
                return CGPoint(x: windowPoint.x, y: -windowPoint.y)
            }
            let point = document.convert(windowPoint, from: nil)
            return CGPoint(x: point.x, y: document.isFlipped ? point.y : document.bounds.maxY - point.y)
        }

        private func translation(from press: CGPoint, to point: CGPoint) -> CGSize {
            let point = documentPoint(for: point)
            return CGSize(width: point.x - press.x, height: point.y - press.y)
        }
    }
}

/// Draws only the visible part of the grid, aligned with the scroll document at every zoom.
struct MacroEditorGrid: NSViewRepresentable {
    let viewport: MacroEditorViewport
    @Environment(\.mimicPanelAppearance) private var appearance
    @Environment(\.colorScheme) private var scheme

    func makeNSView(context: Context) -> GridView {
        let view = GridView()
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: GridView, context: Context) {
        view.update(background: MimicTheme.resolved(.softSurface, appearance: appearance, dark: scheme == .dark),
                    line: MimicTheme.resolved(.accent, appearance: appearance, dark: scheme == .dark))
        viewport.attachGrid(view)
    }

    final class GridView: NSView {
        private var origin = CGPoint.zero
        private var magnification: CGFloat = 1
        private var background = NSColor.clear
        private var line = NSColor.clear
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func update(origin: CGPoint, magnification: CGFloat) {
            guard self.origin != origin || self.magnification != magnification else { return }
            self.origin = origin
            self.magnification = magnification
            needsDisplay = true
        }

        func update(background: NSColor, line: NSColor) {
            guard self.background != background || self.line != line else { return }
            self.background = background
            self.line = line
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            background.setFill()
            dirtyRect.fill()
            for (step, opacity) in [(CGFloat(16), 0.12), (CGFloat(64), 0.20)] {
                let path = NSBezierPath()
                for x in lines(from: dirtyRect.minX, to: dirtyRect.maxX, origin: origin.x, step: step) {
                    path.move(to: CGPoint(x: x, y: dirtyRect.minY))
                    path.line(to: CGPoint(x: x, y: dirtyRect.maxY))
                }
                for y in lines(from: dirtyRect.minY, to: dirtyRect.maxY, origin: origin.y, step: step) {
                    path.move(to: CGPoint(x: dirtyRect.minX, y: y))
                    path.line(to: CGPoint(x: dirtyRect.maxX, y: y))
                }
                path.lineWidth = min(1, magnification)
                line.withAlphaComponent(opacity).setStroke()
                path.stroke()
            }
        }

        private func lines(from minimum: CGFloat, to maximum: CGFloat, origin: CGFloat, step: CGFloat) -> StrideTo<CGFloat> {
            let first = (floor((origin + minimum / magnification) / step) * step - origin) * magnification
            return stride(from: first, to: maximum, by: step * magnification)
        }
    }
}
