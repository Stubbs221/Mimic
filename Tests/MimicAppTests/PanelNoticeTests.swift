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
    func nextAndDismissAcceptAccessibleFocus() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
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
        NSApp.activate()
        defer { window.close() }
        try await layout(host)

        func value(_ node: AXUIElement, _ name: String) -> CFTypeRef? {
            var result: CFTypeRef?
            return AXUIElementCopyAttributeValue(node, name as CFString, &result) == .success ? result : nil
        }
        func find(_ node: AXUIElement, label: String, depth: Int = 0) -> AXUIElement? {
            guard depth < 25 else { return nil }
            if value(node, kAXRoleAttribute) as? String == kAXButtonRole,
               [kAXTitleAttribute, kAXDescriptionAttribute].contains(where: { value(node, $0) as? String == label }) { return node }
            let items = value(node, depth == 0 ? kAXWindowsAttribute : kAXChildrenAttribute) as? [AXUIElement] ?? []
            return items.lazy.compactMap { find($0, label: label, depth: depth + 1) }.first
        }
        func focusButton(_ label: String) async throws {
            let application = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            let button = try #require(find(application, label: label), "Accessible button: \(label)")
            try #require(AXUIElementSetAttributeValue(button, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success)
            try await layout(host)
            #expect(value(button, kAXFocusedAttribute) as? Bool == true)
        }
        try await focusButton(text("panel.notice.next"))
        try await focusButton(text("dismiss"))
        #expect(center.entries.map(\.id) == [latest.id, first.id])
    }

    @Test(arguments: PanelAppearance.allCases, [false, true])
    func bannerResizesRetainedViewportAndKeepsItsOffset(appearance: PanelAppearance, dark: Bool) async throws {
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
        let imageName = appearance.rawValue + (dark ? "-dark" : "-light")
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
        let failure = PanelNotice("fixture.error", project: nil, messageKey: "panel.notice.agentUnavailable")
        model.panelNotices.insert(failure)
        try await layout(host)
        #expect(abs(scroll.frame.height - warningHeight) < 1)
        try capture(host, name: imageName + "-stack-error")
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
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
    }
}
