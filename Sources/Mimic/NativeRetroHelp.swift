//
//  NativeRetroHelp.swift
//  Mimic
//
//  Created by Василий Маслов on 13.10.2026.
import AppKit
import SwiftUI
import MimicCore

// MARK: - Hover feedback

/// Keep pointer feedback local to the pin so entering a tile never redraws the grid.
struct MacroPinHoverFeedback: ViewModifier {
    let shape: RoundedRectangle
    @State private var hovered = false
    private var theme = MimicTheme()

    func body(content: Content) -> some View {
        content.overlay {
            if hovered { shape.strokeBorder(theme.color("accent"), lineWidth: 2).allowsHitTesting(false) }
        }.onHover { hovered = $0 }
    }
}

// MARK: - Help anchors

private protocol TooltipHostingRoot {}
extension NSHostingView: TooltipHostingRoot {}

/// Each separately hosted document defines its own coordinate space.
private enum TooltipCoordinateSpace: Hashable { case host }

private struct TooltipCoordinateRootKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var tooltipCoordinateRoot: Bool {
        get { self[TooltipCoordinateRootKey.self] }
        set { self[TooltipCoordinateRootKey.self] = newValue }
    }
}

extension View {
    func mimicTooltipCoordinateRoot() -> some View {
        environment(\.tooltipCoordinateRoot, true)
            .coordinateSpace(name: TooltipCoordinateSpace.host)
    }

    /// Adds context to the action or exposes the full value of a condensed label.
    @ViewBuilder func mimicHelp(_ message: String, describing: Bool = true) -> some View {
        if message.isEmpty { self }
        else { accessibilityHint(describing ? message : "").modifier(MimicHelpMarker(message: message)) }
    }

    /// Adds information beyond the visible action label. Keep the accessible name on the control.
    @ViewBuilder func mimicActionHelp(_ message: String, describing: Bool = true, focused: Bool? = nil, tracksLocalPointer: Bool = false) -> some View {
        if message.isEmpty {
            self
        } else if describing {
            accessibilityHint(message).modifier(MimicHelpMarker(message: message, observesFocus: true, externalFocus: focused, tracksLocalPointer: tracksLocalPointer))
        } else {
            modifier(MimicHelpMarker(message: message, observesFocus: true, externalFocus: focused, tracksLocalPointer: tracksLocalPointer))
        }
    }

    /// Shows the name of an icon or emoji action without repeating its accessible name.
    func mimicIconHelp(_ name: String, focused: Bool? = nil) -> some View {
        mimicActionHelp(name, describing: false, focused: focused)
    }
}

/// The SwiftUI hit region reports hover while the native marker owns the tooltip window.
@MainActor private final class TooltipHoverSource {
    weak var anchor: NativeRetroHelpAnchor?
}

private struct MimicHelpMarker: ViewModifier {
    let message: String
    var observesFocus = false
    var externalFocus: Bool?
    var tracksLocalPointer = false
    private var theme = MimicTheme()
    @Environment(\.mimicTextScale) private var scale
    @Environment(\.tooltipCoordinateRoot) private var hasCoordinateRoot
    @Environment(\.mimicPresentationVisible) private var visible
    @FocusState private var focused: Bool
    @State private var hoverSource = TooltipHoverSource()

    @ViewBuilder
    func body(content: Content) -> some View {
        if tracksLocalPointer {
            withMarker(content).onContinuousHover { phase in
                let anchor = hoverSource.anchor
                switch phase {
                case .active(let location): anchor?.trackLocalPointer(at: location)
                case .ended: anchor?.trackLocalPointer(at: nil)
                }
            }
        } else {
            withMarker(content)
        }
    }

    @ViewBuilder private func withMarker(_ content: Content) -> some View {
        if observesFocus && externalFocus == nil {
            content.focused($focused).overlay { marker(focused: focused) }
        } else {
            content.overlay { marker(focused: externalFocus ?? false) }
        }
    }

    @ViewBuilder private func marker(focused: Bool) -> some View {
        if visible {
            GeometryReader { proxy in
                NativeRetroHelpMarker(message: message, appearance: theme.appearance, scale: scale, focused: focused,
                                      layoutFrame: proxy.frame(in: hasCoordinateRoot ? .named(TooltipCoordinateSpace.host) : .global),
                                      hoverSource: tracksLocalPointer ? hoverSource : nil)
            }.allowsHitTesting(false)
        }
    }
}

private struct NativeRetroHelpMarker: NSViewRepresentable {
    let message: String
    let appearance: PanelAppearance
    let scale: CGFloat
    let focused: Bool
    let layoutFrame: CGRect
    let hoverSource: TooltipHoverSource?

    func makeNSView(context: Context) -> NativeRetroHelpAnchor { NativeRetroHelpAnchor() }

    func updateNSView(_ view: NativeRetroHelpAnchor, context: Context) {
        view.message = message
        view.choice = appearance
        view.scale = scale
        view.swiftUIFrame = layoutFrame
        view.keyboardFocused = focused
        view.tracksLocalPointer = hoverSource != nil
        hoverSource?.anchor = view
    }

    static func dismantleNSView(_ view: NativeRetroHelpAnchor, coordinator: ()) {
        NativeRetroHelpCoordinator.shared.cancel(anchor: view)
    }
}

/// Explicit help participates in tracking without acting as a control or accessibility element.
@MainActor final class NativeRetroHelpAnchor: NSView {
    var swiftUIFrame: CGRect?
    var tracksLocalPointer = false
    private(set) var pointerFrameInWindow: CGRect?
    var message = "" {
        didSet {
            if oldValue != message { NativeRetroHelpCoordinator.shared.messageChanged(for: self) }
        }
    }
    var choice = PanelAppearance.tileGrid {
        didSet {
            if oldValue != choice { NativeRetroHelpCoordinator.shared.cancel(anchor: self) }
        }
    }
    var scale: CGFloat = 1 {
        didSet {
            if oldValue != scale { NativeRetroHelpCoordinator.shared.cancel(anchor: self) }
        }
    }
    var keyboardFocused = false {
        didSet {
            if oldValue != keyboardFocused { NativeRetroHelpCoordinator.shared.focusChanged(for: self) }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        NativeRetroHelpCoordinator.shared.register(self)
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        NativeRetroHelpCoordinator.shared.cancel(anchor: self)
        pointerFrameInWindow = nil
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        if keyboardFocused { NativeRetroHelpCoordinator.shared.focusChanged(for: self) }
    }

    override func viewDidHide() {
        super.viewDidHide()
        NativeRetroHelpCoordinator.shared.cancel(anchor: self)
    }

    override func mouseEntered(with event: NSEvent) {
        NativeRetroHelpCoordinator.shared.pointerEntered(self)
    }

    override func mouseExited(with event: NSEvent) {
        NativeRetroHelpCoordinator.shared.refreshPointer()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        NativeRetroHelpCoordinator.shared.cancel(anchor: self)
    }

    /// A hosted marker can share another view's AppKit origin. SwiftUI owns its layout position.
    var triggerRectInWindow: CGRect? {
        guard !isHiddenOrHasHiddenAncestor else { return nil }
        guard let swiftUIFrame else {
            let local = bounds.intersection(visibleRect)
            return local.isEmpty ? nil : convert(local, to: nil)
        }
        var ancestor = superview
        var hostingView: NSView?
        var clips: [NSClipView] = []
        while let view = ancestor {
            if view is TooltipHostingRoot, hostingView == nil { hostingView = view }
            if let clip = view as? NSClipView { clips.append(clip) }
            ancestor = view.superview
        }
        guard let root = hostingView ?? window?.contentView else { return nil }
        let layout = root.isFlipped ? swiftUIFrame : CGRect(
            x: swiftUIFrame.minX, y: root.bounds.height - swiftUIFrame.maxY,
            width: swiftUIFrame.width, height: swiftUIFrame.height
        )
        var frame = root.convert(layout.offsetBy(dx: root.bounds.minX, dy: root.bounds.minY), to: nil)
        if let content = window?.contentView {
            frame = frame.intersection(content.convert(content.visibleRect, to: nil))
        }
        for clip in clips {
            frame = frame.intersection(clip.convert(clip.bounds, to: nil))
        }
        return frame.isEmpty ? nil : frame
    }

    /// Resolve the pin from its real SwiftUI hit region, including any presentation offset.
    func trackLocalPointer(at location: CGPoint?) {
        let help = NativeRetroHelpCoordinator.shared
        if let location, let window, let size = swiftUIFrame?.size, size.width > 0, size.height > 0 {
            let pointer = window.convertPoint(fromScreen: help.mouseLocation())
            pointerFrameInWindow = CGRect(x: pointer.x - location.x, y: pointer.y + location.y - size.height,
                                          width: size.width, height: size.height)
        } else {
            pointerFrameInWindow = nil
        }
        help.refreshPointer()
    }

    func areaContaining(_ point: CGPoint, keyboard: Bool) -> CGFloat? {
        guard !isHiddenOrHasHiddenAncestor,
              let frame = tracksLocalPointer && !keyboard ? pointerFrameInWindow : triggerRectInWindow,
              frame.contains(point) else { return nil }
        return frame.width * frame.height
    }
}

// MARK: - Tooltip presentation

/// Presents help only for explicitly annotated anchors.
@MainActor final class NativeRetroHelpCoordinator {
    static let shared = NativeRetroHelpCoordinator()

    private final class WeakAnchor {
        weak var value: NativeRetroHelpAnchor?
        init(_ value: NativeRetroHelpAnchor) { self.value = value }
    }

    private var anchors: [WeakAnchor] = []
    private(set) weak var target: NativeRetroHelpAnchor?
    private weak var owner: NSWindow?
    private(set) var panel: NSPanel?
    private var timer: Timer?
    private var pointerWatch: Timer?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var lastHoverExit: TimeInterval?
    private var keyboardPresentation = false
    private var keyboardNavigationAt: TimeInterval?
    private var keyboardPointer: CGPoint?
    private var suppressedPointer: CGPoint?
    private var keyboardGeneration = 0
    private weak var dismissedAnchor: NativeRetroHelpAnchor?
    private(set) var generation = 0
    var reducedMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    var mouseLocation: () -> CGPoint = { NSEvent.mouseLocation }
    var windowAtPoint: (CGPoint, Int) -> Int = { NSWindow.windowNumber(at: $0, belowWindowWithWindowNumber: $1) }

    init() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [
            .keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel
        ]) { [weak self] event in
            guard let self else { return event }
            return self.handleEvent(event)
        }
        let center = NotificationCenter.default
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification, NSWindow.didMoveNotification,
                     NSWindow.didResizeNotification, NSWindow.didChangeOcclusionStateNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let window = notification.object as? NSWindow
                MainActor.assumeIsolated {
                    guard let self, let window, self.owner === window else { return }
                    if name == NSWindow.didChangeOcclusionStateNotification, window.occlusionState.contains(.visible) { return }
                    self.hide()
                }
            })
        }
        observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { notification in
            let window = notification.object as? NSWindow
            MainActor.assumeIsolated { window?.acceptsMouseMovedEvents = true }
        })
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.hide() } })
    }

    isolated deinit {
        timer?.invalidate()
        pointerWatch?.invalidate()
        if let monitor { NSEvent.removeMonitor(monitor) }
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    func register(_ anchor: NativeRetroHelpAnchor) {
        anchors.removeAll { $0.value == nil }
        anchors.append(WeakAnchor(anchor))
    }

    /// AppKit and SwiftUI keep ownership of normal Tab, activation and text input.
    func handleEvent(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .mouseMoved:
            keyboardNavigationAt = nil
            refreshPointer()
        case .keyDown:
            let keyWindow = event.window ?? NSApp.window(withWindowNumber: event.windowNumber) ?? NSApp.keyWindow
            if (keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true { return event }
            if let window = keyWindow, event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
               event.keyCode == 44 || event.charactersIgnoringModifiers == "/", showKeyboardHelp(window: window) {
                return nil
            }
            if event.keyCode == 53 {
                keyboardNavigationAt = nil
                let consumes = panel != nil
                dismissAtPointer()
                return consumes ? nil : event
            }
            if let window = keyWindow, [48, 123, 124, 125, 126].contains(event.keyCode) {
                let before = keyboardAnchor(window: window)
                if event.keyCode == 48 { hide() }
                keyboardNavigationAt = ProcessInfo.processInfo.systemUptime
                let revision = keyboardGeneration
                DispatchQueue.main.async { [weak self, weak window] in
                    guard let self, let window, window.isKeyWindow, self.keyboardGeneration == revision,
                          self.keyboardAnchor(window: window) !== before else { return }
                    _ = self.showKeyboardHelp(window: window)
                }
            } else if [36, 49, 76].contains(event.keyCode) {
                keyboardNavigationAt = nil
                dismissAtPointer()
            }
        default:
            if event.type == .scrollWheel, event.scrollingDeltaX == 0, event.scrollingDeltaY == 0 { return event }
            keyboardNavigationAt = nil
            suppressedPointer = mouseLocation()
            dismissAtPointer()
        }
        return event
    }

    func appearanceChanged() { hide() }

    func focusChanged(for anchor: NativeRetroHelpAnchor) {
        if !anchor.keyboardFocused {
            if target === anchor, keyboardPresentation { hide() }
            return
        }
        // A view replacement or popover closing can restore focus without keyboard input.
        if anchor.window?.isKeyWindow == true, let keyboardNavigationAt,
           ProcessInfo.processInfo.systemUptime - keyboardNavigationAt < 0.15 {
            schedule(anchor, keyboard: true)
        }
    }

    private func eligible(_ anchor: NativeRetroHelpAnchor) -> Bool {
        !anchor.message.isEmpty && anchor.triggerRectInWindow != nil &&
            anchor.window?.isVisible == true
    }

    private func explicitHelp(window: NSWindow, at point: CGPoint, keyboard: Bool = false) -> NativeRetroHelpAnchor? {
        anchors.lazy.compactMap(\.value).compactMap { anchor -> (NativeRetroHelpAnchor, CGFloat)? in
            guard anchor.window === window, !anchor.message.isEmpty,
                  let area = anchor.areaContaining(point, keyboard: keyboard) else { return nil }
            return (anchor, area)
        }.min { left, right in
            if !keyboard, left.0.tracksLocalPointer != right.0.tracksLocalPointer { return left.0.tracksLocalPointer }
            return left.1 < right.1
        }?.0
    }

    func pointerEntered(_ anchor: NativeRetroHelpAnchor) {
        guard anchor.window != nil else { return }
        refreshPointer()
    }

    /// Tracking events can be missed when leaving a nonactivating panel or crossing to another app.
    func refreshPointer() {
        let point = mouseLocation()
        if let keyboardPointer, keyboardPresentation {
            guard keyboardPointer != point else { return }
            hide()
        }
        // AppKit can emit tracking events as a scroll or a click changes layout under a stationary cursor.
        if let suppressedPointer {
            guard suppressedPointer != point else { return }
            self.suppressedPointer = nil
        }
        guard NSEvent.pressedMouseButtons == 0 else { return }
        let top = windowAtPoint(point, 0)
        let hovered = panel?.windowNumber == top ? windowAtPoint(point, top) : top
        guard hovered > 0, let window = NSApp.window(withWindowNumber: hovered), !window.ignoresMouseEvents else {
            if !keyboardPresentation, owner != nil { hide(warm: true) }
            clearDismissedTarget()
            return
        }
        pointerMoved(window: window, point: window.convertPoint(fromScreen: point))
    }

    private func pointerMoved(window: NSWindow, point: CGPoint) {
        guard window.isVisible, let content = window.contentView, content.visibleRect.contains(content.convert(point, from: nil)) else {
            if owner != nil && !keyboardPresentation { hide(warm: true) }
            clearDismissedTarget()
            return
        }
        if let explicit = explicitHelp(window: window, at: point) {
            guard dismissedAnchor !== explicit else { return }
            clearDismissedTarget()
            schedule(explicit, keyboard: false)
        } else if !keyboardPresentation {
            clearDismissedTarget()
            if owner != nil { hide(warm: true) }
        }
    }

    private func clearDismissedTarget() {
        dismissedAnchor = nil
    }

    func keyboardAnchor(window: NSWindow) -> NativeRetroHelpAnchor? {
        if let focused = anchors.lazy.compactMap(\.value).first(where: {
            $0.window === window && $0.keyboardFocused && self.eligible($0)
        }) { return focused }
        let frame: CGRect
        if let control = window.firstResponder as? NSControl {
            frame = control.convert(control.bounds, to: nil)
        } else if let element = window.accessibilityFocusedUIElement as? NSAccessibilityProtocol,
           !element.accessibilityFrame().isEmpty {
            frame = window.convertFromScreen(element.accessibilityFrame())
        } else if let responder = window.firstResponder as? NSView, responder !== window.contentView {
            frame = responder.convert(responder.bounds, to: nil)
        } else { return nil }
        // Match the focused control's bounds, not an enclosing text or card annotation.
        let hit = explicitHelp(window: window, at: CGPoint(x: frame.midX, y: frame.midY), keyboard: true)
        guard let hit, let bounds = hit.triggerRectInWindow,
              frame.insetBy(dx: -2, dy: -2).contains(bounds) else { return nil }
        return hit
    }

    private func showKeyboardHelp(window: NSWindow) -> Bool {
        if let anchor = keyboardAnchor(window: window) {
            schedule(anchor, keyboard: true)
            return true
        }
        return false
    }

    private func anchorFrame(_ anchor: NativeRetroHelpAnchor, window: NSWindow) -> CGRect? {
        guard anchor.window === window,
              let frame = anchor.pointerFrameInWindow ?? anchor.triggerRectInWindow else { return nil }
        return window.convertToScreen(frame)
    }

    // MARK: - Lifetime and measurement

    func schedule(_ anchor: NativeRetroHelpAnchor, keyboard: Bool) {
        guard let window = anchor.window, window.isVisible, !anchor.message.isEmpty,
              (keyboard ? anchor.triggerRectInWindow : anchor.pointerFrameInWindow ?? anchor.triggerRectInWindow) != nil else { return }
        if target === anchor, keyboard == keyboardPresentation { return }
        hide(warm: !keyboard)
        target = anchor
        schedule(window: window, keyboard: keyboard)
    }

    private func schedule(window: NSWindow, keyboard: Bool) {
        owner = window
        keyboardPresentation = keyboard
        keyboardPointer = keyboard ? mouseLocation() : nil
        let revision = generation
        let watch = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.owner?.isVisible == true { self.refreshPointer() }
                else { self.hide() }
            }
        }
        pointerWatch = watch
        RunLoop.main.add(watch, forMode: .common)
        let warm = lastHoverExit.map {
            ProcessInfo.processInfo.systemUptime - $0 < MimicTheme.metric("tooltipWarmMS") / 1000
        } ?? false
        if keyboard || warm {
            present(revision: revision, animate: false)
        } else {
            let next = Timer(timeInterval: MimicTheme.metric("tooltipHoverMS") / 1000, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.generation == revision else { return }
                    self.refreshPointer()
                    self.show(generation: revision, keyboard: false)
                }
            }
            timer = next
            RunLoop.main.add(next, forMode: .common)
        }
    }

    func cancel(anchor: NativeRetroHelpAnchor) {
        if target === anchor { hide() }
    }

    func messageChanged(for anchor: NativeRetroHelpAnchor) {
        guard target === anchor else { return }
        if anchor.message.isEmpty { hide() }
        else if panel != nil { present(revision: generation, animate: false) }
    }

    private func dismissAtPointer() {
        if !keyboardPresentation { dismissedAnchor = target }
        hide()
    }

    func hide(warm: Bool = false) {
        keyboardGeneration &+= 1
        generation &+= 1
        if warm, panel != nil, !keyboardPresentation { lastHoverExit = ProcessInfo.processInfo.systemUptime }
        else if !warm { lastHoverExit = nil }
        timer?.invalidate()
        timer = nil
        pointerWatch?.invalidate()
        pointerWatch = nil
        closePanel()
        target = nil
        owner = nil
        keyboardPresentation = false
        keyboardPointer = nil
    }

    private func closePanel() {
        guard let panel else { return }
        self.panel = nil
        owner?.removeChildWindow(panel)
        panel.orderOut(nil)
        panel.close()
    }

    func show(generation revision: Int, keyboard: Bool) {
        present(revision: revision, animate: !keyboard)
    }

    private func present(revision: Int, animate: Bool) {
        guard generation == revision, let window = owner, window.isVisible else { return }
        guard let target, let frame = anchorFrame(target, window: window) else { hide(); return }
        timer?.invalidate()
        timer = nil

        let available = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        let inset = MimicTheme.metric("spaceMedium")
        let gap = MimicTheme.metric("tooltipGap")
        let choice = target.choice
        let dark = window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let content = NativeRetroTooltipText(message: target.message, appearance: choice, dark: dark, scale: target.scale)
        let size = content.measure(width: min(MimicTheme.metric("tooltipMaxWidth"), available.width - 2 * inset),
                                   height: available.height - 2 * inset)
        let above = frame.maxY + gap
        let below = frame.minY - gap - size.height
        let preferAbove = above + size.height <= available.maxY - inset ||
            below < available.minY + inset && available.maxY - frame.maxY > frame.minY - available.minY
        let origin = CGPoint(
            x: min(max(frame.midX - size.width / 2, available.minX + inset), available.maxX - size.width - inset),
            y: min(max(preferAbove ? above : below, available.minY + inset), available.maxY - size.height - inset)
        )
        let panelFrame = NSRect(origin: origin, size: size)
        content.frame = NSRect(origin: .zero, size: size)
        if let panel {
            panel.contentView = content
            panel.setFrame(panelFrame, display: true)
            return
        }
        let panel = NSPanel(contentRect: panelFrame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = window.level
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.contentView = content
        self.panel = panel
        window.addChildWindow(panel, ordered: .above)
        if animate, choice != .windows95, !reducedMotion() { panel.alphaValue = 0 }
        panel.orderFront(nil)
        if panel.alphaValue == 0 {
            NSAnimationContext.runAnimationGroup { context in
                let policy = MimicMotionPolicy(source: .pointer, reduceMotion: false)
                context.duration = choice == .windowsXP ? 0.15 : policy.duration(.feedback)
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
                panel.animator().alphaValue = 1
            }
        }
    }
}

private final class NativeRetroTooltipText: NSView {
    private let message: NSAttributedString
    private let fill: NSColor
    private let border: NSColor
    private let radius: CGFloat
    private let paddingX: CGFloat
    private let paddingY: CGFloat
    private let lineHeight: CGFloat

    init(message: String, appearance: PanelAppearance, dark: Bool, scale: CGFloat) {
        let retro = appearance.isRetro
        let font = retro ? NativeRetro.font(appearance, scale: scale) :
            .systemFont(ofSize: MimicTheme.metric("body"))
        lineHeight = retro ? 14 * scale : MimicTheme.metric("tooltipLineHeight")
        paddingX = retro ? 5 : MimicTheme.metric("tooltipPaddingX")
        paddingY = retro ? 4 : MimicTheme.metric("tooltipPaddingY")
        radius = retro ? 0 : MimicTheme.metric("tooltipRadius")
        fill = Self.color("tooltipBackground", appearance: appearance, dark: dark)
        border = Self.color("tooltipBorder", appearance: appearance, dark: dark)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        self.message = NSAttributedString(string: message, attributes: [
            .font: font, .paragraphStyle: paragraph,
            .foregroundColor: Self.color("tooltipForeground", appearance: appearance, dark: dark)
        ])
        super.init(frame: .zero)
        // The trigger already owns the accessible name and description.
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    private static func color(_ role: String, appearance: PanelAppearance, dark: Bool) -> NSColor {
        guard appearance.isRetro else { return MimicTheme.native(role, dark: dark) }
        let value = PanelDesignTokens.shared.retroPalettes[appearance.rawValue]![role]!
        return NativeRetro.rgb(Int(value.dropFirst(), radix: 16)!)
    }

    func measure(width: CGFloat, height: CGFloat) -> CGSize {
        let textWidth = max(1, width - 2 * paddingX)
        let textHeight = max(lineHeight, height - 2 * paddingY)
        let measured = message.boundingRect(with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
                                            options: [.usesLineFragmentOrigin, .usesFontLeading])
        return CGSize(width: ceil(min(measured.width, textWidth)) + 2 * paddingX,
                      height: ceil(min(max(measured.height, lineHeight), textHeight)) + 2 * paddingY)
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        fill.setFill()
        shape.fill()
        border.setStroke()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius).stroke()
        message.draw(with: bounds.insetBy(dx: paddingX, dy: paddingY), options: [.usesLineFragmentOrigin, .usesFontLeading])
    }
}
