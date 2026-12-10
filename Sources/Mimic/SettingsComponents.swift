//
//  SettingsComponents.swift
//  Mimic
//
//  Created by Василий Маслов on 08.10.2026.
import SwiftUI
import MimicCore

// MARK: - Shared settings vocabulary

/// Retained settings groups adopt R1 borders without changing the category composition.
struct SettingsCard<Content: View>: View {
    private var theme = MimicTheme()
    var cornerRadius: PanelMetric = .controlRadius
    var background: PanelColorRole = .surface
    @ViewBuilder let content: () -> Content
    var body: some View {
        let frame = RoundedRectangle(cornerRadius: theme.retro ? 0 : MimicTheme.metric(cornerRadius))
        VStack(alignment: .leading, spacing: 12, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(theme.color(background), in: frame)
            .overlay { frame.strokeBorder(theme.color(.line)).allowsHitTesting(false) }
    }
}
/// Text keeps its natural height; an action moves below it when the pair cannot fit.
struct SettingsRow<Control: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder let control: () -> Control
    private var label: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).mimicFont(.body).fixedSize(horizontal: false, vertical: true)
            if let detail { Text(detail).mimicFont(.caption).mimicForeground(.muted)
                    .fixedSize(horizontal: false, vertical: true) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 16) { label; control().fixedSize() }
            VStack(alignment: .leading, spacing: 8) { label; control() }
        }
    }
}

struct SettingsSwitch: View {
    private var theme = MimicTheme()
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool
    var identifier: String
    var body: some View {
        SettingsRow(title: title, detail: detail) {
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(MimicCheckboxStyle(originalSwitch: true, hidesLabel: true))
                .accessibilityLabel(title)
                .accessibilityIdentifier(identifier)
        }
    }
}

// MARK: - Category navigation

/// One grouped, left-aligned navigation surface replaces unrelated tabs and accordions.
struct SettingsCategoryNavigation: View {
    @ObservedObject var model: TaskCoordinator
    var compact = false
    private var theme = MimicTheme()
    var body: some View {
        Group {
            if compact {
                let selected = model.settingsGroup ?? .application
                let label = text("settings.category") + ": " + selected.title
                Menu {
                    ForEach(SettingsGroup.allCases) { group in
                        Button { model.openSettings(group: group) } label: {
                            if selected == group { Label(group.title, systemImage: "checkmark") }
                            else { Text(group.title) }
                        }
                    }
                } label: {
                    Text(label).mimicFont(.body)
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                .menuStyle(.borderlessButton)
                .mimicMenu(label, items: SettingsGroup.allCases.map { group in
                    .init(group.title, id: group.rawValue, checked: selected == group) { model.openSettings(group: group) }
                })
                .frame(height: 32)
                .background(theme.retro ? Color.clear : theme.color(.paper),
                            in: RoundedRectangle(cornerRadius: MimicTheme.metric(.controlRadius)))
                .accessibilityLabel(text("settings.category"))
                .accessibilityValue(selected.title)
                .accessibilityIdentifier("settings.categories.compact")
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(SettingsGroup.allCases) { group in
                        let selected = model.settingsGroup == group
                        let shape = RoundedRectangle(cornerRadius: theme.retro ? 0 : MimicTheme.metric(.controlRadius))
                        Button { model.openSettings(group: group) } label: {
                            Text(group.title).mimicFont(.body)
                                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 8)
                                .frame(maxWidth: .infinity, minHeight: theme.retro ? 30 : 35, alignment: .leading)
                                .foregroundStyle(theme.color(selected ? theme.retro ? .onAccent : .paper : .ink))
                                .background(selected ? theme.color(theme.retro ? .accent : .ink) : .clear, in: shape)
                                .contentShape(shape)
                        }
                        .buttonStyle(RowButtonStyle(contentInsets: EdgeInsets()))
                        .accessibilityIdentifier(group.scrollID + ".tab")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }.frame(width: 148)
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("settings.categories")
    }
}
