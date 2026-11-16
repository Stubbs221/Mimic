// Created by Василий Маслов on 29.10.2026.
import Foundation

/// Semantic roles are shared by Figma, SwiftUI/AppKit and the bundled web panel.
public enum PanelColorRole: String, CaseIterable, Sendable {
    case paper, surface, raised, ink, muted, line, accent, accentSoft, onAccent, success, warning, error, terminal, terminalText, usagePurple, usageRose, usageOlive, usageBlue, softSurface, branchLocal, branchOrigin, inputLine, title, progress, tooltipBackground, tooltipForeground, tooltipBorder
}

/// Geometry is expressed in points natively and CSS pixels in the web panel.
public enum PanelMetric: String, CaseIterable, Sendable {
    case panelWidth, cardRadius, panelRadius, controlRadius, collapsedHeight, inset, gap, body, caption, heading, dragMiniZonePercent, dragHoldMS, dragResizeMS, dragGeometryMS, compactPanelWidth, spaceSmall, spaceMedium, controlHeight, compactControlHeight, focusWidth, borderWidth, workTitle, rowRadius, cardWidth, cardInsetTop, cardInsetLeading, cardInsetBottom, cardInsetTrailing, footerHeight, toolCardInset, toolHeaderHeight, toolHeaderGap, toolRowHeight, toolRowGap, toolActionInset, toolBadgeSize, toolGlyphSize, toolActionWidth, toolQuietActionWidth, toolTitleWidth,
         tooltipRadius, tooltipPaddingX, tooltipPaddingY, tooltipGap, tooltipMaxWidth, tooltipLineHeight, tooltipHoverMS, tooltipWarmMS
}

/// Theme-independent text roles; retro adapters supply their original fonts and sizes.
public struct PanelTextToken: Decodable, Sendable {
    public let size: Double
    public let lineHeight: Double
    public let weight: Double
}

public extension PanelDesignTokens {
    /// Retro palettes deliberately ignore the host light/dark preference.
    func color(_ role: PanelColorRole, appearance: PanelAppearance, dark: Bool = false) -> String {
        let palette = appearance.isRetro ? retroPalettes[appearance.rawValue] : palettes[dark ? "dark" : "light"]
        guard let value = palette?[role.rawValue] else { preconditionFailure("Missing design color: " + role.rawValue) }
        return value
    }

    func metric(_ role: PanelMetric) -> Double {
        guard let value = metrics[role.rawValue] else { preconditionFailure("Missing design metric: " + role.rawValue) }
        return value
    }
}
