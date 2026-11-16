// Created by Василий Маслов on 29.10.2026.
import SwiftUI
import MimicCore

/// Product views express meaning; the active skin supplies the actual foreground color.
private struct MimicSemanticForeground: ViewModifier {
    let role: PanelColorRole
    private var theme = MimicTheme()
    func body(content: Content) -> some View { content.foregroundStyle(theme.color(role)) }
}

extension View {
    /// Resolves the role in the installed environment, including both retro renderers.
    func mimicForeground(_ role: PanelColorRole) -> some View { modifier(MimicSemanticForeground(role: role)) }
}
