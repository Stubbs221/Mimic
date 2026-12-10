// Created by Василий Маслов on 08.10.2026.
import AppKit
import SwiftUI
import MimicCore

private struct PanelAppearanceKey: EnvironmentKey {
    static let defaultValue = PanelAppearance.tileGrid
}
private struct MimicTextScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}
extension EnvironmentValues {
    var mimicPanelAppearance: PanelAppearance {
        get { self[PanelAppearanceKey.self] }
        set { self[PanelAppearanceKey.self] = newValue }
    }
    var mimicTextScale: CGFloat {
        get { self[MimicTextScaleKey.self] }
        set { self[MimicTextScaleKey.self] = newValue }
    }
}

/// macOS does not scale ScaledMetric through Dynamic Type. AppKit owns its preferred font.
/// A shared factor follows the system text preference across typography and grid geometry.
struct MimicTextSizingRoot: ViewModifier {
    @Environment(\.mimicTextScale) private var inherited
    @State private var preferred = Self.preferredScale
    private static var preferredScale: CGFloat { max(1, NSFont.preferredFont(forTextStyle: .body, options: [:]).pointSize / 13) }
    func body(content: Content) -> some View {
        content.environment(\.mimicTextScale, max(inherited, preferred))
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in preferred = Self.preferredScale }
    }
}

/// Semantic presentation roles share their source with Figma and Web.
struct MimicTheme: DynamicProperty {
    @Environment(\.mimicPanelAppearance) var appearance
    @Environment(\.colorScheme) private var scheme
    var retro: Bool { appearance.isRetro }
    var cardRadius: CGFloat { retro ? 0 : Self.metric(.cardRadius) }
    var panelRadius: CGFloat { retro ? 0 : Self.metric(.panelRadius) }
    static func metric(_ role: PanelMetric) -> CGFloat { PanelDesignTokens.shared.metric(role) }
    static func metric(_ key: String) -> CGFloat { metric(PanelMetric(rawValue: key)!) }
    func color(_ role: PanelColorRole) -> Color { Color(nsColor: Self.resolved(role, appearance: appearance, dark: scheme == .dark)) }
    static func resolved(_ role: PanelColorRole, appearance: PanelAppearance, dark: Bool) -> NSColor {
        let hex = Int(PanelDesignTokens.shared.color(role, appearance: appearance, dark: dark).dropFirst(), radix: 16)!
        return NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
    /// Healthy providers retain distinct colors; warnings, stale and unknown stay semantic.
    func usageColor(_ state: AIUsagePace.State, provider: AIProvider) -> Color {
        switch state.severity {
        case .normal: color(provider == .codex ? .usagePurple : .usageRose)
        case .warning: color(.warning)
        case .critical: color(.error)
        case nil: color(.muted)
        }
    }
    static func native(_ key: String, dark: Bool) -> NSColor {
        resolved(PanelColorRole(rawValue: key)!, appearance: .tileGrid, dark: dark)
    }

    static func adaptive(_ key: String) -> NSColor {
        NSColor(name: nil) { appearance in native(key, dark: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua) }
    }
}

/// Applying a preference updates the existing hierarchy, never its execution-owned children.
struct MimicAppearanceRoot: ViewModifier {
    let store: PanelAppearanceStore
    func body(content: Content) -> some View {
        content.environment(\.mimicPanelAppearance, store.selection)
            .modifier(MimicTextSizingRoot())
            .foregroundStyle(Color(nsColor: store.selection.isRetro ? NativeRetro.color("ink", appearance: store.selection) : MimicTheme.adaptive("ink")))
            .tint(Color(nsColor: store.selection.isRetro ? NativeRetro.color("accent", appearance: store.selection) : MimicTheme.adaptive("accent")))
            .preferredColorScheme(store.selection.isRetro ? .light : nil)
            .progressViewStyle(MimicActivityProgressStyle())
    }
}

/// Match the control's silhouette and keep the focus stroke inside its bounds.
private struct MimicFocusOutline: ViewModifier {
    let focused: Bool
    let cornerRadius: CGFloat
    let inverted: Bool
    private var theme = MimicTheme()
    private var accessibility = MimicAccessibility()

    func body(content: Content) -> some View {
        content.overlay {
            if focused { outline.allowsHitTesting(false).accessibilityHidden(true) }
        }
    }

    @ViewBuilder private var outline: some View {
        let shape = RoundedRectangle(cornerRadius: theme.retro ? 0 : cornerRadius)
        if theme.retro {
            shape.inset(by: 3).strokeBorder(theme.color(inverted ? .onAccent : .ink),
                                           style: StrokeStyle(lineWidth: 1, dash: [1, 2]))
        } else {
            shape.inset(by: inverted ? 2 : 0).strokeBorder(
                theme.color(inverted ? .paper : accessibility.increasedContrast ? .ink : .muted),
                lineWidth: accessibility.increasedContrast ? MimicTheme.metric(.focusWidth) : 1
            )
        }
    }
}

extension View {
    func mimicFocusOutline(_ focused: Bool, cornerRadius: CGFloat = MimicTheme.metric(.controlRadius), inverted: Bool = false) -> some View {
        modifier(MimicFocusOutline(focused: focused, cornerRadius: cornerRadius, inverted: inverted))
    }
}

struct TileGridButtonStyle: PrimitiveButtonStyle {
    var primary = false
    var selected = false
    var height: CGFloat = 32
    var horizontalPadding: CGFloat = 12
    private var theme = MimicTheme()
    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if theme.retro { Button(configuration).buttonStyle(NativeRetroPrimitiveButtonStyle(height: min(height, 28), selected: selected)) }
        else { Button(configuration).buttonStyle(TileGridArtworkStyle(primary: primary, selected: selected, height: height, horizontalPadding: horizontalPadding)).focusEffectDisabled() }
    }
}

private struct TileGridArtworkStyle: ButtonStyle {
    var primary = false
    var selected = false
    var height: CGFloat = 32
    var horizontalPadding: CGFloat = 12
    private var theme = MimicTheme()
    private var accessibility = MimicAccessibility()
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @State private var hovered = false
    @Environment(\.mimicTextScale) private var textScale
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: MimicTheme.metric(.body) * textScale, weight: .medium))
            .padding(.horizontal, horizontalPadding).frame(minHeight: height)
            .foregroundStyle(theme.color(primary || selected ? .paper : .ink))
            .background(theme.color(primary || selected ? .ink : hovered ? .accentSoft : .paper), in: RoundedRectangle(cornerRadius: MimicTheme.metric(.controlRadius)))
            .overlay(RoundedRectangle(cornerRadius: MimicTheme.metric(.controlRadius)).strokeBorder(theme.color(.ink).opacity(accessibility.increasedContrast && !focused ? 0.5 : 0)))
            .mimicFocusOutline(enabled && focused, inverted: primary || selected)
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.75 : 1)
            .contentShape(RoundedRectangle(cornerRadius: MimicTheme.metric(.controlRadius))).onHover { hovered = $0 }
    }
}

/// Auxiliary windows reuse the same controls without replacing their retained content.
struct MimicAuxiliaryButtonStyle: PrimitiveButtonStyle {
    var primary = false
    var height: CGFloat = 32
    var horizontalPadding: CGFloat = 12
    private var theme = MimicTheme()
    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if theme.retro { Button(configuration).buttonStyle(NativeRetroPrimitiveButtonStyle(height: min(height, 28))) }
        else { Button(configuration).buttonStyle(TileGridButtonStyle(primary: primary, height: height, horizontalPadding: horizontalPadding)) }
    }
}

enum MimicFontRole { case body, caption, heading, workTitle }
private struct MimicFont: ViewModifier {
    let role: MimicFontRole
    let weight: Font.Weight?
    private var theme = MimicTheme()
    @Environment(\.mimicTextScale) private var textScale
    func body(content: Content) -> some View {
        let size = role == .workTitle ? MimicTheme.metric(.workTitle) : role == .caption ? MimicTheme.metric(.caption) : role == .heading ? MimicTheme.metric(.heading) : MimicTheme.metric(.body)
        content.font(theme.retro ? Font(NativeRetro.font(theme.appearance, role: role, bold: weight != nil && weight != .regular, scale: textScale))
                     : .system(size: size * textScale, weight: weight ?? (role == .heading ? .semibold : .regular)))
    }
}
extension View {
    /// Semantic typography scales with the panel, independently of its visual theme.
    func mimicFont(_ role: MimicFontRole, weight: Font.Weight? = nil) -> some View {
        modifier(MimicFont(role: role, weight: weight))
    }
}
