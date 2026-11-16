// Created by Василий Маслов on 03.10.2026.
import SwiftUI

/// Shared role for actions in readable content; glass is never applied to the content itself.
struct BootstrapControlStyle: PrimitiveButtonStyle {
    private var theme = MimicTheme()
    var primary = false
    var selected = false
    var fillsWidth = false
    func makeBody(configuration: Configuration) -> some View {
        if theme.retro {
            Button(role: configuration.role, action: configuration.trigger) { configuration.label.frame(maxWidth: fillsWidth ? .infinity : nil) }
                .buttonStyle(NativeRetroPrimitiveButtonStyle(selected: selected))
        } else {
            Button(role: configuration.role, action: configuration.trigger) { configuration.label.frame(maxWidth: fillsWidth ? .infinity : nil) }
                .buttonStyle(TileGridButtonStyle(primary: primary || fillsWidth, selected: selected, height: fillsWidth ? 28 : 32))
        }
    }
}
