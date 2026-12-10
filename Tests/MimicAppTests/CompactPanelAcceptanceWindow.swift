// Created by Василий Маслов on 17.11.2026.
import AppKit
import ApplicationServices
import MimicCore
import SwiftUI
import Testing
@testable import Mimic

/// Delivers keyboard events to the fixture's own AppKit window.
@MainActor final class CompactPanelAcceptanceWindow {
    let window: MimicPopover
    let host: NSHostingView<AnyView>
    private let appearance: PanelAppearance
    private let activation: NSApplication.ActivationPolicy
    private let application = AXUIElementCreateApplication(getpid())

    init(_ content: some View, width: CGFloat, appearance: PanelAppearance, scheme: ColorScheme) {
        self.appearance = appearance
        let app = NSApplication.shared
        activation = app.activationPolicy()
        app.setActivationPolicy(.regular)
        app.finishLaunching()
        let size = CGSize(width: width, height: 160)
        host = NSHostingView(rootView: AnyView(content.frame(width: width, height: 160, alignment: .topLeading)
            .environment(\.mimicPanelAppearance, appearance).environment(\.mimicTextScale, 1).environment(\.colorScheme, scheme)))
        window = MimicPopover(contentRect: CGRect(origin: CGPoint(x: 300, y: 300), size: size),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        host.layoutSubtreeIfNeeded()
    }

    func close() {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        NSApp.setActivationPolicy(activation)
    }

    func wait(_ description: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        if !condition() {
            let controls = elements { attribute(kAXIdentifierAttribute, of: $0) is String }.map { element in
                [kAXIdentifierAttribute, kAXRoleAttribute, kAXEnabledAttribute].compactMap { attribute($0, of: element) }.map(String.init(describing:))
            }
            print("AX fixture \(description): \(controls)\n\(strings())")
        }
        try #require(condition(), Comment(rawValue: description))
    }

    func attribute(_ key: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private func children(of element: AXUIElement, key: String = kAXChildrenAttribute) -> [AXUIElement] {
        attribute(key, of: element) as? [AXUIElement] ?? []
    }

    func elements(where test: (AXUIElement) -> Bool) -> [AXUIElement] {
        func search(_ element: AXUIElement, depth: Int) -> [AXUIElement] {
            guard depth < 24 else { return [] }
            return (test(element) ? [element] : []) + children(of: element).flatMap { search($0, depth: depth + 1) }
        }
        return children(of: application, key: kAXWindowsAttribute).flatMap { search($0, depth: 0) }
    }

    func element(_ identifier: String) -> AXUIElement? {
        let matches = elements { attribute(kAXIdentifierAttribute, of: $0) as? String == identifier }
        return matches.first { attribute(kAXRoleAttribute, of: $0) as? String == kAXButtonRole } ?? matches.first
    }

    func strings() -> String {
        elements { _ in true }.flatMap { element in
            [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute]
                .compactMap { attribute($0, of: element) as? String }
        }.joined(separator: "\n")
    }

    func isEnabled(_ element: AXUIElement) -> Bool {
        attribute(kAXEnabledAttribute, of: element) as? Bool == true
    }

    func focus(_ element: AXUIElement) async throws {
        try await wait("The fixture window is key") { self.window.isKeyWindow }
        if appearance.isRetro {
            // Match the SwiftUI AX button to the AppKit control that handles its keys.
            let point = try windowPoint(for: element)
            func nativeButton(_ view: NSView) -> NativeRetroControl? {
                if let button = view as? NativeRetroControl,
                   button.bounds.contains(button.convert(point, from: nil)) { return button }
                return view.subviews.lazy.compactMap(nativeButton).first
            }
            let control = try #require(nativeButton(host))
            try #require(window.makeFirstResponder(control))
            try #require(window.firstResponder === control)
        } else {
            try #require(AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success)
            // SwiftUI reconciles its key view on the run loop after AX focus changes.
            try await Task.sleep(for: .milliseconds(60))
            try await wait("The target accepts keyboard focus") { self.isFocused(element) }
        }
    }

    func isFocused(_ element: AXUIElement) -> Bool {
        if appearance.isRetro, let control = window.firstResponder as? NativeRetroControl,
           let point = try? windowPoint(for: element) {
            return control.bounds.contains(control.convert(point, from: nil))
        }
        return attribute(kAXFocusedAttribute, of: element) as? Bool == true
    }

    private func windowPoint(for element: AXUIElement) throws -> CGPoint {
        let position = try #require(attribute(kAXPositionAttribute, of: element))
        let size = try #require(attribute(kAXSizeAttribute, of: element))
        try #require(CFGetTypeID(position) == AXValueGetTypeID() && CFGetTypeID(size) == AXValueGetTypeID())
        var topLeft = CGPoint.zero
        var extent = CGSize.zero
        try #require(AXValueGetValue(position as! AXValue, .cgPoint, &topLeft))
        try #require(AXValueGetValue(size as! AXValue, .cgSize, &extent))
        let screenTop = try #require(NSScreen.screens.first?.frame.maxY)
        return window.convertPoint(fromScreen: CGPoint(x: topLeft.x + extent.width / 2, y: screenTop - topLeft.y - extent.height / 2))
    }

    func pressSpace() throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
            window.sendEvent(event)
        }
    }
}
