//
//  Views.swift
//  Mimic
//
//  Created by Василий Маслов on 01.10.2026.
import AppKit
import SwiftTerm
import SwiftUI
import MimicCore

/// History owns an independent output subscription. PTY ownership remains in TaskCoordinator.
struct TerminalContainer: NSViewRepresentable {
    @Environment(\.mimicPanelAppearance) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    let model: TaskCoordinator
    let id: UUID
    func makeCoordinator() -> TerminalDelegate { TerminalDelegate(model: self.model, id: self.id) }
    func makeNSView(context: Context) -> TerminalView {
        let terminal = TerminalView(frame: .zero)
        terminal.terminalDelegate = context.coordinator
        configure(terminal)
        terminal.backgroundOpacity = 1
        terminal.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        terminal.getTerminal().changeScrollback(10000)
        terminal.feed(byteArray: Array(self.model.replay(id: self.id))[...])
        self.model.attachTerminal(owner: context.coordinator.subscriptionID) { [weak terminal, id = self.id] task, data in
            if task == id { terminal?.feed(byteArray: Array(data)[...]) }
        }
        terminal.setAccessibilityLabel(text("terminal"))
        self.focusIfRequested(terminal, coordinator: context.coordinator)
        return terminal
    }

    func updateNSView(_ view: TerminalView, context: Context) { configure(view); self.focusIfRequested(view, coordinator: context.coordinator) }
    static func dismantleNSView(_ view: TerminalView, coordinator: TerminalDelegate) {
        view.terminalDelegate = nil
        coordinator.model.detachTerminal(owner: coordinator.subscriptionID)
    }

    private func configure(_ view: TerminalView) {
        BootstrapTerminalTheme.apply(to: view, dark: true, increasedContrast: false)
        view.nativeBackgroundColor = appearance.isRetro ? NativeRetro.color("terminal", appearance: appearance) : MimicTheme.native("terminal", dark: colorScheme == .dark)
        view.nativeForegroundColor = appearance.isRetro ? NativeRetro.color("terminalText", appearance: appearance) : MimicTheme.native("terminalText", dark: colorScheme == .dark)
    }
    private func focusIfRequested(_ view: TerminalView, coordinator: TerminalDelegate) {
        guard self.model.terminalFocusTaskID == self.id, coordinator.lastFocusRequest != self.model.terminalFocusRequest else { return }
        let request = self.model.terminalFocusRequest
        coordinator.lastFocusRequest = request
        DispatchQueue.main.async { [weak view] in
            guard self.model.terminalFocusTaskID == self.id, self.model.terminalFocusRequest == request else { return }
            view?.window?.makeFirstResponder(view)
        }
    }
}

final class TerminalDelegate: NSObject, TerminalViewDelegate {
    unowned let model: TaskCoordinator
    let id: UUID
    let subscriptionID = UUID()
    var lastFocusRequest: UUID?
    init(model: TaskCoordinator, id: UUID) { self.model = model; self.id = id }
    func sizeChanged(source _: TerminalView, newCols: Int, newRows: Int) {
        MainActor.assumeIsolated { [model, id] in model.resize(id: id, columns: newCols, rows: newRows) }
    }
    func setTerminalTitle(source _: TerminalView, title _: String) { }
    func hostCurrentDirectoryUpdate(source _: TerminalView, directory _: String?) { }
    func send(source _: TerminalView, data: ArraySlice<UInt8>) {
        // AppKit input arrives on the main thread. Admit it here rather than retaining paste
        // fragments in an unbounded backlog of MainActor tasks before the PTY budget check.
        MainActor.assumeIsolated { [model, id] in
            if !model.input(id: id, data: Data(data)) { NSSound.beep() }
        }
    }
    func scrolled(source _: TerminalView, position _: Double) { }
    func requestOpenLink(source _: TerminalView, link: String, params _: [String: String]) {
        if let url = URL(string: link), ["https", "http"].contains(url.scheme ?? "") { NSWorkspace.shared.open(url) }
    }

    func clipboardCopy(source _: TerminalView, content _: Data) { }
    func rangeChanged(source _: TerminalView, startY _: Int, endY _: Int) { }
}

// MARK: - Bootstrap terminal presentation

/// Bootstrap-only colors keep retained screens and empty states on the same surface.
enum BootstrapTerminalTheme {
    static var background: NSColor { NSColor(name: nil) { appearance in
        Self.color(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0x202833 : 0xF0F3F7)
    } }
    static var foreground: NSColor { NSColor(name: nil) { appearance in
        Self.color(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0xDCE3ED : 0x263445)
    } }
    static func color(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
    @MainActor static func apply(to view: TerminalView, dark: Bool, increasedContrast: Bool) {
        view.nativeBackgroundColor = Self.color(dark ? 0x202833 : 0xF0F3F7)
        view.nativeForegroundColor = increasedContrast ? (dark ? .white : .black) : Self.color(dark ? 0xDCE3ED : 0x263445)
        view.caretColor = view.nativeForegroundColor
        view.selectedTextBackgroundColor = Self.color(dark ? 0x3D4C63 : 0xCCD8E8)
        view.selectedTextForegroundColor = view.nativeForegroundColor
        view.backgroundOpacity = 1
        let palette = dark
            ? [0x202833, 0xF08D91, 0x9EC89B, 0xE3C182, 0x91B5E0, 0xC9A4DA, 0x8ECACE, 0xDCE3ED,
               0xA6B3C5, 0xFFADB0, 0xB8DCAF, 0xF3D6A0, 0xB1CEF2, 0xDABCE8, 0xB1E1E3, 0xFFFFFF]
            : [0x263445, 0xA42D36, 0x386B3C, 0x795717, 0x355F96, 0x79438D, 0x286970, 0x546274,
               0x5C6879, 0xB2343F, 0x356C39, 0x7A5610, 0x315F9B, 0x814593, 0x216B72, 0x263445]
        view.installColors(palette.map { SwiftTerm.Color(red8: UInt16(($0 >> 16) & 255), green8: UInt16(($0 >> 8) & 255), blue8: UInt16($0 & 255)) })
    }
}

/// A bounded, task-owned screen survives hidden mini cards and completion. Never serialized.
@MainActor final class BootstrapTerminalSession: ObservableObject {
    private weak var model: TaskCoordinator?
    let id: UUID
    private let owner = UUID()
    private(set) var snapshot: Data
    @Published private(set) var hasOutput: Bool
    private var screen: TerminalView?
    private var delegate: TerminalDelegate?
    private var presentation: String?
    private var inputEnabled = false
    private var selected = false
    init(model: TaskCoordinator, record: TaskRecord, replay: Data? = nil) {
        self.model = model; self.id = record.id
        self.snapshot = Data((replay ?? model.replay(id: record.id)).suffix(128 * 1024)); self.hasOutput = !self.snapshot.isEmpty
        model.attachTerminal(owner: self.owner) { [weak self] task, bytes in
            guard let self, task == self.id else { return }
            if !self.hasOutput, !bytes.isEmpty { self.hasOutput = true }
            if self.model?.records.first(where: { $0.id == self.id })?.hasPrivateInput == true {
                self.snapshot = Data()
                if self.screen == nil { self.hasOutput = false }
            } else {
                self.snapshot.append(bytes); self.snapshot = Data(self.snapshot.suffix(128 * 1024))
            }
            self.screen?.feed(byteArray: Array(bytes)[...])
        }
    }
    isolated deinit { self.model?.detachTerminal(owner: self.owner) }

    func view() -> TerminalView {
        if let screen { return screen }
        let view = TerminalView(frame: .zero)
        BootstrapTerminalTheme.apply(to: view, dark: false, increasedContrast: false)
        view.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        view.getTerminal().changeScrollback(1500)
        view.setAccessibilityLabel(text("terminal"))
        if let model {
            let delegate = TerminalDelegate(model: model, id: self.id)
            self.delegate = delegate
        }
        view.feed(byteArray: Array(self.snapshot)[...]); self.screen = view
        return view
    }
    /// Updating the existing renderer never clears task output or its replay snapshot.
    func configure(fontSize: CGFloat, dark: Bool, increasedContrast: Bool, appearance: PanelAppearance = .tileGrid) {
        let view = self.view(), signature = "\(fontSize)-\(dark)-\(increasedContrast)-\(appearance)"
        guard self.presentation != signature else { return }
        self.presentation = signature
        if view.font.pointSize != fontSize { view.font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular) }
        BootstrapTerminalTheme.apply(to: view, dark: true , increasedContrast: increasedContrast)
        view.nativeBackgroundColor = appearance.isRetro ? NativeRetro.color("terminal", appearance: appearance) : MimicTheme.native("terminal", dark: dark)
            view.nativeForegroundColor = appearance.isRetro ? NativeRetro.color("terminalText", appearance: appearance) : MimicTheme.native("terminalText", dark: dark)
            view.caretColor = view.nativeForegroundColor
    }
    /// A mounted screen may keep its scrollback, but echoed input cannot become replay data.
    func discardReplayAfterPrivateInput() { self.snapshot = Data(); if self.screen == nil { self.hasOutput = false } }
    func setInputEnabled(_ enabled: Bool) {
        self.inputEnabled = enabled
        self.screen?.terminalDelegate = enabled && self.selected ? self.delegate : nil
    }
    func setSelected(_ selected: Bool) { self.selected = selected; self.setInputEnabled(self.inputEnabled) }
    func stop() {
        self.model?.detachTerminal(owner: self.owner)
        self.screen?.terminalDelegate = nil; self.delegate = nil
        self.screen = nil; self.presentation = nil; self.snapshot = Data(); self.hasOutput = false
    }
}

/// Only the host is disposable; the original terminal screen belongs to its Bootstrap task.
struct BootstrapTerminalContainer: NSViewRepresentable {
    let model: TaskCoordinator
    let record: TaskRecord
    var visible = true
    var fontSize: CGFloat = 12
    var balancesHorizontalMargins = false
    var session: BootstrapTerminalSession? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.mimicPanelAppearance) private var appearance
    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ host: Host, context: Context) {
        let session = self.session ?? self.model.bootstrapTerminal(for: self.record)
        let terminal = session.view()
        if terminal.superview !== host {
            host.subviews.forEach { $0.removeFromSuperview() }
            terminal.removeFromSuperview()
            terminal.autoresizingMask = []
            host.addSubview(terminal)
        }
        host.balancesHorizontalMargins = self.balancesHorizontalMargins
        terminal.isHidden = !self.visible
        let canInput = self.visible && self.record.status == .running
        host.resizePTY = canInput ? { [weak model = self.model, id = self.record.id] columns, rows in
            model?.resize(id: id, columns: columns, rows: rows)
        } : nil
        session.setInputEnabled(canInput)
        host.updatePresentation = (self.fontSize, { [fontSize, dark = self.colorScheme == .dark, increasedContrast = self.contrast == .increased, appearance] in
            session.configure(fontSize: fontSize, dark: dark, increasedContrast: increasedContrast, appearance: appearance)
        })
        host.needsLayout = true
        if !self.visible, host.window?.firstResponder === terminal { host.window?.makeFirstResponder(nil) }
    }

    final class Host: NSView {
        var balancesHorizontalMargins = false
        var resizePTY: ((Int, Int) -> Void)?
        var updatePresentation: (fontSize: CGFloat, apply: () -> Void)?

        override func setFrameSize(_ newSize: NSSize) {
            let changed = frame.size != newSize
            super.setFrameSize(newSize)
            if changed { needsLayout = true }
        }

        override func layout() {
            super.layout()
            guard let terminal = subviews.first as? TerminalView else { return }
            let presentation = self.updatePresentation
            self.updatePresentation = nil
            let fontWillChange = presentation.map { terminal.font.pointSize != $0.fontSize } ?? false
            self.place(terminal, fontWillChange: fontWillChange, updatePresentation: presentation?.apply)
        }

        /// SwiftTerm reserves the trailing scroller inside its frame. Match it at the leading edge.
        private func place(_ terminal: TerminalView, fontWillChange: Bool, updatePresentation: (() -> Void)?) {
            let scrollerWidth = NSScroller.scrollerWidth(for: .regular, scrollerStyle: terminal.scrollerStyle)
            let leading = self.balancesHorizontalMargins ? scrollerWidth : 0
            let frame = CGRect(x: bounds.minX + leading, y: bounds.minY, width: max(0, bounds.width - leading), height: bounds.height)
            let canPlace = !terminal.isHidden && frame.width > scrollerWidth && frame.height > 0
            let frameChanged = canPlace && terminal.frame != frame
            if frameChanged || fontWillChange {
                let scroll = ScrollAnchor(terminal)
                // Frame and font changes can each emit a size callback. Report the final grid once.
                let delegate = terminal.terminalDelegate
                terminal.terminalDelegate = nil
                if frameChanged { terminal.frame = frame }
                updatePresentation?()
                scroll.restore(in: terminal)
                terminal.terminalDelegate = delegate
            } else {
                updatePresentation?()
            }
            if canPlace, frameChanged || updatePresentation != nil {
                let grid = terminal.getTerminal()
                self.resizePTY?(grid.cols, grid.rows)
            }
        }

        /// Keeps a reader on the same logical line when earlier output takes more or fewer rows.
        @MainActor private struct ScrollAnchor {
            let followsOutput: Bool
            let row: Int
            let line: BufferLine?

            init(_ view: TerminalView) {
                let terminal = view.getTerminal()
                self.followsOutput = !view.canScroll || view.scrollPosition >= 1
                self.row = terminal.buffer.yDisp
                let first = terminal.buffer.totalLinesTrimmed
                var index = first + self.row
                var line = self.followsOutput ? nil : terminal.getScrollInvariantLine(row: index)
                while index > first, line?.isWrapped == true {
                    index -= 1
                    line = terminal.getScrollInvariantLine(row: index)
                }
                self.line = line
            }

            func restore(in view: TerminalView) {
                if self.followsOutput {
                    view.scrollTo(row: .max, notifyAccessibility: false)
                    return
                }
                if let line = self.line {
                    let terminal = view.getTerminal()
                    let first = terminal.buffer.totalLinesTrimmed
                    var index = first
                    while let candidate = terminal.getScrollInvariantLine(row: index) {
                        if candidate === line {
                            view.scrollTo(row: index - first, notifyAccessibility: false)
                            return
                        }
                        index += 1
                    }
                }
                view.scrollTo(row: self.row, notifyAccessibility: false)
            }
        }
    }
}
