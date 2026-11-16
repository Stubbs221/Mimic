// Created by Василий Маслов on 08.10.2026.
import AppKit
import SwiftUI
import QuartzCore
import MimicCore

/// B uses the existing NSMenu command model; only its window and navigation differ.
@MainActor final class ExpressMenuController {
    private var window: ExpressMenuPanel?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private weak var previousWindow: NSWindow?
    private weak var previousResponder: NSResponder?
    private let retro = NativeRetroMenuPresenter()
    func owns(_ candidate: NSWindow?) -> Bool { candidate != nil && (candidate === window || retro.windows.contains { $0 === candidate }) }
    func show(menu: NSMenu, model: TaskCoordinator, anchor: NSRect, screen: NSRect) {
        close()
        if model.appearance.selection.isRetro {
            retro.show(items: NativeRetroMenuEntry.items(menu), appearance: model.appearance.selection, scale: 1, anchor: anchor, owner: NSApp.keyWindow, reducedMotion: model.motionSettings.nativeReduceMotion, keyboard: NSApp.currentEvent?.type == .keyDown)
            return
        }
        previousWindow = NSApp.keyWindow; previousResponder = previousWindow?.firstResponder
        let width = min(ExpressMenuView.preferredWidth, screen.width)
        let panel = ExpressMenuPanel(contentRect: .init(x: 0, y: 0, width: width, height: 1), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true; panel.level = .popUpMenu
        panel.dismiss = { [weak self] in self?.close() }
        let host = NSHostingView(rootView: ExpressMenuView(menu: menu, width: width, invoke: { [weak self] item in
            self?.close()
            if let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
        }, dismiss: { [weak self] in self?.close() }).modifier(MimicAppearanceRoot(store: model.appearance)))
        panel.contentView = host
        let height = min(screen.height, ceil(host.fittingSize.height))
        panel.setContentSize(.init(width: width, height: height))
        panel.setFrameOrigin(.init(x: min(max(anchor.midX - width / 2, screen.minX), screen.maxX - width), y: max(screen.minY, anchor.minY - height)))
        window = panel
        panel.makeKeyAndOrderFront(nil)
        if model.appearance.selection == .windowsXP, !model.motionSettings.nativeReduceMotion,
           NSApp.currentEvent?.type != .keyDown {
            panel.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15; context.timingFunction = CAMediaTimingFunction(name: .linear)
                panel.animator().alphaValue = 1
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self, weak panel] event in
            if event.window !== panel { self?.close(returnFocus: false) }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.close(returnFocus: false) }
        }
    }
    func close(returnFocus: Bool = true) {
        retro.close(returnFocus: returnFocus)
        let restore = returnFocus && NSApp.keyWindow === window
        window?.orderOut(nil); window = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor); self.localMonitor = nil }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor); self.globalMonitor = nil }
        if restore, let previousWindow, previousWindow.isVisible {
            previousWindow.makeKey()
            if let previousResponder { previousWindow.makeFirstResponder(previousResponder) }
        }
        previousWindow = nil; previousResponder = nil
    }
}

private final class ExpressMenuPanel: NSPanel {
    var dismiss: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { dismiss?() }
}

// MARK: - Tile Grid menu

struct ExpressMenuView: View {
    /// Natural width of the approved menu at 100%, including both content gutters.
    static let preferredWidth: CGFloat = 249

    let menu: NSMenu
    var width: CGFloat = Self.preferredWidth
    let invoke: (NSMenuItem) -> Void
    let dismiss: () -> Void
    @FocusState private var focused: Int?
    private var theme = MimicTheme()
    private var inset: CGFloat { MimicTheme.metric(.spaceMedium) }
    private var enabled: [Int] { menu.items.indices.filter { !menu.items[$0].isSeparatorItem && menu.items[$0].isEnabled } }

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: theme.cardRadius)
        let borderWidth = MimicTheme.metric(.borderWidth)

        VStack(alignment: .leading, spacing: 0) {
            header
            ForEach(Array(menu.items.enumerated()), id: \.offset) { index, item in
                if item.isSeparatorItem {
                    Rectangle()
                        .fill(theme.color(.line))
                        .frame(height: borderWidth)
                        .padding(.horizontal, inset)
                        .accessibilityHidden(true)
                } else {
                    Button { invoke(item) } label: {
                        Text(item.title)
                            .mimicFont(.body)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, MimicTheme.metric(.spaceSmall))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(minHeight: MimicTheme.metric(.compactControlHeight))
                    }
                    .buttonStyle(RowButtonStyle(
                        contentInsets: EdgeInsets(top: 0, leading: inset, bottom: 0, trailing: inset),
                        foreground: theme.color(.ink),
                        focusBackground: theme.color(.accentSoft)
                    ))
                    .disabled(!item.isEnabled)
                    .focused($focused, equals: index)
                }
            }
        }
        .padding(inset)
        .frame(width: width)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(theme.color(.ink))
        .background(theme.color(.paper), in: outline)
        .overlay(outline.strokeBorder(theme.color(.line), lineWidth: borderWidth).allowsHitTesting(false))
        .onAppear { focused = enabled.first }
        .onMoveCommand { direction in
            guard !enabled.isEmpty else { return }
            let current = enabled.firstIndex(of: focused ?? -1) ?? 0
            if direction == .down { focused = enabled[(current + 1) % enabled.count] }
            if direction == .up { focused = enabled[(current + enabled.count - 1) % enabled.count] }
        }
        .onExitCommand(perform: dismiss)
        .onKeyPress(.return) {
            guard let focused, enabled.contains(focused) else { return .ignored }
            invoke(menu.items[focused]); return .handled
        }
        .accessibilityIdentifier("express.menu")
    }

    private var header: some View {
        HStack(spacing: 7) {
            Image(systemName: "sparkles")
                .font(.system(size: MimicTheme.metric(.heading)))
                .frame(width: MimicTheme.metric(.heading), height: MimicTheme.metric(.heading))
                .accessibilityHidden(true)
            Text(text("app.name")).mimicFont(.heading)
        }
        .frame(minHeight: 26)
        .padding(.horizontal, inset)
    }
}
