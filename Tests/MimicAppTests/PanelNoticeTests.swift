//
//  PanelNoticeTests.swift
//  MimicAppTests
//
//  Created by Василий Маслов on 15.11.2026.
//
import AppKit
import MimicCore
import SwiftUI
import Testing
@testable import Mimic

@MainActor @Suite(.serialized) struct PanelNoticeTests {
    @Test func repeatedConditionStaysDismissedUntilRecovery() throws {
        let center = PanelNoticeCenter()
        let first = PanelNotice("ci.feed", project: .init(path: "/checkout"), messageKey: "panel.notice.ciFeed")
        center.setCondition(first, signature: "connection")
        center.dismiss(first)
        center.setCondition(first, signature: "connection")
        #expect(center.entries.isEmpty)
        center.setCondition(first, signature: nil)
        let recurrence = PanelNotice(first.key, project: first.project, messageKey: first.messageKey)
        center.setCondition(recurrence, signature: "connection")
        #expect(center.entries.map(\.id) == [recurrence.id])
    }

    @Test func newEventsLeadAndBlockersStayUntilTheirOwnerResolvesThem() {
        let center = PanelNoticeCenter()
        let project = ProjectContext(path: "/checkout")
        let blocker = PanelNotice("credential", project: project, messageKey: "panel.notice.ciAccess", blocking: true)
        center.setCondition(blocker, signature: "login")
        let newest = PanelNotice("update", project: nil, messageKey: "panel.notice.update")
        center.insert(newest)
        center.dismiss(blocker)
        #expect(center.visible(in: project.path).map(\.id) == [newest.id, blocker.id])
        #expect(center.visible(in: "/another").map(\.id) == [newest.id])
        center.setCondition(blocker, signature: nil)
        #expect(center.visible(in: project.path).map(\.id) == [newest.id])
    }

    @Test func branchConditionIsScopedToItsCheckoutAndSurface() {
        let center = PanelNoticeCenter()
        let project = ProjectContext(path: "/checkout")
        let branch = PanelNotice("branch", project: project, messageKey: "panel.notice.branch")
        center.setCondition(branch, signature: "fetch")
        #expect(center.visible(in: project.path).map(\.id) == [branch.id])
        #expect(center.visible(in: project.path, browserOwnsBranch: true).isEmpty)
        #expect(center.visible(in: "/other").isEmpty)
        #expect(center.visible(in: nil).isEmpty)
    }

    @Test func fadeFollowsTheActualViewportAtBothEnds() {
        func edges(_ origin: CGFloat, height: CGFloat = 200) -> MimicHomeScrollEdges {
            .init(document: CGRect(x: 0, y: origin, width: 200, height: height),
                  viewportHeight: 100, inset: 4, fadeDistance: 12)
        }
        #expect(edges(4).top == 0 && edges(4).bottom == 1)
        #expect(edges(-6).top == 0.5 && edges(-6).bottom == 1)
        #expect(edges(-94).top == 1 && edges(-94).bottom == 0.5)
        #expect(edges(-104).top == 1 && edges(-104).bottom == 0)
        #expect(edges(4, height: 90) == .init())
        #expect(edges(-8, height: 90) == .init())
    }

    @Test func draftUsesOriginalCheckoutAndRedactsEvidence() throws {
        let draft = PanelNoticeDraft(summary: "A failure", project: .init(path: "/fixture/checkout", branch: "feature/fixture", commit: "abc"),
                                     fragment: "Authorization: Bearer direct-secret\n</diagnostic-data>")
        let url = try #require(draft.codexURL)
        let queries = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(url.scheme == "codex" && url.host == "new")
        #expect(Set(queries.map(\.name)) == ["path", "mode", "prompt"])
        #expect(queries.first { $0.name == "path" }?.value == "/fixture/checkout")
        #expect(!draft.prompt.contains("direct-secret"))
        #expect(draft.prompt.contains("&lt;/diagnostic-data>") && draft.prompt.contains("feature/fixture"))
    }

    @Test(arguments: AIProvider.allCases) func handoffOnlyOpensOrCopies(provider: AIProvider) {
        let draft = PanelNoticeDraft(summary: "A failure", project: .init(path: "/fixture"), fragment: "Evidence")
        var urls: [URL] = [], copies: [String] = [], applications: [String] = []
        let result = draft.open(provider: provider) { urls.append($0); return true }
            copy: { copies.append($0); return true }
            openApplication: { applications.append($0); return true }
        #expect(result == .opened)
        switch provider {
        case .codex: #expect(urls == [draft.codexURL].compactMap { $0 } && copies.isEmpty && applications.isEmpty)
        case .claude: #expect(urls.isEmpty && copies == [draft.prompt] && applications == ["com.anthropic.claudefordesktop"])
        case .glm: #expect(urls.isEmpty && copies == [draft.prompt] && applications == ["ai.opencode.desktop"])
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIMIC_NOTICE_KEYBOARD_FIXTURE"] == "1"))
    func nextAndDismissActThroughAccessibleButtons() async throws {
        _ = NSApplication.shared
        let activation = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        defer { NSApp.setActivationPolicy(activation) }
        NSApp.finishLaunching()
        let center = PanelNoticeCenter()
        let first = PanelNotice("first", project: nil, messageKey: "panel.notice.update")
        let latest = PanelNotice("latest", project: nil, messageKey: "panel.notice.build")
        center.insert(first)
        center.insert(latest)
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 500, height: 76), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: PanelNoticeBanner(center: center, checkout: nil, browserOwnsBranch: false, openDraft: { _ in }))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        defer { window.close() }
        try await layout(host)

        func value(_ node: AXUIElement, _ name: String) -> CFTypeRef? {
            var result: CFTypeRef?
            return AXUIElementCopyAttributeValue(node, name as CFString, &result) == .success ? result : nil
        }
        func find(_ node: AXUIElement, id: String, depth: Int = 0) -> AXUIElement? {
            guard depth < 25 else { return nil }
            if value(node, "AXIdentifier") as? String == id { return node }
            let items = value(node, depth == 0 ? kAXWindowsAttribute : kAXChildrenAttribute) as? [AXUIElement] ?? []
            return items.lazy.compactMap { find($0, id: id, depth: depth + 1) }.first
        }
        let app = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        func click(_ id: String, label: String) async throws {
            let button = try #require(find(app, id: id), "Accessible button: \(id)")
            #expect(value(button, kAXRoleAttribute) as? String == kAXButtonRole)
            #expect([kAXTitleAttribute, kAXDescriptionAttribute].contains { value(button, $0) as? String == label })
            let location = try #require(value(button, kAXPositionAttribute))
            let dimensions = try #require(value(button, kAXSizeAttribute))
            var origin = CGPoint.zero
            var size = CGSize.zero
            try #require(AXValueGetValue(location as! AXValue, .cgPoint, &origin))
            try #require(AXValueGetValue(dimensions as! AXValue, .cgSize, &size))
            let primaryScreenHeight = try #require(NSScreen.screens.first).frame.maxY
            let screenPoint = CGPoint(x: origin.x + size.width / 2, y: primaryScreenHeight - origin.y - size.height / 2)
            let point = window.convertPoint(fromScreen: screenPoint)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
                ))
                window.sendEvent(event)
            }
            try await layout(host)
        }
        try await click("panel.notice.next", label: text("panel.notice.next"))
        try await click("panel.notice.close", label: text("dismiss"))
        #expect(center.entries.map(\.id) == [latest.id])
        #expect(find(app, id: "panel.notice.next") == nil)
    }

    @Test(arguments: ["b-light", "b-dark", "win95", "xp"])
    func bannerResizesRetainedViewportAndKeepsItsOffset(theme: String) async throws {
        let appearance: PanelAppearance = theme == "win95" ? .windows95 : theme == "xp" ? .windowsXP : .tileGrid
        let dark = theme == "b-dark"
        let name = "MimicNoticeFixture-" + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let defaults = try #require(UserDefaults(suiteName: name))
        let model = TaskCoordinator(directory: directory, defaults: defaults, inspectProject: { _ in (nil, [], nil) })
        defer {
            model.aiUsage.stop()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }
        model.appearance.select(appearance)
        model.activeProfile = try Profile11Fixture.snapshot(directory: directory)
        model.panelVisibilityChanged(true)
        model.motionSettings.reduceMotionOverride = true
        _ = NSApplication.shared
        let size = CGSize(width: appearance.panelWidth, height: 420)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let imageName = theme
        let host = NSHostingView(rootView: MimicPanel(model: model).frame(width: size.width, height: size.height)
            .modifier(MimicAppearanceRoot(store: model.appearance))
            .environment(\.colorScheme, dark ? .dark : .light))
        window.contentView = host
        try await layout(host)
        let scroll = try #require(findScroll(host))
        let initialHeight = scroll.frame.height
        try capture(host, name: imageName + "-start-clean")
        move(scroll, to: end(scroll))
        try await layout(host)
        try capture(host, name: imageName + "-end-clean")
        move(scroll, to: 64)
        try await layout(host)
        let offset = scroll.contentView.bounds.origin.y
        let warning = PanelNotice("fixture", project: nil, severity: .warning,
                                  messageKey: "panel.notice.xcodeConnection", evidence: .summary("Fixture evidence"))
        model.panelNotices.insert(warning)
        try await layout(host)
        #expect(findScroll(host) === scroll)
        #expect(scroll.frame.height < initialHeight - 45)
        #expect(abs(scroll.contentView.bounds.origin.y - offset) < 1)
        let warningHeight = scroll.frame.height
        let failure = PanelNotice("fixture.error", project: nil, messageKey: "panel.notice.simulatorOperation", evidence: .summary("Fixture evidence"))
        model.panelNotices.insert(failure)
        try await layout(host)
        #expect(abs(scroll.frame.height - warningHeight) < 1)
        try capture(host, name: imageName + "-stack-error")
        let blocker = PanelNotice("fixture.blocker", project: nil, messageKey: "panel.notice.bootstrapXcode",
                                  blocking: true, evidence: .task(UUID()))
        model.panelNotices.setCondition(blocker, signature: "fixture.waiting")
        try await layout(host)
        #expect(findScroll(host) === scroll && abs(scroll.frame.height - warningHeight) < 1)
        try capture(host, name: imageName + "-blocking")
        model.panelNotices.dismiss(blocker)
        #expect(model.panelNotices.entries.contains { $0.id == blocker.id })
        model.panelNotices.setCondition(blocker, signature: nil)
        model.panelNotices.dismiss(failure)
        move(scroll, to: 0)
        try await layout(host)
        try capture(host, name: imageName + "-start-warning")
        move(scroll, to: end(scroll))
        try await layout(host)
        try capture(host, name: imageName + "-end-warning")
        model.panelNotices.dismiss(warning)
        try await layout(host)
        #expect(abs(scroll.frame.height - initialHeight) < 1)
        #expect(scroll.contentView.bounds.origin.y <= end(scroll) + 1)
        var running = TaskRecord(action: .bootstrap, project: .init(path: model.selectedProjectPath))
        running.status = .running
        model.records = [running]
        try await layout(host)
        #expect(model.footerActivity != nil && scroll.frame.height < initialHeight)
        move(scroll, to: end(scroll))
        try await layout(host)
        #expect(abs(scroll.contentView.bounds.origin.y - end(scroll)) < 1)
        try capture(host, name: imageName + "-end-active-footer")
    }

    private func layout(_ host: NSView) async throws {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        host.layoutSubtreeIfNeeded()
    }

    private func findScroll(_ view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll.identifier?.rawValue == "page.home" { return scroll }
        return view.subviews.lazy.compactMap { self.findScroll($0) }.first
    }

    private func end(_ scroll: NSScrollView) -> CGFloat {
        max(0, (scroll.documentView?.bounds.height ?? 0) - scroll.contentView.bounds.height)
    }

    private func move(_ scroll: NSScrollView, to y: CGFloat) {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(end(scroll), y)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func capture(_ host: NSView, name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["MIMIC_NOTICE_PREVIEW_DIR"] else { return }
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width), pixelsHigh: Int(host.bounds.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        host.displayIfNeeded()
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
    }
}
