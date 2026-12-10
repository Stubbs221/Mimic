// Created by Василий Маслов on 08.10.2026.
import AppKit
import SwiftUI
import MimicCore

/// Icon and interface choices remain independent inside one appearance section.
struct AppearanceSettingsContent: View {
    @ObservedObject var model: TaskCoordinator
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard { AppIconSettingsView(settings: model.appIconSettings, framed: false) }
            SettingsCard { PanelAppearanceSettings(model: model, showsPreviews: false) }
        }.accessibilityIdentifier("settings.appearance")
    }
}

/// Compact radio cards use inert previews, never a live coordinator or simulator connection.
struct PanelAppearanceSettings: View {
    @ObservedObject var model: TaskCoordinator
    var showsPreviews = true
    @State private var previewsExpanded = false
    @State private var selectionError = ""
    @Environment(\.mimicTextScale) private var textScale
    @FocusState private var focused: PanelAppearance?
    private var theme = MimicTheme()
    private var accessibility = MimicAccessibility()
    private var accent: Color { theme.color(.accent) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text(showsPreviews ? "appearance.title" : "settings.appearance.panel"))
                .mimicFont(.heading, weight: .semibold).accessibilityAddTraits(.isHeader)
            if showsPreviews {
                previewChoices
            } else {
                VStack(spacing: 8) {
                    ForEach(PanelAppearance.allCases, id: \.self) { value in choice(value, preview: false) }
                }.accessibilityIdentifier("appearance.selection")
                Button {
                    previewsExpanded.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Text(text("settings.appearance.previews"))
                        Image(systemName: previewsExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8)).accessibilityHidden(true)
                    }.frame(maxWidth: .infinity)
                }.buttonStyle(PreviewDisclosureStyle())
                    .accessibilityValue(disclosureValue(previewsExpanded))
                    .accessibilityIdentifier("appearance.previews.toggle")
                if previewsExpanded {
                    LazyVGrid(columns: [.init(.flexible(), spacing: 8), .init(.flexible())], spacing: 8) {
                        ForEach(PanelAppearance.allCases, id: \.self) { value in PanelAppearanceMiniature(appearance: value) }
                    }.accessibilityIdentifier("appearance.previews")
                }
            }
            if !selectionError.isEmpty { Text(selectionError).mimicFont(.caption).mimicForeground(.error).accessibilityIdentifier("appearance.error") }
            if model.appearance.saveFailed || model.appearance.persistenceFailed {
                Text(text("appearance.persistence.error")).mimicFont(.caption).mimicForeground(.error).accessibilityIdentifier("appearance.persistence.error")
            }
            Text(text("appearance.shared")).mimicFont(.caption).mimicForeground(.muted)
                .fixedSize(horizontal: false, vertical: true)
        }.id("appearance.settings").accessibilityIdentifier("appearance.settings")
    }

    private var previewChoices: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: textScale > 1.2 ? 1 : 2), spacing: 12) {
            ForEach(PanelAppearance.allCases, id: \.self) { value in choice(value, preview: true) }
        }.accessibilityIdentifier("appearance.previews")
    }

    private func choice(_ value: PanelAppearance, preview: Bool) -> some View {
        let selected = model.appearance.selection == value
        return Button { select(value) } label: {
            VStack(alignment: .leading, spacing: 8) {
                if preview { PanelAppearanceMiniature(appearance: value) }
                HStack(alignment: .center, spacing: 8) {
                    Text(text("appearance." + value.rawValue)).mimicFont(.heading, weight: .semibold)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: selected ? "checkmark" : "circle")
                        .font(.system(size: 9))
                        .foregroundStyle(selected ? accent : theme.color(.muted))
                        .accessibilityHidden(true)
                }.frame(minHeight: 20 * textScale)
            }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(selected ? (theme.color(.accentSoft)) : Color.clear, in: RoundedRectangle(cornerRadius: theme.retro ? 0 : 10))
                .overlay(RoundedRectangle(cornerRadius: theme.retro ? 0 : 10)
                    .strokeBorder(selected ? accent : theme.color(accessibility.increasedContrast ? .ink : .line), lineWidth: selected ? 2 : 1))
                .mimicFocusOutline(focused == value)
                .contentShape(RoundedRectangle(cornerRadius: theme.retro ? 0 : 10))
        }.buttonStyle(.plain).focusable().focused($focused, equals: value).focusEffectDisabled()
            .onKeyPress(.leftArrow) { move(from: value, by: -1); return .handled }
            .onKeyPress(.rightArrow) { move(from: value, by: 1); return .handled }
            .onKeyPress(.upArrow) { if !showsPreviews { move(from: value, by: -1); return .handled }; return .ignored }
            .onKeyPress(.downArrow) { if !showsPreviews { move(from: value, by: 1); return .handled }; return .ignored }
            .onKeyPress(.space) { select(value); return .handled }
            .accessibilityLabel(text("appearance." + value.rawValue))
            .accessibilityValue(text(selected ? "app.icon.selected" : "app.icon.unselected"))
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityIdentifier("appearance." + value.rawValue)
    }

    private func select(_ value: PanelAppearance) {
        let missing = NativeRetro.missingFonts(value)
        guard missing.isEmpty else { selectionError = text("appearance.fonts.missing") + ": " + missing.joined(separator: ", "); return }
        selectionError = ""
        focused = value
        model.panelLayout.cancelDrag()
        model.appearance.select(value)
    }

    private func move(from value: PanelAppearance, by offset: Int) {
        let choices = PanelAppearance.allCases
        guard let index = choices.firstIndex(of: value) else { return }
        select(choices[(index + offset + choices.count) % choices.count])
    }
}

private struct PreviewDisclosureStyle: PrimitiveButtonStyle {
    private var theme = MimicTheme()
    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if theme.retro {
            Button(configuration).buttonStyle(NativeRetroPrimitiveButtonStyle(height: 32))
        } else {
            Button(configuration).buttonStyle(RowButtonStyle()).mimicFont(.body, weight: .semibold)
        }
    }
}

// MARK: - Inert interface miniature

/// The sample uses its own palette and fonts while the surrounding controls use the active theme.
private struct PanelAppearanceMiniature: View {
    let appearance: PanelAppearance
    @Environment(\.colorScheme) private var scheme
    private var tiled: Bool { appearance == .tileGrid }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Mimic · DemoApp").font(tiled ? .system(size: 11) : Font(NativeRetro.font(appearance, role: .caption)))
                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            tile(height: 18)
            HStack(spacing: 6) { tile(height: 24); tile(height: 24) }
        }.padding(6).foregroundStyle(color("ink"))
            .background(color("paper"), in: RoundedRectangle(cornerRadius: tiled ? 7 : 0))
            .overlay(RoundedRectangle(cornerRadius: tiled ? 7 : 0).strokeBorder(color("line")))
            .accessibilityHidden(true).allowsHitTesting(false)
    }

    private func tile(height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: tiled ? 4 : 0)
        return shape.fill(color("surface")).overlay(shape.strokeBorder(color("line"))).frame(height: height)
    }

    private func color(_ key: String) -> Color {
        if appearance.isRetro { return Color(nsColor: NativeRetro.color(key, appearance: appearance)) }
        return Color(nsColor: MimicTheme.native(key, dark: scheme == .dark))
    }
}
