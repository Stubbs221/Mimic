//
//  AppIconSettingsView.swift
//  Mimic
//
//  Created by Василий Маслов on 05.10.2026.
import SwiftUI

/// Three equal, keyboard-accessible choices stay inside the existing settings surface.
struct AppIconSettingsView: View {
    @ObservedObject var settings: AppIconSettings
    var framed = true
    @FocusState private var focusedStyle: AppIconStyle?
    private var theme = MimicTheme()

    var body: some View {
        SettingsFormContainer(framed: self.framed) {
            VStack(alignment: .leading, spacing: 8) {
                Text(text("app.icon.title")).mimicFont(.heading, weight: .semibold)
                HStack(alignment: .top, spacing: 8) {
                    ForEach(AppIconStyle.allCases) { style in
                        self.choice(style)
                    }
                }
                Text(text("app.icon.detail")).mimicFont(.caption).mimicForeground(.muted)
                if let error = self.settings.error {
                    Text(error).mimicFont(.caption).mimicForeground(.warning)
                        .accessibilityIdentifier("app.icon.error")
                }
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("app.icon.settings")
    }

    private func choice(_ style: AppIconStyle) -> some View {
        let selected = self.settings.style == style
        let shape = RoundedRectangle(cornerRadius: theme.retro ? 0 : MimicTheme.metric(.controlRadius))
        return Button {
            self.focusedStyle = style
            self.settings.select(style)
        } label: {
            VStack(spacing: 4) {
                if let image = self.settings.preview(style) {
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                        .frame(width: 48, height: 48).accessibilityHidden(true)
                } else {
                    Image(systemName: "photo").frame(width: 48, height: 48).accessibilityHidden(true)
                }
                Text(text(style.localizationKey)).mimicFont(.caption)
                    .multilineTextAlignment(.center).lineLimit(2).frame(minHeight: 36, alignment: .top)
                Image(systemName: selected ? "checkmark" : "circle")
                    .font(.system(size: 9))
                    .mimicForeground(selected ? .accent : .muted)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 12).frame(maxWidth: .infinity)
            .background(theme.color(selected ? .accentSoft : .surface), in: shape)
            .overlay(shape.strokeBorder(theme.color(selected ? .accent : .line), lineWidth: selected ? 2 : 1))
            .mimicFocusOutline(focusedStyle == style)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusable()
        .focused(self.$focusedStyle, equals: style)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { self.move(from: style, offset: -1); return .handled }
        .onKeyPress(.rightArrow) { self.move(from: style, offset: 1); return .handled }
        .onKeyPress(.space) { self.settings.select(style); return .handled }
        .accessibilityLabel(text(style.localizationKey))
        .accessibilityValue(text(selected ? "app.icon.selected" : "app.icon.unselected"))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("app.icon." + style.rawValue)
    }

    /// Arrow keys follow radio-group behavior while focus remains inside the icon choices.
    private func move(from style: AppIconStyle, offset: Int) {
        let styles = AppIconStyle.allCases
        guard let index = styles.firstIndex(of: style) else { return }
        let next = styles[(index + offset + styles.count) % styles.count]
        self.focusedStyle = next
        self.settings.select(next)
    }
}
