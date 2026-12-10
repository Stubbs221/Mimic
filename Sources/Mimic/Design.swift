//
//  Design.swift
//  Mimic
//
//  Created by Василий Маслов on 01.10.2026.
import AppKit
import SwiftUI
import Observation
import MimicCore

/// One expanded area in the menu panel; execution state is owned separately.
enum PanelSection: Equatable {
    case tool(MimicAction)
    case branches
    case simulators
    case tasks
    case builds
    case ci
    case usage

    var scrollID: String {
        switch self {
        case let .tool(action): "section." + action.rawValue
        case .branches: "section.branches"
        case .simulators: "section.simulators"
        case .builds: "section.builds"
        case .tasks: "section.tasks"
        case .ci: "section.ci"
        case .usage: "section.usage"
        }
    }
}

/// Page selection is independent of the expanded working section and execution state.
enum PanelPage: Equatable { case home, settings }

enum SettingsGroup: String, CaseIterable, Identifiable {
    case application, appearance, environment, aiIntegrations, ci, diagnostics
    var id: String { self.rawValue }
    var title: String { text("settings.group." + self.rawValue) }
    var scrollID: String { "settings.group." + self.rawValue }
}

enum TaskHistoryFilter: String, CaseIterable {
    case all
    case active
    case failed
}

enum ActionPresentation {
    static func symbol(_ action: MimicAction) -> String {
        switch action {
        case .bootstrap: "shippingbox"
        case .generation: "square.stack.3d.up"
        case .localization: "character.bubble"
        case .proto: "arrow.triangle.branch"
        case .format: "text.alignleft"
        case .fullCleanup, .derivedDataCleanup: "trash"
        case .simulatorBoot,
             .simulatorShutdown: "iphone"
        }
    }

    static func statusRole(_ status: TaskStatus) -> PanelColorRole {
        switch status {
        case .succeeded: .success
        case .failed: .error
        case .running, .queued: .accent
        case .cancelled, .interrupted: .muted
        }
    }

    static func statusColor(_ status: TaskStatus) -> Color {
        Color(nsColor: MimicTheme.adaptive(statusRole(status).rawValue))
    }

    static func statusSymbol(_ status: TaskStatus) -> String {
        switch status {
        case .succeeded: "checkmark.circle.fill"
        case .failed: "exclamationmark.circle.fill"
        case .running: "circle.dotted"
        case .queued: "clock"
        case .cancelled,
             .interrupted: "stop.circle"
        }
    }
}

/// Shared geometry keeps the two panel widths and readable content in one visual system.
enum MimicMetrics {
    static let small: CGFloat = PanelDesignTokens.shared.metric(.spaceSmall)
    static let medium: CGFloat = PanelDesignTokens.shared.metric(.spaceMedium)
    static let large: CGFloat = PanelDesignTokens.shared.metric(.gap)
    static let documentInset: CGFloat = PanelDesignTokens.shared.metric(.inset)
    static let panelWidth: CGFloat = PanelDesignTokens.shared.metric(.compactPanelWidth)
    static let cardWidth: CGFloat = PanelDesignTokens.shared.metric(.cardWidth)
    /// Width is configurable; every collapsed grid card shares one vertical rhythm.
    static let collapsedCardHeight: CGFloat = PanelDesignTokens.shared.metric(.collapsedHeight)
    static let cardInsets = EdgeInsets(top: PanelDesignTokens.shared.metric(.cardInsetTop), leading: PanelDesignTokens.shared.metric(.cardInsetLeading), bottom: PanelDesignTokens.shared.metric(.cardInsetBottom), trailing: PanelDesignTokens.shared.metric(.cardInsetTrailing))
    static let surfaceRadius: CGFloat = PanelDesignTokens.shared.metric(.controlRadius)
    static let footerRow: CGFloat = PanelDesignTokens.shared.metric(.compactControlHeight)
    static let footerHeight: CGFloat = PanelDesignTokens.shared.metric(.footerHeight)
    static let body = Font.system(size: PanelDesignTokens.shared.metric(.body))
    static let secondary = Font.system(size: PanelDesignTokens.shared.metric(.caption))
    static let heading = Font.system(size: PanelDesignTokens.shared.metric(.heading), weight: .semibold)
}

/// Content remains opaque; the same visible boundary is shared by document cards and the pinned card.
struct MimicCardBackground: ViewModifier {
    private var accessibility = MimicAccessibility()
    private var theme = MimicTheme()
    func body(content: Content) -> some View {
        content.background {
            if theme.retro { NativeRetroArtwork(appearance: theme.appearance) }
            else { RoundedRectangle(cornerRadius: theme.cardRadius)
                .fill(theme.color(.surface)) }
        }
            .overlay(RoundedRectangle(cornerRadius: theme.cardRadius)
                .strokeBorder(.primary.opacity(self.accessibility.increasedContrast ? 0.45 : 0), lineWidth: 1))
    }
}

private struct InsideSurfaceKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Nested content groups become separators, rather than another framed card.
    var mimicInsideSurface: Bool {
        get { self[InsideSurfaceKey.self] }
        set { self[InsideSurfaceKey.self] = newValue }
    }
}

/// A topic owns one surface; existing subgroups retain their content without nested frames.
struct Surface<Content: View>: View {
    @Environment(\.mimicInsideSurface) private var nested
    @ViewBuilder var content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        Group {
            if self.nested {
                VStack(alignment: .leading, spacing: MimicMetrics.large) {
                    Divider()
                    self.content
                }.frame(maxWidth: .infinity, alignment: .leading)
            } else {
                self.content.padding(MimicMetrics.large).frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(MimicCardBackground())
            }
        }.environment(\.mimicInsideSurface, true)
    }
}

/// Semantic press/focus state is immediate; pointer feedback has a short visual transition.
struct RowButtonStyle: ButtonStyle {
    private var theme = MimicTheme()
    private let contentInsets: EdgeInsets
    private let showsHoverBackground: Bool
    private let foreground: Color
    private let focusBackground: Color?
    private let focusForeground: Color?
    private let focusStroke: Color?
    private var accessibility = MimicAccessibility()
    private var motion = MimicMotion()
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @State
    private var hovered = false

    /// Pre-sized labels pass empty insets; other labels share padding in every interaction state.
    init(
        contentInsets: EdgeInsets = EdgeInsets(top: MimicMetrics.small, leading: MimicMetrics.medium, bottom: MimicMetrics.small, trailing: MimicMetrics.medium),
        showsHoverBackground: Bool = true,
        foreground: Color = .primary,
        focusBackground: Color? = nil,
        focusForeground: Color? = nil,
        focusStroke: Color? = nil
    ) {
        self.contentInsets = contentInsets
        self.showsHoverBackground = showsHoverBackground
        self.foreground = foreground
        self.focusBackground = focusBackground
        self.focusForeground = focusForeground
        self.focusStroke = focusStroke
    }

    func makeBody(configuration: Configuration) -> some View {
        let outline = RoundedRectangle(cornerRadius: MimicTheme.metric(.rowRadius))
        let hoverOpacity = self.showsHoverBackground && self.enabled && self.hovered
            ? (self.accessibility.increasedContrast ? 0.12 : 0.06)
            : 0
        let background = (self.focused ? self.focusBackground : nil) ?? .primary.opacity(hoverOpacity)
        let ink = self.focused ? self.focusForeground ?? self.foreground : self.foreground
        let ring = self.focusStroke ?? self.foreground.opacity(0.8)
        return configuration.label.padding(self.contentInsets).foregroundStyle(ink)
            .opacity(!self.enabled ? 0.45 : configuration.isPressed && !theme.retro ? 0.75 : 1)
            .scaleEffect(configuration.isPressed && !theme.retro && !self.accessibility.reduceMotion ? 0.99 : 1)
            .background(background, in: outline)
            .overlay(outline.strokeBorder(ring.opacity(self.focused ? 1 : 0), lineWidth: MimicTheme.metric(.focusWidth)))
            .contentShape(outline)
            .animation(self.motion.policy(.current).animation(.feedback), value: configuration.isPressed)
            .animation(self.motion.policy(.pointer).animation(.feedback), value: self.hovered)
            .onHover { self.hovered = $0 }
    }
}

struct ActionIcon: View {
    let action: MimicAction
    var body: some View {
        Image(systemName: ActionPresentation.symbol(self.action))
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: 32, height: 32)
            .accessibilityHidden(true)
    }
}

struct StatusBadge: View {
    let status: TaskStatus
    var body: some View {
        Label(text("status." + self.status.rawValue), systemImage: ActionPresentation.statusSymbol(self.status))
            .mimicFont(.caption, weight: .medium).mimicForeground(ActionPresentation.statusRole(self.status)).mimicStatus(self.status)
    }
}

struct PageHeading: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(self.title).font(.system(size: 21, weight: .semibold)).tracking(-0.35)
            Text(self.subtitle).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct EmptyState: View {
    let symbol: String
    let title: String
    let message: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: self.symbol).font(.system(size: 30)).mimicForeground(.accent).padding(16)
                .background(.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
            Text(self.title).font(.headline)
            Text(self.message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 340)
        }.frame(maxWidth: .infinity).padding(.vertical, 30)
    }
}

// MARK: - Materials and controls

/// Solid native primary controls retain their accent over readable content; glass belongs to chrome.
/// All controls preserve native keyboard semantics and immediate availability.
struct MimicButtonStyle: PrimitiveButtonStyle {
    private var theme = MimicTheme()
    var primary = false
    var selected = false
    var icon = false
    var height: CGFloat = MimicMetrics.footerRow

    init(primary: Bool = false, selected: Bool = false, icon: Bool = false, height: CGFloat = MimicMetrics.footerRow) {
        self.primary = primary
        self.selected = selected
        self.icon = icon
        self.height = height
    }

    func makeBody(configuration: Configuration) -> some View {
        Group {
            if theme.retro {
                Button(configuration).buttonStyle(NativeRetroPrimitiveButtonStyle(height: min(height, 28), selected: selected))
            } else {
                Button(role: configuration.role, action: configuration.trigger) { configuration.label }
                    .buttonStyle(TileGridButtonStyle(primary: primary, selected: selected, height: height))
            }
        }.buttonBorderShape(self.icon ? .circle : .roundedRectangle(radius: 8))
            .controlSize(.regular)
    }
}

/// An edge-to-edge control band avoids nested floating capsules in the compact panels.
struct MimicChrome<Content: View>: View {
    private var theme = MimicTheme()
    @ViewBuilder var content: Content
    private var accessibility = MimicAccessibility()
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        Group {
            if theme.retro { self.content.foregroundStyle(.white).frame(minHeight: NativeRetro.titleHeight(theme.appearance)).background(NativeRetroArtwork(appearance: theme.appearance, kind: .title)) }
            else { self.content.background(theme.color(.paper)) }
        }
    }
}

/// Derive the two fades from content crossing the viewport, excluding the resting insets.
struct MimicHomeScrollEdges: Equatable, Sendable {
    var top = 0.0
    var bottom = 0.0

    init() {}

    nonisolated init(document: CGRect, viewportHeight: CGFloat, inset: CGFloat, fadeDistance: CGFloat) {
        guard viewportHeight > 0, document.height + 2 * inset > viewportHeight else { return }
        self.top = Double(min(1, max(0, -document.minY / fadeDistance)))
        self.bottom = Double(min(1, max(0, (document.maxY - viewportHeight) / fadeDistance)))
    }
}

/// Tile Grid supplies its own scroll edges. The home document drives both fades.
struct MimicScrollEdges: ViewModifier {
    var gradient: Bool
    var scrollEdges: MimicScrollEdgeController?
    private var theme = MimicTheme()
    private var accessibility = MimicAccessibility()
    func body(content: Content) -> some View {
        systemEdges(content)
            .overlay(alignment: .top) { edge(.top) }
            .overlay(alignment: .bottom) { edge(.bottom) }
    }

    @ViewBuilder private func systemEdges(_ content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.scrollEdgeEffectStyle(.soft, for: .vertical)
                .scrollEdgeEffectHidden(gradient || theme.retro || self.accessibility.reduceTransparency || self.accessibility.increasedContrast, for: .vertical)
        } else { content }
    }

    @ViewBuilder private func edge(_ direction: MimicScrollEdge.Direction) -> some View {
        if gradient {
            if accessibility.reduceTransparency || accessibility.increasedContrast {
                theme.color(.line).frame(height: 1).allowsHitTesting(false).accessibilityHidden(true)
            } else {
                MimicScrollEdge(direction: direction, color: theme.color(.paper), scrollEdges: scrollEdges)
                    .frame(height: MimicScrollEdge.depth).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}

/// Structural separators are only needed when native scroll edge effects are absent.
struct MimicPanelSeparator: View {
    private var accessibility = MimicAccessibility()
    var body: some View {
        if #available(macOS 26.0, *), !self.accessibility.reduceTransparency, !self.accessibility.increasedContrast {
            EmptyView()
        } else { Divider() }
    }
}

/// System accessibility is shared by chrome and controls. DEBUG previews can inject
/// settings without changing the user's macOS preferences or recording new defaults.
struct MimicAccessibility: DynamicProperty {
    @Environment(\.accessibilityReduceTransparency) private var systemTransparency
    @Environment(\.accessibilityReduceMotion) private var systemMotion
    @Environment(\.colorSchemeContrast) private var systemContrast
    #if DEBUG
    @Environment(MimicAppearancePreview.self) private var preview: MimicAppearancePreview?
    @Environment(\.mimicMotionSettings) private var motionSettings
    #endif

    @MainActor var reduceTransparency: Bool {
        #if DEBUG
        if let preview { return preview.reduceTransparency }
        if let override = self.motionSettings?.reduceTransparencyOverride { return override }
        #endif
        return self.systemTransparency
    }
    @MainActor var reduceMotion: Bool {
        #if DEBUG
        if let preview { return preview.reduceMotion }
        if let override = self.motionSettings?.reduceMotionOverride { return override }
        #endif
        return self.systemMotion
    }
    @MainActor var increasedContrast: Bool {
        #if DEBUG
        if let preview { return preview.increasedContrast }
        if let override = self.motionSettings?.contrastOverride { return override }
        #endif
        return self.systemContrast == .increased
    }
}

#if DEBUG
/// Preview-only injection for read-only SwiftUI accessibility environment values.
@Observable
final class MimicAppearancePreview {
    let reduceTransparency: Bool
    let reduceMotion: Bool
    let increasedContrast: Bool
    init(reduceTransparency: Bool = false, reduceMotion: Bool = false, increasedContrast: Bool = false) {
        self.reduceTransparency = reduceTransparency
        self.reduceMotion = reduceMotion
        self.increasedContrast = increasedContrast
    }
}
#endif
