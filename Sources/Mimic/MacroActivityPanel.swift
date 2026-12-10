// Created by Василий Маслов on 15.11.2026.
import AppKit
import SwiftUI
import MimicCore

/// An independent Always-on window. Retiring its view doesn't issue a macro command.
@MainActor final class MacroActivityPanel: NSObject, NSWindowDelegate {
    static let windowTitle = "Макрос · Всегда сверху"
    let window = PersistentBootstrapPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private let defaults: UserDefaults
    private var motion: MimicWindowMotion!
    private var selection: (presentationID: UUID, preview: MacroPreviewModel, macroID: String, agentLaunch: MacroAgentLaunchReview?)?
    private var observer: NSObjectProtocol?
    private var moving = false
    private static let preferredWidth: CGFloat = 320
    private var width: CGFloat = preferredWidth
    private var height: CGFloat = 130

    init(model: TaskCoordinator, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init()
        window.title = Self.windowTitle
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = .floating
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isMovableByWindowBackground = true
        window.becomesKeyOnlyIfNeeded = true
        window.delegate = self
        motion = MimicWindowMotion(window: window, settings: model.motionSettings, appearance: model.appearance)
        window.beginDrag = { [weak self] in self?.motion.beginDrag() }
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.place() }
        }
    }

    func show(model: TaskCoordinator, preview: MacroPreviewModel, macroID: String, source: ProjectContext?,
              agentLaunch: MacroAgentLaunchReview? = nil) {
        let id = UUID()
        if selection?.agentLaunch?.id != agentLaunch?.id { selection?.agentLaunch?.onDismiss() }
        selection = (id, preview, macroID, agentLaunch)
        let visible = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        width = visible.width > 0 ? min(Self.preferredWidth, visible.width) : Self.preferredWidth
        let width = self.width
        let host = NSHostingView(rootView: MimicWindowRoot(presentation: motion.presentation,
                                                          settings: model.motionSettings, appearance: model.appearance) {
            MacroAlwaysOnCard(model: preview, macroID: macroID, source: source, width: width, close: { [weak self] in self?.hide() },
                              measured: { [weak self] measured in
                Task { @MainActor in
                    guard let self, self.selection?.presentationID == id, measured > 0, abs(self.height - measured) > 0.5 else { return }
                    self.height = measured
                    self.place()
                }
            }, agentLaunch: agentLaunch)
        })
        host.sizingOptions = []
        window.contentView = host
        place()
        motion.setVisible(true)
    }

    /// Turning off another macro's preference must leave the visible card alone.
    func hide(preview: MacroPreviewModel, macroID: String) {
        guard let selection, selection.preview.sharesPreferences(with: preview), selection.macroID == macroID else { return }
        hide()
    }

    private func hide() {
        selection?.agentLaunch?.onDismiss()
        selection = nil
        motion.setVisible(false)
    }

    func windowDidMove(_ notification: Notification) {
        guard window.isVisible, !moving, !motion.isAnimatingFrame else { return }
        defaults.set(NSStringFromPoint(window.frame.origin), forKey: "macro.activity.origin")
    }

    private func place() {
        guard selection != nil else { return }
        let visible = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        guard !visible.isEmpty else { return }
        let origin: NSPoint
        if window.isVisible {
            origin = .init(x: window.frame.minX, y: window.frame.maxY - height)
        } else {
            origin = defaults.string(forKey: "macro.activity.origin").map(NSPointFromString)
                ?? .init(x: visible.maxX - width - 16, y: visible.minY + 16)
        }
        let screen = NSScreen.screens.first { $0.visibleFrame.contains(origin) }?.visibleFrame ?? visible
        let frame = NSRect(origin: origin, size: .init(width: width, height: min(height, screen.height)))
        moving = true
        motion.setFrame(BootstrapActivityPanel.clamped(frame, to: screen), immediate: !window.isVisible)
        moving = false
    }

    func stop() {
        selection?.agentLaunch?.onDismiss()
        selection = nil
        motion.stop()
        window.orderOut(nil)
        window.contentView = nil
        window.delegate = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }
}
