//
//  main.swift
//  Mimic
//
//  Created by Василий Маслов on 01.10.2026.
import AppKit
import Combine
import Observation
import SwiftUI
import MimicCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var model: TaskCoordinator!
    private var startupTask: Task<Void, Never>?
    private var reopenWhenReady = false
    private var status: NSStatusItem!
    private var statusIconAnimator: StatusIconAnimator!
    private let expressMenu = ExpressMenuController()
    private var panel: MimicPopover!
    private var panelMotion: MimicWindowMotion!
    private var interfaceMapWindow: NSWindow?
    private var setupWindow: NSWindow?
    private var screenObserver: NSObjectProtocol?
    private var setupObserver: NSObjectProtocol?
    private var launchObserver: NSObjectProtocol?
    private var iconAppearanceObservation: NSKeyValueObservation?
    private var activityPanel: BootstrapActivityPanel!
    private var buildPanel: BuildActivityPanel!
    private var macroPanel: MacroActivityPanel!
    private var macroIsland: MacroIslandPanel!
    private var localClickMonitor: Any?
    private var keyMonitor: Any?
    private var clickMonitor: Any?
    private var allowExit = false
    private var updateLifecycle: MimicUpdateLifecycle?

    init(model: TaskCoordinator? = nil) {
        self.model = model
        super.init()
    }

    func applicationDidFinishLaunching(_: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if model != nil { finishLaunching(); return }
        let directory = TaskCoordinator.defaultSupportDirectory
        startupTask = Task { [weak self] in
            let history = await BuildCoordinator.loadHistory(directory: directory)
            guard let self, !Task.isCancelled else { return }
            self.startupTask = nil
            self.model = TaskCoordinator(buildHistory: history)
            self.finishLaunching()
        }
    }

    /// The bridge and the UI become ready together, after durable request IDs have been restored.
    private func finishLaunching() {
        self.model.appIconSettings.activate(dark: NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        self.iconAppearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.model.appIconSettings.appearanceChanged(dark: NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
                NativeRetroHelpCoordinator.shared.appearanceChanged()
            }
        }
        let rootMenu = NSMenu()
        let applicationItem = NSMenuItem(title: text("app.name"), action: nil, keyEquivalent: ""); rootMenu.addItem(applicationItem)
        let applicationMenu = NSMenu(); applicationItem.submenu = applicationMenu
        let toggle = NSMenuItem(title: text("menu.toggle"), action: #selector(self.togglePanel), keyEquivalent: "t")
        toggle.keyEquivalentModifierMask = [.command, .shift]; toggle.target = self
        applicationMenu.addItem(toggle)
        let show = NSMenuItem(title: text("tasks"), action: #selector(self.showTasks), keyEquivalent: "1"); show.target = self
        applicationMenu.addItem(show)
        let map = NSMenuItem(title: text("interface.map.title"), action: #selector(self.showInterfaceMap), keyEquivalent: "2"); map.target = self
        applicationMenu.addItem(map)
        let openMacros = NSMenuItem(title: "Открыть карусель макросов", action: #selector(self.openMacroIsland), keyEquivalent: "m")
        openMacros.keyEquivalentModifierMask = [.command, .shift]; openMacros.target = self
        applicationMenu.addItem(openMacros)
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(NSMenuItem(title: text("quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        let editItem = NSMenuItem(title: text("edit"), action: nil, keyEquivalent: ""); rootMenu.addItem(editItem)
        let edit = NSMenu(title: text("edit")); editItem.submenu = edit
        edit.addItem(NSMenuItem(title: text("copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: text("paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        NSApp.mainMenu = rootMenu
        self.status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.statusIconAnimator = StatusIconAnimator(settings: self.model.motionSettings)
        self.status.button?.target = self; self.status.button?.action = #selector(self.statusClicked)
        self.status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        self.status.button?.setAccessibilityLabel(text("app.name"))
        self.panel = MimicPopover(contentRect: NSRect(x: 0, y: 0, width: MimicMetrics.panelWidth, height: 660), styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        self.panel.title = text("app.name")
        self.panel.preservesFieldEditorForClick = { [weak self] in self?.model.expandedSection == .branches }
        self.panel.isOpaque = false; self.panel.backgroundColor = .clear; self.panel.hasShadow = true
        self.panel.titleVisibility = .hidden; self.panel.titlebarAppearsTransparent = true; self.panel.isMovable = false
        self.panel.standardWindowButton(.closeButton)?.isHidden = true; self.panel.standardWindowButton(.miniaturizeButton)?.isHidden = true; self.panel.standardWindowButton(.zoomButton)?.isHidden = true
        self.panelMotion = MimicWindowMotion(window: self.panel, settings: self.model.motionSettings, appearance: self.model.appearance)
        #if DEBUG
        if (Bundle.main.bundleIdentifier == "local.vmaslov.MimicGlassPreview" || Bundle.main.bundleIdentifier == "local.vmaslov.MimicRedesignPreview" || Bundle.main.bundleIdentifier == "local.vmaslov.MimicMotionPreview") {
            self.panel.contentView = NSHostingView(rootView: MimicWindowRoot(presentation: self.panelMotion.presentation, settings: self.model.motionSettings, appearance: self.model.appearance) { LiquidGlassPreviewPanel(model: self.model) })
        } else { self.panel.contentView = NSHostingView(rootView: MimicWindowRoot(presentation: self.panelMotion.presentation, settings: self.model.motionSettings, appearance: self.model.appearance) { MimicPanel(model: self.model) }) }
        #else
        self.panel.contentView = NSHostingView(rootView: MimicWindowRoot(presentation: self.panelMotion.presentation, settings: self.model.motionSettings, appearance: self.model.appearance) { MimicPanel(model: self.model) })
        #endif
        self.panel.level = .floating; self.panel.hidesOnDeactivate = false; self.panel.delegate = self
        self.panelMotion.visibilityChanged = { [weak self] in self?.model.panelVisibilityChanged($0) }
        self.panel.dismiss = { [weak self] in self?.hidePanels(source: .keyboard) }
        self.buildPanel = BuildActivityPanel(model: self.model)
        self.model.builds.showOverlay = { [weak self] id in self?.buildPanel.show(id) }
        self.buildPanel.anchor = { [weak self] in self?.panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame }
        self.activityPanel = BootstrapActivityPanel(model: self.model)
        self.activityPanel.anchor = { [weak self] in
            guard let button = self?.status.button, let window = button.window else { return nil }
            return window.convertToScreen(button.convert(button.bounds, to: nil))
        }
        self.activityPanel.open = { [weak self] in self?.openBesideActivity() }
        self.macroPanel = MacroActivityPanel(model: self.model)
        self.macroIsland = MacroIslandPanel(model: self.model)
        self.model.setMacroActivityVisible = { [weak self] preview, id, source, visible in
            guard let self else { return }
            if visible {
                self.macroPanel.show(model: self.model, preview: preview, macroID: id, source: source)
            } else {
                self.macroPanel.hide(preview: preview, macroID: id)
            }
        }
        self.model.showAgentMacroReview = { [weak self] preview, review in
            guard let self else { return }
            self.macroPanel.show(model: self.model, preview: preview, macroID: review.entry.id, source: review.source, agentLaunch: review)
        }
        self.installClickMonitors()
        self.observeAppearance()
        self.screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.macroIsland?.place()
                guard let self, let screen = self.panel.screen ?? NSScreen.main else { return }
                self.model.panelLayout.cancelDrag()
                self.panel.setFrame(BootstrapActivityPanel.clamped(self.panel.frame, to: screen.visibleFrame), display: true)
                self.expressMenu.close(returnFocus: false)
            }
        }
        self.model.releasePanelFocus = { [weak self] in self?.panel.makeFirstResponder(nil) }
        self.model.showPanel = { [weak self] in
            guard let self else { return }
            self.showMainPanel(source: self.model.navigationSource)
        }
        self.model.showInterfaceMap = { [weak self] in self?.showInterfaceMap() }
        self.model.showSetup = { [weak self] in self?.showSetup() }
        self.model.showQuickActivity = { [weak self] in self?.showQuickActivity() }
        self.model.stateChanged = { [weak self] in self?.updateStatus() }
        self.model.afterStopped = { [weak self] in self?.allowExit = true; NSApp.reply(toApplicationShouldTerminate: true) }
        let branchWorkspaces = XcodeBranchWorkspaces()
        self.model.branchSwitch.prepareCheckout = { try await branchWorkspaces.prepare($0) }
        self.model.branchSwitch.restoreCheckout = { try await branchWorkspaces.restore($0) }
        Task { [weak self] in
            guard let self, branchWorkspaces.hasPending else { return }
            await self.model.branchSwitch.restoreCompletedPresentation()
        }
        let integration = MimicIntegration(model: self.model)
        integration.developmentExit = { NSApp.terminate(nil) }
        self.model.integration = integration
        let lifecycle = MimicUpdateLifecycle(model: self.model)
        self.updateLifecycle = lifecycle
        integration.prepareUpdateBackup = { try await lifecycle.prepareBackup() }
        let updater = MimicUpdater(integration: integration, lifecycle: lifecycle)
        self.model.updater = updater
        updater.showSettings = { [weak self] in self?.model.openSettings(group: .application); self?.showMainPanel(source: .current) }
        updater.willRelaunch = { [weak self] in
            UserDefaults.standard.set(self?.panel.isVisible == true, forKey: "mimic.reopenAfterUpdate")
        }
        self.launchObserver = DistributedNotificationCenter.default().addObserver(forName: MimicApplicationLaunch.notification, object: nil, queue: .main) { [weak self] notification in
            guard let value = notification.object as? String, let request = MimicApplicationLaunch(rawValue: value) else { return }
            Task { @MainActor in self?.handleLaunch(request) }
        }
        integration.start()
        self.model.profileRemote.resume()
        self.model.restoreMacroPilot()
        self.model.openMacroPreview(restoringOnly: true)
        self.setupObserver = DistributedNotificationCenter.default().addObserver(forName: .init((Bundle.main.bundleIdentifier ?? "local.vmaslov.Mimic") + ".setup"), object: nil, queue: .main) { [weak self] notification in
            let uninstall = notification.object as? String == "uninstall"
            Task { @MainActor in self?.showSetup(uninstall: uninstall) }
        }
        self.model.aiUsage.start()
        self.updateStatus()
        self.handleLaunch(MimicApplicationLaunch(arguments: CommandLine.arguments))
        if UserDefaults.standard.bool(forKey: "mimic.reopenAfterUpdate") {
            UserDefaults.standard.removeObject(forKey: "mimic.reopenAfterUpdate")
            self.showMainPanel(source: .current)
        }
        if reopenWhenReady, !self.panel.isVisible { self.showMainPanel(source: .current) }
        reopenWhenReady = false
        integration.refreshInstalledPluginIfNeeded()
        updater.start()
        // These development flags never execute a project command.
    }

    /// Navigation requests are shared by first launch and subsequent invocations.
    private func handleLaunch(_ request: MimicApplicationLaunch) {
        switch request {
        case .panel: self.showMainPanel(source: .current)
        case .macroPreview:
            self.model.openMacroPreview()
            self.showMainPanel(source: .current)
        case .tasks: self.showTasks()
        case .setup: self.showSetup()
        case .uninstall: self.showSetup(uninstall: true)
        case .background: break
        }
    }

    private func updateStatus() {
        self.activityPanel?.update()
        self.buildPanel?.update()
        self.macroIsland?.update()
        let activity = StatusIconActivity(model: self.model)
        if let button = self.status.button {
            let health = text(activity.healthKey)
            self.statusIconAnimator.update(button: button, working: activity.working, marker: activity.marker)
            AIUsageStatusPresentation.apply(button: button, usage: self.model.aiUsage, marker: activity.marker, health: health, icon: self.statusIconAnimator.image)
        }
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows {
            if panel == nil { reopenWhenReady = true }
            else { self.togglePanel() }
        }
        return true
    }

    /// Route deactivation through the same visibility owner instead of AppKit ordering out behind it.
    func applicationDidResignActive(_: Notification) {
        guard panel != nil else { return }
        self.hidePanelsForExternalInteraction(source: .automatic); expressMenu.close(returnFocus: false)
    }

    // MARK: - Status item and anchored panels

    @objc
    private func statusClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            self.hidePanels()
            guard let button = self.status.button else { return }
            if let window = button.window {
                let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
                expressMenu.show(menu: quickMenu(), model: model, anchor: anchor, screen: window.screen?.visibleFrame ?? NSScreen.main!.visibleFrame)
            } else { self.quickMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button) }
        } else { self.togglePanel() }
    }

    func quickMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for platform in BootstrapPlatform.allCases {
            let item = NSMenuItem(title: text("quick.bootstrap." + platform.rawValue), action: #selector(self.quickBootstrap(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = platform.rawValue; item.isEnabled = self.model.canRequestQuickBootstrap
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for action in [MimicAction.fullCleanup, .derivedDataCleanup] {
            let item = NSMenuItem(title: text(action.titleKey), action: #selector(self.quickCleanup(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = action.rawValue; item.isEnabled = self.model.canRequestQuickCleanup
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let macros = NSMenuItem(title: self.macroIsland?.enabled == true ? "Скрыть панель макросов" : "Показать панель макросов",
                                action: #selector(self.toggleMacroIsland), keyEquivalent: "")
        macros.target = self
        menu.addItem(macros)
        let map = NSMenuItem(title: text("interface.map.title"), action: #selector(self.showInterfaceMap), keyEquivalent: ""); map.target = self
        menu.addItem(map)
        let setup = NSMenuItem(title: text("setup.title"), action: #selector(self.openSetup), keyEquivalent: ""); setup.target = self; menu.addItem(setup)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: text("quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        return menu
    }

    @objc
    private func quickCleanup(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String, let action = MimicAction(rawValue: value), action.isCleanup else { return }
        self.model.requestQuickCleanup(action)
    }

    @objc
    private func quickBootstrap(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String, let platform = BootstrapPlatform(rawValue: value), self.model.canRequestQuickBootstrap else { return }
        self.model.requestQuickBootstrap(platform: platform)
        self.hidePanels()
        self.activityPanel.update(force: true)
    }

    @objc
    private func togglePanel() {
        if self.panelMotion.desiredVisible { self.hidePanels(source: .current) }
        else { self.showMainPanel(source: .current) }
    }

    private func showMainPanel(source: MimicMotionSource) {
        expressMenu.close()
        let width = CGFloat(model.appearance.selection.panelWidth)
        if !self.panel.isVisible {
            // The main panel belongs to the status item, independently of the movable activity window.
            guard let button = self.status.button, let window = button.window, let screen = window.screen ?? NSScreen.main else { return }
            let rect = window.convertToScreen(button.convert(button.bounds, to: nil)), visible = screen.visibleFrame
            let height = min(660, visible.height - 20)
            self.panel.setFrame(NSRect(x: min(max(rect.midX - width / 2, visible.minX), visible.maxX - width), y: max(visible.minY, rect.minY - height), width: width, height: height), display: true)
        }
        self.panelMotion.setVisible(true, source: source, key: true)
    }

    /// Re-arm observation without replacing any hosting view or task-owned renderer.
    private func observeAppearance() {
        withObservationTracking { _ = model.appearance.selection } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                NativeRetroHelpCoordinator.shared.appearanceChanged()
                self.model.panelLayout.cancelDrag()
                self.expressMenu.close()
                let old = self.panel.frame, width = CGFloat(self.model.appearance.selection.panelWidth)
                let visible = self.panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? old
                self.panel.setFrame(.init(x: min(max(old.midX - width / 2, visible.minX), visible.maxX - width), y: old.minY, width: width, height: old.height), display: true)
                self.observeAppearance()
            }
        }
    }

    private func showQuickActivity() {
        guard self.model.quickBootstrapActivity != nil else { return }
        self.hidePanels(source: .current)
        self.activityPanel.update(force: true)
    }

    private func openBesideActivity() { self.showMainPanel(source: .current) }

    private func hidePanels(source: MimicMotionSource = .current) {
        NativeRetroHelpCoordinator.shared.hide()
        self.model.panelLayout.cancelPresentation()
        if self.model.expandedSection == .branches { self.model.expandedSection = nil }
        AIUsageTrendPopoverController.dismissAll()
        self.model.aiUsage.panelDidClose()
        self.panelMotion.setVisible(false, source: source)
    }

    /// Attached sheets own dismissal while they are open. Keep focused input available for copy and paste.
    private func hidePanelsForExternalInteraction(source: MimicMotionSource) {
        guard !self.panel.keepsOpenDuringExternalInteraction else { return }
        self.hidePanels(source: source)
    }

    private func installClickMonitors() {
        // A sheet handles Escape while open. Otherwise the panel owns it, even during a fade.
        self.keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.attachedSheet == nil, self.panelMotion.desiredVisible || self.panelMotion.isTransitioning,
                  event.window === self.panel || NSApp.keyWindow === self.panel || AIUsageTrendPopoverController.owns(event.window) || event.window == nil else { return event }
            if AIUsageTrendPopoverController.handleKey(event) { return nil }
            if NativeRetroPopupRegistry.owns(event.window) { return event }
            guard event.keyCode == 53 else { return event }
            if self.model.panelLayout.cancelPresentation() { return nil }
            if self.model.expandedSection == .branches {
                if (self.panel.firstResponder as? NSTextView)?.hasMarkedText() == true { return event }
                self.model.expandedSection = nil
                return nil
            }
            if self.model.panelLayout.expanded == .ci, self.model.ciLaunch.selected != nil, !self.model.ciLaunch.submitting {
                self.model.ciLaunch.close()
                return nil
            }
            self.hidePanels(source: .keyboard)
            return nil
        }

        self.clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.hidePanelsForExternalInteraction(source: .pointer) }
        }
        self.localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            self.panel.releaseTextInputFocus(for: event)
            if !self.panel.ownsInteraction(in: event.window), event.window !== self.activityPanel.window, event.window !== self.status.button?.window, !AIUsageTrendPopoverController.owns(event.window), !NativeRetroPopupRegistry.owns(event.window) { self.hidePanelsForExternalInteraction(source: .pointer) }
            return event
        }
    }

    /// Reuse one reference window; closing it does not affect tasks or the main panel.
    @objc
    private func showInterfaceMap() {
        if self.interfaceMapWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 700), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = text("interface.map.title")
            window.contentView = NSHostingView(rootView: InterfaceMapView().mimicWindowChrome().modifier(MimicAppearanceRoot(store: model.appearance)))
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 560, height: 700))
            window.contentMinSize = NSSize(width: 440, height: 420)
            window.center()
            self.interfaceMapWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        self.interfaceMapWindow?.makeKeyAndOrderFront(nil)
    }

    /// Setup is a separately authorized window; a repeated request reuses it.
    private func showSetup(uninstall: Bool = false) {
        guard !self.model.admissionsClosed else { return }
        if self.setupWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 600), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.title = text("setup.title"); window.contentMinSize = NSSize(width: 560, height: 520); window.center()
            self.setupWindow = window
        }
        if self.setupWindow?.isVisible != true || uninstall {
            let setup = MimicSetupModel(model: self.model)
            self.setupWindow?.contentView = NSHostingView(rootView: MimicSetupView(setup: setup, model: self.model, uninstallMode: uninstall, close: { [weak self] in self?.setupWindow?.close() }))
        }
        NSApp.activate(ignoringOtherApps: true); self.setupWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func openSetup() { self.showSetup() }
    @objc private func openMacroIsland() { self.macroIsland?.revealFromKeyboard() }
    @objc private func toggleMacroIsland() { self.macroIsland?.toggle() }

    @objc
    private func showTasks() { self.model.showHistory(source: .current) }

    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        guard model != nil else { return .terminateNow }
        if self.model.updateReserved {
            if self.model.integration?.canTerminateForUpdate == true { return .terminateNow }
            if self.model.integration?.isPreparingUpdate == true { return .terminateCancel }
            // A refused exit must reopen admission, rather than strand a completed update reservation.
            let owner = self.model.updateOwner
            if self.model.updater?.hasPendingInstallation == true { self.model.updater?.deferInstallation() }
            if let owner { self.model.integration?.releaseUpdate(owner: owner) }
            return .terminateCancel
        }
        if self.model.updater?.hasPendingInstallation == true {
            self.model.updater?.deferInstallation()
            self.model.message = text("update.quit.deferred")
            return .terminateCancel
        }
        if self.allowExit { return .terminateNow }
        if !self.model.busy && !self.model.requestingBootstrap && self.model.pendingCount == 0 && !self.model.switchingBranch && !self.model.analysis.isActive && self.model.aiSettings.checking == nil {
            if self.model.simulatorScreen.canExit, !self.model.hasUnflushedHistory, self.model.builds.admittingCount == 0 { return .terminateNow }
            DispatchQueue.main.async { self.model.stopAndExit() }
            return .terminateLater
        }
        let alert = NSAlert(); alert.messageText = text("quit.active"); alert.informativeText = text("quit.effects")
        alert.addButton(withTitle: text("stay")); alert.addButton(withTitle: text("stop.quit"))
        if NativeRetroDialog.run(alert, store: model.appearance, cancel: 0) != .alertSecondButtonReturn { return .terminateCancel }
        // Schedule after returning terminateLater so the reply cannot race the delegate response.
        DispatchQueue.main.async { self.model.stopAndExit() }
        return .terminateLater
    }

    func applicationWillTerminate(_: Notification) {
        startupTask?.cancel()
        guard model != nil else { return }
        self.statusIconAnimator?.stop()
        self.model.aiUsage.stop()
        expressMenu.close(returnFocus: false)
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let setupObserver { DistributedNotificationCenter.default().removeObserver(setupObserver) }
        if let launchObserver { DistributedNotificationCenter.default().removeObserver(launchObserver) }
        self.model.integration?.stop(); self.model.remoteTests.stop()
        self.buildPanel.stop()
        self.macroPanel.stop()
        self.macroIsland?.stop()
        self.panelMotion.stop(); self.activityPanel.stop(); self.model.panelVisibilityChanged(false); self.model.clearDiagnosticsForExit()
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }
}

/// Escape dismisses the menu without changing any task's lifetime.
final class MimicPopover: NSPanel {
    var dismiss: (() -> Void)?
    /// The picker dismisses its focused search after the selected row has handled the click.
    var preservesFieldEditorForClick: (() -> Bool)?

    var keepsOpenDuringExternalInteraction: Bool { self.attachedSheet != nil || self.hasActiveTextInput }

    /// Clicks in catalog, editor, or their child windows are part of the panel interaction.
    func ownsInteraction(in window: NSWindow?) -> Bool {
        var current = window
        while let window = current {
            if window === self { return true }
            current = window.sheetParent ?? window.parent
        }
        return false
    }

    /// A window retains its first responder when another app becomes active; key-window status is irrelevant.
    /// Text fields (including secure fields) normally expose their shared NSTextView field editor here.
    var hasActiveTextInput: Bool {
        if let editor = self.firstResponder as? NSTextView { return editor.isEditable && editor.window === self }
        if let field = self.firstResponder as? NSTextField { return field.isEditable && field.isEnabled && field.window === self }
        return false
    }

    /// SwiftUI backgrounds and buttons do not consistently end AppKit field editing themselves.
    /// Only clicks inside this panel release input; external clicks keep the copy-and-return workflow.
    func releaseTextInputFocus(for event: NSEvent) {
        guard event.window === self, event.type == .leftMouseDown || event.type == .rightMouseDown,
              self.preservesFieldEditorForClick?() != true, self.hasActiveTextInput, let root = self.contentView else { return }
        let point = root.convert(event.locationInWindow, from: nil)
        guard root.bounds.contains(point) else { return }
        // hitTest expects the receiver's superview coordinates, including for flipped hosting views.
        let hitPoint = root.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        var target = root.hitTest(hitPoint)
        while let view = target {
            if let field = view as? NSTextField, field.isEditable && field.isEnabled { return }
            if let editor = view as? NSTextView, editor.isEditable { return }
            if view is NSScroller { return }
            target = view.superview
        }
        self.makeFirstResponder(nil)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { self.dismiss?() }
}

// Offline packaging check exits before opening UI, user settings, Keychain or the bridge.
if CommandLine.arguments.contains("--check-resources") {
    let checks: [String: Bool] = [
        "app": MimicResources.bundle.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: "ru") != nil,
        "core": MimicCoreResources.bundle.url(forResource: "pricing_supplement", withExtension: "json") != nil,
        "identity": Bundle.main.bundleIdentifier == "local.vmaslov.Mimic",
        "packagedApp": MimicResources.bundle.bundleURL.deletingLastPathComponent().standardizedFileURL == Bundle.main.bundleURL.appendingPathComponent("Contents/Resources").standardizedFileURL,
        "packagedCore": MimicCoreResources.bundle.bundleURL.deletingLastPathComponent().standardizedFileURL == Bundle.main.bundleURL.appendingPathComponent("Contents/Resources").standardizedFileURL,
        "panelTokens": MimicCoreResources.bundle.url(forResource: "panel-design-tokens", withExtension: "json") != nil,
        "r1Artwork": NativeRetro.image("close-normal", appearance: .windowsXP) != nil && NativeRetro.image("close-normal", appearance: .windows95) != nil,
        "windows95Fonts": NativeRetro.missingFonts(.windows95).isEmpty,
        "toolArtwork": MimicResources.bundle.url(forResource: "tool-generation", withExtension: "svg") != nil
    ]
    if let data = try? JSONSerialization.data(withJSONObject: checks, options: .sortedKeys) { FileHandle.standardOutput.write(data + Data([10])) }
    exit(checks.values.allSatisfy { $0 } ? 0 : 1)
}

#if DEBUG
if CommandLine.arguments.contains("--branch-picker-fixture") {
    _ = NSApplication.shared
    BranchPickerAcceptance.run(); exit(0)
}
if Bundle.main.bundleIdentifier == "local.vmaslov.MimicR1SurfaceFixture" {
    _ = NSApplication.shared
    NativeR1DesktopAcceptance.run(); exit(0)
}
if Bundle.main.bundleIdentifier == "local.vmaslov.MimicUpdateFixture" {
    MimicUpdateAcceptance.run(); exit(0)
}
#endif
let application = NSApplication.shared
// Development deployment refreshes the existing plugin without creating a task owner or UI.
if CommandLine.arguments.contains("--refresh-codex-plugin") {
    application.setActivationPolicy(.prohibited)
    Task { @MainActor in
        do {
            let root = try MimicPluginExporter.export(app: Bundle.main.bundleURL, readme: text("mcp.install.instructions"), description: text("mcp.plugin.description"), shortDescription: text("mcp.plugin.shortDescription"))
            guard let codex = MimicPluginInstaller.findCodex() else { throw MimicBridgeError.unavailable }
            try await MimicPluginInstaller.install(marketplace: root, codex: codex)
            exit(0)
        } catch {
            FileHandle.standardError.write(Data((text("mcp.error.export") + "\n").utf8))
            exit(1)
        }
    }
    application.run()
    exit(1)
}
let delegate: AppDelegate
#if DEBUG
if CommandLine.arguments.contains("--simulator-acceptance") {
    Task { await SimulatorAcceptance.run(); application.terminate(nil) }
    application.run(); exit(0)
}

#endif

// Acquire before constructing TaskCoordinator: a losing launch cannot create UI, a queue or a listener.
let instanceLock: MimicInstanceLock
do {
    if let owner = try MimicInstanceLock.acquire() { instanceLock = owner }
    else {
        let launch = MimicApplicationLaunch(arguments: CommandLine.arguments)
        if launch == .background { exit(0) }
        application.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await launch.forward(); exit(0) }
            catch { FileHandle.standardError.write(Data((text("launch.error.unavailable") + "\n").utf8)); exit(1) }
        }
        application.run()
        exit(0)
    }
} catch {
    FileHandle.standardError.write(Data((text("launch.error.lock") + "\n").utf8))
    exit(1)
}

#if DEBUG
if (Bundle.main.bundleIdentifier == "local.vmaslov.MimicGlassPreview" || Bundle.main.bundleIdentifier == "local.vmaslov.MimicRedesignPreview" || Bundle.main.bundleIdentifier == "local.vmaslov.MimicMotionPreview") || Bundle.main.bundleIdentifier == "local.vmaslov.MimicInlinePreview" || CommandLine.arguments.contains("--preview-bootstrap") || Bundle.main.bundleIdentifier == "local.vmaslov.MimicPreview" || Bundle.main.bundleIdentifier == "local.vmaslov.MimicConfigurationPreview" || Bundle.main.bundleIdentifier == "local.vmaslov.MimicResultPreview" {
    let previewModel = TaskCoordinator(directory: FileManager.default.temporaryDirectory.appendingPathComponent("Mimic-UI-Preview"), defaults: UserDefaults(suiteName: "Mimic-UI-Preview") ?? .standard)
    if Bundle.main.bundleIdentifier == "local.vmaslov.MimicInlinePreview" || (Bundle.main.bundleIdentifier == "local.vmaslov.MimicGlassPreview" || Bundle.main.bundleIdentifier == "local.vmaslov.MimicRedesignPreview" || Bundle.main.bundleIdentifier == "local.vmaslov.MimicMotionPreview") { previewModel.installInlinePanelPreview() }
    else if Bundle.main.bundleIdentifier == "local.vmaslov.MimicResultPreview" { previewModel.installTaskResultPreview() }
    else { previewModel.installBootstrapPreview(configuration: Bundle.main.bundleIdentifier == "local.vmaslov.MimicConfigurationPreview") }
    delegate = AppDelegate(model: previewModel)
} else { delegate = AppDelegate() }
#else
delegate = AppDelegate()
#endif
application.delegate = delegate
// Keep the weak application delegate alive throughout the event loop.
withExtendedLifetime((delegate, instanceLock)) {
    application.run()
}
