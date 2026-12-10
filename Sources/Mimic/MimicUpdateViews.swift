//
//  MimicUpdateViews.swift
//  Mimic
//
//  Created by Василий Маслов on 06.10.2026.
import SwiftUI
import MimicCore

// MARK: - Update settings

struct MimicUpdateSettings: View {
    @ObservedObject var updater: MimicUpdater
    private var theme = MimicTheme()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(text("update.title")).mimicFont(.heading).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Text(MimicVersion.version).mimicFont(.body, weight: .semibold).mimicForeground(.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(text("update.automatic")).mimicFont(.body)
                    Text(text("update.explanation")).mimicFont(.caption).mimicForeground(.muted)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Toggle(text("update.automatic"), isOn: Binding(
                    get: { updater.state != .unavailable && updater.automatic },
                    set: { updater.automatic = $0 }
                )).labelsHidden().toggleStyle(MimicCheckboxStyle(originalSwitch: true, hidesLabel: true))
                    .fixedSize().disabled(updater.state == .unavailable || updater.state == .installing)
                    .accessibilityLabel(text("update.automatic"))
                    .accessibilityIdentifier("settings.updates.automatic")
            }
            Text(updater.status).mimicFont(.caption).mimicForeground(updater.state == .failed ? .warning : .muted)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings.updates.status")
            if let progress = updater.progress, updater.state == .downloading || updater.state == .extracting {
                MimicProgressBar(value: progress, color: theme.color(.progress), label: updater.status,
                                 trackColor: theme.color(.line))
                    .accessibilityIdentifier("settings.updates.progress")
            }
            Button(text("update.check")) { updater.check() }
                .buttonStyle(MimicAuxiliaryButtonStyle())
                .disabled(!updater.canCheck)
                .accessibilityIdentifier("settings.updates.check")
            if updater.canInstallAvailable {
                Button { updater.installAvailable() } label: {
                    Text(text("update.install")).frame(maxWidth: .infinity)
                }.buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
                    .accessibilityIdentifier("settings.updates.install")
            }
            if updater.state == .waiting {
                Button(text("update.defer")) { updater.deferInstallation() }
                    .buttonStyle(MimicAuxiliaryButtonStyle())
                    .accessibilityIdentifier("settings.updates.defer")
            }
        }.accessibilityIdentifier("settings.updates")
    }
}

// MARK: - Main panel update notice

struct MimicUpdateNotice: View {
    @ObservedObject var updater: MimicUpdater
    private var active: Bool {
        [.downloading, .extracting, .waiting, .preparing, .installing].contains(updater.state)
    }

    var body: some View {
        if active || (updater.state == .idle && updater.didDeferInstallation) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if active { Image(systemName: "arrow.down.circle").accessibilityHidden(true) }
                Text(active ? updater.status : text("update.state.deferred"))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .mimicFont(.caption).mimicForeground(active ? .ink : .warning)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, MimicMetrics.documentInset).padding(.vertical, MimicMetrics.small)
            .accessibilityIdentifier("updates.notice")
        }
    }
}
