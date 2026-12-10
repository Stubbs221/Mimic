// Created by Василий Маслов on 06.10.2026.
import AppKit
import ApplicationServices
import Foundation
import SwiftUI
import Testing
import MimicCore
@testable import Mimic

@Suite(.serialized) @MainActor struct PanelGridTests {
    /// The actual hosted grid's lift/move/end callbacks commit the geometry shown by its placeholder.
    @Test func fiftyHostedDropsCommitShownPlacement() async throws {
        let suite = "PanelDrop50-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let model = TaskCoordinator(directory: directory, defaults: defaults)
        model.aiUsage.stop(); model.motionSettings.reduceMotionOverride = false
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        func bridge(in view: NSView) -> PanelDragBridge.TrackingView? {
            if let bridge = view as? PanelDragBridge.TrackingView { return bridge }
            return view.subviews.lazy.compactMap { bridge(in: $0) }.first
        }
        for index in 0..<50 {
            let layout = PanelLayoutController(defaults: defaults)
            layout.begin(); layout.reset(); layout.finish()
            let resizing = index.isMultiple(of: 5)
            let store = PanelFrameStore(), source: PanelBlockKind = resizing ? .bootstrap : index.isMultiple(of: 2) ? .utils : .ci
            let destination: PanelBlockKind = index.isMultiple(of: 2) ? .simulators : .builds
            let root = NSHostingView(rootView: PanelGrid(model: model, layout: layout, frameStore: store)
                .environment(\.mimicPanelAppearance, .tileGrid).frame(width: 528))
            let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: 528, height: 800), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = root; window.orderFront(nil)
            defer { window.contentView = nil; window.close() }
            try await Task.sleep(for: .milliseconds(35)); root.layoutSubtreeIfNeeded(); await Task.yield()
            let input = try #require(bridge(in: root)), sourceFrame = try #require(store.logical[source.rawValue])
            let targetFrame = try #require(store.logical[destination.rawValue])
            let press = CGPoint(x: sourceFrame.minX + 28, y: sourceFrame.minY + 20)
            let point = resizing ? CGPoint(x: 510, y: 28) : CGPoint(x: targetFrame.midX, y: targetFrame.midY)
            input.callbacks.lift(source, press, press, 10)
            try await Task.sleep(for: .milliseconds(20)); root.layoutSubtreeIfNeeded(); await Task.yield()
            input.callbacks.move(point, point, 10.02, true)
            if resizing { input.callbacks.move(point, point, 10.28, true) }
            try await Task.sleep(for: .milliseconds(25)); root.layoutSubtreeIfNeeded(); await Task.yield()
            let shown = layout.layout
            #expect(layout.dragAccepted && shown.rows != layout.saved.rows, "drop \(index)")
            let placeholder = try #require(store.logical[source.rawValue])
            let inset: CGFloat = index.isMultiple(of: 3) ? 1 : placeholder.width / 2
            let release = CGPoint(x: placeholder.minX + inset, y: placeholder.midY)
            input.callbacks.move(release, release, resizing ? 10.29 : 10.04, true)
            input.callbacks.end(release, release, resizing ? 10.3 : 10.05)
            #expect(layout.saved.rows == shown.rows && layout.dragging == nil, "drop \(index) saves shown placement")
            #expect(Set(layout.saved.blocks) == Set(PanelLayout.standard(for: .desktop).blocks))
        }
    }

    // MARK: - Approved B2 tile management

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIMIC_K1_THEME"] != nil))
    func k1CatalogAtStandardScaleInEveryTheme() async throws {
        let suite = "K1-" + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let defaults = try #require(UserDefaults(suiteName: suite))
        let model = TaskCoordinator(directory: directory, defaults: defaults)
        let layout = model.panelLayout
        model.aiUsage.stop()
        model.motionSettings.reduceMotionOverride = true
        model.projects = [.init(path: directory.path)]
        model.selectedProjectPath = directory.path
        model.activeProfile = try Profile11Fixture.snapshot(directory: directory)
        model.panelVisibilityChanged(true)
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        _ = NSApplication.shared
        let originalActivation = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        NSApp.finishLaunching()
        defer { NSApp.setActivationPolicy(originalActivation) }
        let output = ProcessInfo.processInfo.environment["MIMIC_K1_RENDER_DIR"].map { URL(fileURLWithPath: $0) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }

        let requested = try #require(ProcessInfo.processInfo.environment["MIMIC_K1_THEME"])
        let themes: [(String, PanelAppearance, ColorScheme)] = [("bLight", .tileGrid, .light), ("bDark", .tileGrid, .dark),
                                                               ("windows95", .windows95, .light), ("windowsXP", .windowsXP, .light)]
        let (name, appearance, scheme) = try #require(themes.first { $0.0 == requested })
        model.appearance.select(appearance)
        for block in layout.saved.blocks {
            layout.toggleRemoval()
            try #require(layout.remove(block), Comment(rawValue: name))
        }
        let initialRevision = layout.saved.revision
        let host = NSHostingView(rootView: MimicPanel(model: model).frame(height: 400)
            .modifier(MimicAppearanceRoot(store: model.appearance))
            .environment(\.colorScheme, scheme).environment(\.mimicTextScale, 1))
        let window = MimicPopover(contentRect: .init(x: 240, y: 220, width: 560, height: 400),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.acceptsMouseMovedEvents = true
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        try #require(window.isKeyWindow)
        let app = AXUIElementCreateApplication(getpid())
        func ax(_ id: String) -> AXUIElement? { catalogAX(app, id: id) }
        func press(_ id: String) throws {
            let target = try #require(ax(id), Comment(rawValue: "\(name) \(id)"))
            try #require(AXUIElementPerformAction(target, kAXPressAction as CFString) == .success)
        }
        func save(_ state: String) throws {
            guard let output else { return }
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent("\(name)-\(state).png"))
        }
        if ax("panel.tiles.add") == nil {
            try save("initial")
            print("K1 AX \(catalogAXTree(app))")
        }
        try await catalogWait { ax("panel.tiles.add") != nil }
        layout.toggleCatalog()
        try await catalogWait { layout.catalogVisible && ax("panel.catalog.search") != nil }
        try await catalogWait { (window.firstResponder as? NSTextView)?.isFieldEditor == true }
        let viewport = try #require(descendants(host).compactMap { $0 as? NSScrollView }.first { scroll in
            scroll.bounds.width >= 290 && scroll.bounds.width <= 293 && scroll.bounds.height <= 208 && scroll.bounds.height > 100
        })
        let document = try #require(viewport.documentView)
        #expect(document.bounds.height > viewport.contentView.bounds.height)
        let rails = descendants(viewport).compactMap { $0 as? NativeRetroScrollbar }.filter { !$0.isHidden }
        #expect(rails.count == (appearance.isRetro ? 1 : 0))
        if let rail = rails.first {
            let expected = max(17, (rail.bounds.height - 34) * viewport.contentView.bounds.height / document.bounds.height)
            #expect(abs(rail.thumb.height - expected) <= 1)
        }
        try save("ready")
        let firstAction = try #require(ax("panel.catalog.bootstrap"))
        if appearance == .windows95 {
            print("N/A K1 hover macOS \(name) at 100%: Win95 standard buttons only change their bevel on press.")
        } else if try await catalogHoverPaints(firstAction, host: host, window: window, appearance: appearance) {
            try save("hover")
            print("PASS K1 hover macOS \(name) at 100%")
        }
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("нет-такой-плашки", replacementRange: NSRange(location: 0, length: 0))
        try await catalogWait { ax("panel.catalog.no-results") != nil }
        try save("no-results")
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
        window.sendEvent(escape)
        try await catalogWait { !layout.catalogVisible }
        try await catalogWait { ax("panel.tiles.add").flatMap { catalogAXValue($0, kAXFocusedAttribute) as? Bool } == true }
        #expect(layout.saved.revision == initialRevision)

        layout.toggleCatalog()
        try await catalogWait { ax("panel.catalog.bootstrap") != nil }
        let second = PanelLayoutController(defaults: defaults)
        try #require(second.add(.builds))
        try press("panel.catalog.bootstrap")
        try await catalogWait { ax("panel.catalog.conflict") != nil }
        #expect(layout.catalogVisible && layout.saved == second.saved)
        #expect(!layout.saved.blocks.contains(.bootstrap))
        try save("revision-conflict")

        // Test the saved layout after dismissing the real host. The alternate states
        // below mount only the catalogue so the synthetic all-added layout cannot
        // wake unrelated tool views in the disposable window.
        window.contentView = nil
        try #require(layout.add(.bootstrap))
        #expect(!layout.catalogVisible)
        #expect(layout.saved.blocks.contains(.bootstrap) && layout.saved.revision == initialRevision + 2)
        #expect(PanelLayoutController(defaults: defaults).saved == layout.saved)
        #expect(model.records.isEmpty)
        let missing = layout.availableBlocks
        layout.begin()
        layout.edit { next in for block in missing { try next.add(block) } }
        layout.finish()
        layout.toggleCatalog()
        let allAdded = NSHostingView(rootView: PanelTileCatalog(model: model, layout: layout).padding(16).frame(width: 324)
            .environment(\.mimicPanelAppearance, appearance).environment(\.colorScheme, scheme).environment(\.mimicTextScale, 1))
        window.contentView = allAdded
        try await catalogWait { layout.catalogVisible && ax("panel.catalog.search") == nil && ax("panel.catalog.close") != nil }
        #expect(layout.availableBlocks.isEmpty)
        try #require(layout.cancelPresentation())
        print("PASS K1 macOS \(name) at 100% ready focus pressed no-results revision-conflict all-added")
    }

    /// Compare just the action's interior so the blinking search caret cannot affect the result.
    private func catalogHoverPaints(_ node: AXUIElement, host: NSView, window: NSWindow, appearance: PanelAppearance) async throws -> Bool {
        guard let position = catalogAXValue(node, kAXPositionAttribute), let size = catalogAXValue(node, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return false }
        var topLeft = CGPoint.zero, extent = CGSize.zero
        try #require(AXValueGetValue(position as! AXValue, .cgPoint, &topLeft))
        try #require(AXValueGetValue(size as! AXValue, .cgSize, &extent))
        let center = CGPoint(x: topLeft.x + extent.width / 2, y: topLeft.y + extent.height / 2)
        let appKit = CGPoint(x: center.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - center.y)
        let local = host.convert(window.convertPoint(fromScreen: appKit), from: nil)
        guard host.bounds.contains(local) else { return false }
        let left = local.x - extent.width / 2
        let pixelY = (host.isFlipped ? local.y : host.bounds.height - local.y) / host.bounds.height
        func sample() throws -> [NSColor?] {
            host.displayIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return [CGFloat(1.5), 2.5, 4, 7, 12].map { inset in
                let x = (left + inset) / host.bounds.width
                return bitmap.colorAt(x: Int(x * CGFloat(bitmap.pixelsWide)), y: Int(pixelY * CGFloat(bitmap.pixelsHigh)))
            }
        }
        let original = CGEvent(source: nil)?.location
        defer {
            if let original {
                CGWarpMouseCursorPosition(original)
                CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: original, mouseButton: .left)?.postToPid(getpid())
            }
        }
        let away = CGPoint(x: topLeft.x - 48, y: center.y)
        func move(_ point: CGPoint) throws {
            if CGPreflightPostEventAccess(),
               let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) {
                event.post(tap: .cghidEventTap)
                return
            }
            CGWarpMouseCursorPosition(point)
            let location = window.convertPoint(fromScreen: CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - point.y))
            let event = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
            window.sendEvent(event)
        }
        try move(away)
        try await Task.sleep(for: .milliseconds(150))
        let idle = try sample()
        try move(center)
        if appearance == .windowsXP,
           let native = descendants(host).compactMap({ $0 as? NativeRetroControl }).first(where: {
               $0.convert($0.bounds, to: host).contains(local)
           }),
           let event = NSEvent.enterExitEvent(with: .mouseEntered, location: host.convert(local, to: nil), modifierFlags: [],
               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
               context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) {
            native.mouseEntered(with: event)
        }
        try await Task.sleep(for: .milliseconds(250))
        return try sample() != idle
    }

    private func catalogWait(sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(15)) }
        try #require(condition(), sourceLocation: sourceLocation)
    }

    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    private func catalogAXValue(_ node: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    private func catalogAX(_ node: AXUIElement, id: String, depth: Int = 0) -> AXUIElement? {
        guard depth < 30 else { return nil }
        if catalogAXValue(node, kAXIdentifierAttribute) as? String == id { return node }
        let attribute = depth == 0 ? kAXWindowsAttribute : kAXChildrenAttribute
        return (catalogAXValue(node, attribute) as? [AXUIElement] ?? []).lazy
            .compactMap { self.catalogAX($0, id: id, depth: depth + 1) }.first
    }

    private func catalogAXTree(_ node: AXUIElement, depth: Int = 0) -> [String] {
        guard depth < 16 else { return [] }
        let role = catalogAXValue(node, kAXRoleAttribute) as? String ?? ""
        let id = catalogAXValue(node, kAXIdentifierAttribute) as? String ?? ""
        let title = catalogAXValue(node, kAXTitleAttribute) as? String ?? ""
        let value = catalogAXValue(node, kAXValueAttribute) as? String ?? ""
        let description = catalogAXValue(node, kAXDescriptionAttribute) as? String ?? ""
        let attribute = depth == 0 ? kAXWindowsAttribute : kAXChildrenAttribute
        return ["\(role) \(id) \(title) \(value) \(description)"] + (catalogAXValue(node, attribute) as? [AXUIElement] ?? [])
            .flatMap { catalogAXTree($0, depth: depth + 1) }
    }

    // MARK: - W2 branch picker

    @Test func w2PickerPublishesFocusDisabledLoadingAndErrorsInEveryTheme() async throws {
        let suite = "W2-AX-" + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let defaults = try #require(UserDefaults(suiteName: suite))
        let model = TaskCoordinator(directory: directory, defaults: defaults)
        model.aiUsage.stop()
        let project = ProjectContext(path: directory.path, branch: "feature/payment-summary")
        model.projects = [project]
        model.selectedProjectPath = project.path
        model.localBranches = [LocalBranch(name: project.branch), LocalBranch(name: "develop")]
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        _ = NSApplication.shared
        let originalActivation = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        NSApp.finishLaunching()
        defer { NSApp.setActivationPolicy(originalActivation) }
        for (name, appearance, scheme) in [("bLight", PanelAppearance.tileGrid, ColorScheme.light),
                                            ("bDark", .tileGrid, .dark), ("windows95", .windows95, .light), ("windowsXP", .windowsXP, .light)] {
            model.gitSummary = GitSummary(porcelain: "")
            model.branchSearch = ""
            model.branchError = ""
            model.loadingBranches = false
            let host = NSHostingView(rootView: BranchPicker(model: model).padding(16).frame(width: 360)
                .environment(\.mimicPanelAppearance, appearance).environment(\.colorScheme, scheme).environment(\.mimicTextScale, 1))
            let window = MimicPopover(contentRect: .init(x: 240, y: 220, width: 360, height: 400),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.acceptsMouseMovedEvents = true
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            defer { window.orderOut(nil); window.contentView = nil; window.close() }
            let app = AXUIElementCreateApplication(getpid())
            func ax(_ id: String) -> AXUIElement? { catalogAX(app, id: id) }
            try await catalogWait { ax("branch.search") != nil && window.firstResponder is NSTextView }
            let target = try #require(ax("branch.select.develop"))
            #expect(catalogAXValue(target, kAXEnabledAttribute) as? Bool == true)
            if try await catalogHoverPaints(target, host: host, window: window, appearance: appearance) {
                print("PASS W2 hover macOS \(name) at 100%")
            }
            model.gitSummary = nil
            try await catalogWait { ax("branch.select.develop").flatMap { catalogAXValue($0, kAXEnabledAttribute) as? Bool } == false }
            #expect(model.branchSwitch.operations.isEmpty)
            model.loadingBranches = true
            try await catalogWait { ax("branch.select.develop") == nil && catalogAXTree(app).joined().contains(text("branch.picker.loading")) }
            model.loadingBranches = false
            model.branchError = "Не удалось прочитать ветки фикстуры."
            try await catalogWait { ax("branch.error") != nil && ax("branch.retry") != nil }
            #expect(catalogAXTree(app).joined().contains(model.branchError))
            #expect(ax("branch.rebase") != nil && ax("branch.close") != nil)
            print("PASS W2 macOS \(name) at 100% focus disabled loading error")
        }
    }

    // MARK: - Cleanup Mini

    @Test func cleanupMiniShowsProgressInterlockAndResultsInEveryTheme() async throws {
        let suite = "CleanupMini-" + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let defaults = try #require(UserDefaults(suiteName: suite))
        let model = TaskCoordinator(directory: directory, defaults: defaults)
        let project = ProjectContext(path: directory.path)
        model.aiUsage.stop()
        model.motionSettings.reduceMotionOverride = true
        model.projects = [project]
        model.selectedProjectPath = project.path
        model.activeProfile = try Profile11Fixture.snapshot(directory: directory)
        model.panelVisibilityChanged(true)
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        _ = NSApplication.shared
        let originalActivation = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        NSApp.finishLaunching()
        defer { NSApp.setActivationPolicy(originalActivation) }
        let output = ProcessInfo.processInfo.environment["MIMIC_CLEANUP_RENDER_DIR"].map { URL(fileURLWithPath: $0) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        for (name, appearance, scheme) in [("bLight", PanelAppearance.tileGrid, ColorScheme.light),
                                            ("bDark", .tileGrid, .dark), ("windows95", .windows95, .light), ("windowsXP", .windowsXP, .light)] {
            model.records = []
            model.readiness = [.derivedDataCleanup: [], .fullCleanup: []]
            let host = NSHostingView(rootView: CleanupCardView(model: model).padding(12).frame(width: 158, height: 160)
                .modifier(PanelCardBackground(block: .cleanup))
                .environment(\.mimicPanelAppearance, appearance).environment(\.colorScheme, scheme).environment(\.mimicTextScale, 1))
            let window = MimicPopover(contentRect: .init(x: 240, y: 220, width: 158, height: 160),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.acceptsMouseMovedEvents = true
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            defer { window.orderOut(nil); window.contentView = nil; window.close() }
            let app = AXUIElementCreateApplication(getpid())
            func ax(_ id: String) -> AXUIElement? { catalogAX(app, id: id) }
            let launchID = "cleanup.launch.derivedDataCleanup"
            try await catalogWait { ax(launchID) != nil }
            let launch = try #require(ax(launchID))
            #expect(catalogAXValue(launch, kAXEnabledAttribute) as? Bool == true)
            if appearance == .windows95 {
                print("N/A Cleanup hover macOS \(name) at 100%: Win95 standard buttons use the same bevel until pressed.")
            } else if try await catalogHoverPaints(launch, host: host, window: window, appearance: appearance) {
                print("PASS Cleanup hover macOS \(name) at 100%")
            }
            func focus(_ button: AXUIElement) async throws -> Bool {
                if appearance.isRetro, let control = descendants(host).compactMap({ $0 as? NativeRetroControl }).last {
                    return window.makeFirstResponder(control) && window.firstResponder === control
                }
                guard AXUIElementSetAttributeValue(button, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else { return false }
                try await Task.sleep(for: .milliseconds(60))
                return catalogAXValue(button, kAXFocusedAttribute) as? Bool == true
            }
            if try await focus(launch) {
                print("PASS Cleanup focus macOS \(name) Mini at 100%")
            }
            model.readiness = [.derivedDataCleanup: ["Нет доступа"], .fullCleanup: ["Нет доступа"]]
            try await catalogWait { catalogAXValue(launch, kAXEnabledAttribute) as? Bool == false }
            #expect(!model.canLaunchTool(.derivedDataCleanup) && !model.canLaunchTool(.fullCleanup))
            #expect(model.records.isEmpty && model.activeCleanup == nil)
            var running = TaskRecord(action: .derivedDataCleanup, project: project)
            running.status = .running
            model.records = [running]
            try await catalogWait { ax("cleanup.progress") != nil && ax("cleanup.cancel") != nil }
            #expect(ax(launchID) == nil)
            #expect(model.cleanupProgress[running.id] == nil)
            let cancel = try #require(ax("cleanup.cancel"))
            if try await focus(cancel) {
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    let event = try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                        characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
                    window.sendEvent(event)
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            if model.records.first?.status == .cancelled {
                print("PASS Cleanup press macOS \(name) Mini at 100%")
            } else {
                model.cancel(id: running.id)
            }
            try await catalogWait { model.records.first?.status == .cancelled && ax("cleanup.result") != nil }
            let other = ProjectContext(path: directory.appendingPathComponent("Other").path)
            var elsewhere = TaskRecord(action: .fullCleanup, project: other)
            elsewhere.status = .running
            model.records = [elsewhere]
            try await catalogWait { ax("cleanup.cancel") == nil && catalogAXTree(app).joined().contains(text("cleanup.otherCheckout")) }
            running.status = .failed
            running.finishedAt = Date()
            model.records = [running]
            try await catalogWait { ax("cleanup.result") != nil }
            let outcome = try #require(ax("cleanup.result"))
            let label = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { catalogAXValue(outcome, $0) as? String }.joined()
            #expect(label.contains(text("status.failed")))
            #expect(host.fittingSize == CGSize(width: 158, height: 160))
            if let output {
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: output.appendingPathComponent("\(name)-error.png"))
            }
            print("PASS Cleanup macOS \(name) Mini at 100% ready disabled loading empty error; cancellation outcome")
        }
    }

    @Test func directRemovalAddAndEscapePreserveExecutionDraftsAndCodexLayout() throws {
        let suite = "PanelB2Placement-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let model = TaskCoordinator(directory: root, defaults: defaults), layout = model.panelLayout
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        var task = TaskRecord(action: .bootstrap, project: .init(path: root.path)); task.status = .running
        model.records = [task]; model.selectedTaskID = task.id; model.generatorName = "СохранённыйЧерновик"
        let terminal = model.bootstrapTerminal(for: task), codex = layout.store.load(.codex), original = layout.saved
        layout.toggleRemoval(); layout.beginDrag(.bootstrap)
        #expect(layout.removing && layout.dragging == nil)
        #expect(layout.cancelPresentation() && !layout.removing && layout.saved == original)
        #expect(!layout.cancelPresentation() && !layout.remove(.bootstrap))
        layout.toggleRemoval(); #expect(layout.remove(.bootstrap))
        #expect(!layout.removing && !layout.saved.blocks.contains(.bootstrap) && layout.saved.revision == original.revision + 1)
        #expect(layout.availableBlocks.contains(.bootstrap))
        #expect(model.records.first?.status == .running && model.selectedTaskID == task.id)
        #expect(model.generatorName == "СохранённыйЧерновик" && model.bootstrapTerminal(for: task) === terminal)
        #expect(layout.store.load(.codex) == codex)
        layout.toggleCatalog(); #expect(layout.catalogVisible && layout.add(.bootstrap) && !layout.catalogVisible)
        let restored = layout.saved
        #expect(restored.blocks.contains(.bootstrap) && restored.revision == original.revision + 2)
        #expect(!layout.add(.bootstrap) && layout.saved == restored)
        #expect(PanelLayoutController(defaults: defaults).saved == restored)
        for block in restored.blocks { layout.toggleRemoval(); #expect(layout.remove(block)) }
        layout.toggleRemoval(); #expect(layout.saved.blocks.isEmpty && !layout.removing)
        #expect(Set(layout.availableBlocks) == Set(PanelBlockKind.catalog(for: .desktop)))
    }

    @Test func directTileSelectionsRejectStaleRevisionAndRetainNewerLayout() throws {
        let suite = "PanelB2Conflict-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = PanelLayoutController(defaults: defaults), second = PanelLayoutController(defaults: defaults)
        second.toggleRemoval(); #expect(second.remove(.ci))
        first.toggleRemoval(); #expect(!first.remove(.bootstrap))
        #expect(first.saved == second.saved && first.saved.blocks.contains(.bootstrap) && !first.message.isEmpty)
        #expect(first.cancelPresentation())
        first.toggleCatalog(); second.toggleCatalog(); #expect(second.add(.ci))
        #expect(!first.add(.ci) && first.saved == second.saved && !first.message.isEmpty)
    }

    /// Real native snapshots exercise bounded chrome and overlays with disposable data and no admitted work.
    @Test func b2ChromeRendersLongBranchEmptyCatalogRemovalAndLargeText() async throws {
        let suite = "PanelB2Renders-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite).appendingPathComponent("ExampleProject")
        let model = TaskCoordinator(directory: root, defaults: defaults), layout = model.panelLayout
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        model.projects = [.init(path: root.path, branch: "feature/vmaslov/IOS-20658-another-one-svpk-nav-issue")]; model.selectedProjectPath = root.path
        model.activeProfile = try Profile11Fixture.snapshot(directory: root)
        model.appearance.select(.tileGrid); model.motionSettings.reduceMotionOverride = true; model.aiUsage.stop()
        let output = URL(fileURLWithPath: "/private/tmp/MimicChromeB2-native")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let initialBlocks = Set(layout.saved.blocks)
        for state in ["idle", "draft", "active", "removal", "catalog-all", "branch", "catalog", "empty", "large", "extra-large", "diagnostics-large", "catalog-large", "branch-large", "unavailable"] {
            layout.cancelPresentation(); layout.cancel(); model.expandedSection = nil; model.records = []
            model.frameDiagnostics.enabled = state == "diagnostics-large"
            if state == "branch" {
                for block in layout.saved.blocks where !initialBlocks.contains(block) { layout.toggleRemoval(); #expect(layout.remove(block)) }
            }
            var scale: CGFloat = 1
            if state == "draft" { layout.begin() }
            if state == "active" {
                var task = TaskRecord(action: .bootstrap, project: model.project!); task.status = .running; task.startedAt = Date().addingTimeInterval(-72); model.records = [task]
            }
            if state == "removal" { layout.toggleRemoval() }
            if state == "catalog-all" { for block in layout.availableBlocks { #expect(layout.add(block)) }; layout.toggleCatalog(); #expect(layout.availableBlocks.isEmpty) }
            if state == "branch" { model.expandedSection = .branches }
            if state == "catalog" { layout.toggleRemoval(); #expect(layout.remove(.ci)); layout.toggleCatalog() }
            if state == "empty" { for block in layout.saved.blocks { layout.toggleRemoval(); #expect(layout.remove(block)) } }
            if state == "large" || state == "extra-large" || state == "diagnostics-large" {
                for block in layout.availableBlocks { #expect(layout.add(block)) }
                scale = state == "large" ? 1.4 : 2
            }
            if state == "catalog-large" { scale = 2; layout.toggleRemoval(); #expect(layout.remove(.ci)); layout.toggleCatalog() }
            if state == "branch-large" { scale = 2; model.expandedSection = .branches }
            if state == "branch" || state == "branch-large" {
                model.localBranches = [LocalBranch(name: model.project!.branch)] + (1...40).map { LocalBranch(name: "feature/разработка-очень-длинного-названия-ветки-\($0)") }
            }
            if state == "unavailable" { model.projects = []; model.selectedProjectPath = "" }
            #expect(MimicFooter(model: model).hasActivity == (state == "active"))
            for scheme in [ColorScheme.light, .dark] {
                // Closing each real window dismisses its transient mode; reopen it for the next theme.
                if state == "removal", !layout.removing { layout.toggleRemoval() }
                if state.hasPrefix("catalog"), !layout.catalogVisible { layout.toggleCatalog() }
                let host = NSHostingView(rootView: MimicPanel(model: model).frame(height: 820).modifier(MimicAppearanceRoot(store: model.appearance)).environment(\.colorScheme, scheme).environment(\.mimicTextScale, scale))
                let window = NSWindow(contentRect: .init(x: -10000, y: -10000, width: 560, height: 820), styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua); window.contentView = host; window.orderFront(nil)
                try await Task.sleep(for: .milliseconds(150)); host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
                #expect(layout.catalogVisible == state.hasPrefix("catalog"))
                #expect(layout.removing == (state == "removal"))
                #expect(abs(host.fittingSize.width - 560) < 1)
                let header = NSHostingView(rootView: TileGridIdentity(model: model).frame(width: 528).modifier(MimicAppearanceRoot(store: model.appearance)).environment(\.mimicTextScale, scale))
                #expect(abs(header.fittingSize.width - 528) < 1 && header.fittingSize.height <= max(32, 24 * scale) + 1)
                let footer = NSHostingView(rootView: MimicFooter(model: model).frame(width: 560).modifier(MimicAppearanceRoot(store: model.appearance)).environment(\.mimicTextScale, scale))
                #expect(footer.fittingSize.width == 560 && footer.fittingSize.height < (state == "active" ? 100 : 85))
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds)); host.cacheDisplay(in: host.bounds, to: bitmap)
                try #require(bitmap.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent(state + (scheme == .dark ? "-dark.png" : "-light.png")))
                window.contentView = nil; window.close()
                try await Task.sleep(for: .milliseconds(20))
            }
        }
    }

    @Test func resizePreviewSameTargetSaveCancelDraftAndConflictAreTransactional() throws {
        let suite = "PanelDragResize-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = PanelLayoutController(defaults: defaults), origin = controller.saved
        let target = PanelInsertionTarget.boundary(before: origin.rows[1].id)
        controller.beginDrag(.bootstrap)
        controller.previewDrag(at: target, size: .full, miniSlot: 1)
        controller.previewDrag(at: target, size: .mini, miniSlot: 1)
        #expect(controller.layout.rows.first?.slots[1] == .bootstrap); #expect(controller.saved == origin)
        controller.previewDrag(at: nil, size: .mini, miniSlot: 1)
        #expect(controller.layout.size(of: .bootstrap) == .mini)
        controller.previewDrag(at: target, size: .mini, miniSlot: 1)
        controller.previewDrag(at: target, size: .full, miniSlot: 1)
        #expect(controller.layout == origin)
        controller.finishDrag(); #expect(controller.saved.revision == 0)
        controller.beginDrag(.bootstrap); controller.previewDrag(at: target, size: .mini, miniSlot: 1); controller.finishDrag()
        #expect(controller.saved.size(of: .bootstrap) == .mini); #expect(controller.saved.revision == 1)
        let saved = controller.saved
        controller.begin(); controller.beginDrag(.bootstrap); controller.previewDrag(at: target, size: .full); controller.finishDrag()
        #expect(controller.saved == saved); #expect(controller.draft?.size(of: .bootstrap) == .full)
        controller.cancel(); #expect(controller.layout == saved)
        controller.beginDrag(.bootstrap); controller.previewDrag(at: target, size: .full); controller.cancelDrag()
        #expect(controller.layout == saved)
        controller.beginDrag(.bootstrap); controller.previewDrag(at: target, size: .full)
        var other = saved; other.remove(.ci)
        let latest = try controller.store.save(other, for: .desktop, expectedRevision: saved.revision)
        controller.finishDrag(); #expect(controller.saved == latest); #expect(!controller.message.isEmpty)
    }
    @Test func directReorderCancelSaveDraftAndConflictAreSeparateTransactions() throws {
        let suite = "PanelDirectDrag-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = PanelLayoutController(defaults: defaults), original = controller.saved
        controller.expanded = .builds
        controller.beginDrag(.utils); controller.previewDrag(at: .slot(row: original.rows[2].id, slot: 1))
        #expect(controller.layout.rows != original.rows); #expect(controller.saved == original)
        #expect(controller.expanded == .builds); #expect(controller.cancelDrag()); #expect(controller.layout == original)
        controller.beginDrag(.utils); controller.previewDrag(at: .slot(row: original.rows[1].id, slot: 0)); controller.finishDrag()
        #expect(controller.saved.revision == 0)
        controller.beginDrag(.utils); controller.previewDrag(at: .slot(row: original.rows[2].id, slot: 1)); controller.finishDrag()
        #expect(controller.saved.revision == 1); #expect(controller.dragging == nil)
        let saved = controller.saved
        controller.begin(); controller.beginDrag(.ci); controller.previewDrag(at: .boundary(before: nil)); controller.finishDrag()
        #expect(controller.saved == saved); #expect(controller.draft?.rows != saved.rows)
        controller.cancel(); #expect(controller.layout == saved)
        controller.beginDrag(.builds); controller.previewDrag(at: .boundary(before: nil))
        var other = saved; other.remove(.ci)
        let latest = try controller.store.save(other, for: .desktop, expectedRevision: saved.revision)
        controller.finishDrag(); #expect(controller.saved == latest); #expect(!controller.message.isEmpty)
    }
    @Test func nativeEditingCancelSaveAndHiddenToolDoNotOwnExecution() throws {
        let suite = "PanelGrid-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let model = TaskCoordinator(directory: root, defaults: defaults), controller = model.panelLayout
        var running = TaskRecord(action: .format, project: .init(path: root.path)); running.status = .running; model.records = [running]
        model.generatorName = "СохранённыйЧерновик"; controller.open(.builds)
        let original = controller.saved
        controller.begin(); controller.edit { $0.remove(.builds); try $0.resize(.utils, to: .full) }
        #expect(!controller.layout.blocks.contains(.builds)); #expect(model.records[0].status == .running)
        controller.cancel(); #expect(controller.saved == original); #expect(model.generatorName == "СохранённыйЧерновик")
        model.generatorKind = .module; model.generatorName = "ДругойЧерновик"; model.generatorKind = .ui
        #expect(model.generatorName == "СохранённыйЧерновик")
        controller.begin(); controller.edit { $0.remove(.builds) }; controller.finish(); controller.open(.builds)
        #expect(!controller.saved.blocks.contains(.builds)); #expect(controller.expanded == .builds)
        #expect(PanelLayoutStore(defaults: defaults).load(.codex).blocks.contains(.builds))
        #expect(model.records[0].status == .running)
        model.records = []; model.stopAndExit()
    }
    @Test func nativeGridRendersAtAcceptedWidthsWithRightExpansion() async throws {
        let suite = "PanelGridRender-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let model = TaskCoordinator(directory: root, defaults: defaults)
        defer { model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        model.motionSettings.reduceMotionOverride = true
        for width in [360.0, 440.0, 480.0, 520.0] {
            for scheme in [ColorScheme.light, .dark] {
                model.panelLayout.expanded = .utils
                let renderer = ImageRenderer(content: PanelGrid(model: model, layout: model.panelLayout).padding(12).frame(width: width).environment(\.colorScheme, scheme))
                renderer.scale = 1
                let image = try #require(renderer.nsImage)
                #expect(abs(image.size.width - width) < 1); #expect(image.size.height.isFinite && image.size.height > 100)
            }
        }
        model.panelLayout.expanded = nil
        // Cache a real offscreen hosting view: ImageRenderer substitutes placeholders for AppKit controls.
        for scheme in [ColorScheme.light, .dark] {
            let host = NSHostingView(rootView: PanelGrid(model: model, layout: model.panelLayout).padding(16).frame(width: 520).environment(\.colorScheme, scheme).background(Color(nsColor: .windowBackgroundColor)))
            let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: 520, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host; window.orderFront(nil)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(150))
            host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: "/private/tmp/Mimic-drag-native-520-" + (scheme == .dark ? "dark" : "light") + ".png"))
        }
    }
}
