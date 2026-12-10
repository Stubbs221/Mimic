// Created by Василий Маслов on 08.10.2026.
import AppKit
import SwiftUI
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
        let keyboard = NSApp.currentEvent?.type == .keyDown || NSApp.currentEvent?.type == .keyUp
        if model.appearance.selection.isRetro {
            retro.show(items: NativeRetroMenuEntry.items(menu), appearance: model.appearance.selection, scale: 1, anchor: anchor, owner: NSApp.keyWindow, reducedMotion: model.motionSettings.nativeReduceMotion, keyboard: keyboard)
            return
        }
        previousWindow = NSApp.keyWindow; previousResponder = previousWindow?.firstResponder
        let width = min(ExpressMenuView.preferredWidth, screen.width)
        let panel = ExpressMenuPanel(contentRect: .init(x: 0, y: 0, width: width, height: 1), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true; panel.level = .popUpMenu
        panel.dismiss = { [weak self] in self?.close() }
        let host = NSHostingView(rootView: ExpressMenuView(menu: menu, width: width, keyboard: keyboard, invoke: { [weak self] item in
            self?.close()
            if let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
        }, dismiss: { [weak self] in self?.close() }).modifier(MimicAppearanceRoot(store: model.appearance)))
        panel.contentView = host
        let height = min(screen.height, ceil(host.fittingSize.height))
        panel.setContentSize(.init(width: width, height: height))
        panel.setFrameOrigin(.init(x: min(max(anchor.midX - width / 2, screen.minX), screen.maxX - width), y: max(screen.minY, anchor.minY - height)))
        window = panel
        panel.makeKeyAndOrderFront(nil)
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
    var keyboard = false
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
            ForEach(menu.items.indices, id: \.self) { index in
                let item = menu.items[index]
                if item.isSeparatorItem {
                    Rectangle()
                        .fill(theme.color(.line))
                        .frame(height: borderWidth)
                        .padding(.horizontal, inset)
                        .accessibilityHidden(true)
                } else {
                    Button { activate(index) } label: {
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
                        focusBackground: theme.color(.ink),
                        focusForeground: theme.color(.paper),
                        focusStroke: theme.color(.accent)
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
        .onAppear { if keyboard { focused = enabled.first } }
        .onMoveCommand { direction in
            guard direction == .up || direction == .down, !enabled.isEmpty else { return }
            guard let focusedIndex = focused, let current = enabled.firstIndex(of: focusedIndex) else {
                focused = direction == .down ? enabled.first : enabled.last
                return
            }
            let step = direction == .down ? 1 : -1
            self.focused = enabled[(current + step + enabled.count) % enabled.count]
        }
        .onKeyPress(.home) { focused = enabled.first; return .handled }
        .onKeyPress(.end) { focused = enabled.last; return .handled }
        .onExitCommand(perform: dismiss)
        .onKeyPress(.return) {
            guard let focused, enabled.contains(focused) else { return .ignored }
            activate(focused)
            return .handled
        }
        .accessibilityIdentifier("express.menu")
    }

    private func activate(_ index: Int) {
        guard enabled.contains(index) else { return }
        invoke(menu.items[index])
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
