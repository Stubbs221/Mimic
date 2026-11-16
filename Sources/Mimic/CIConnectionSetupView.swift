//
//  CIConnectionSetupView.swift
//  Mimic
//
//  Created by Василий Маслов on 27.10.2026.
import SwiftUI
import MimicCore

/// Compact cards go straight to the native connection form.
struct CIConnectionSetupView: View {
    let full: Bool
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text(full ? "ci.setup.title" : "ci.setup.compactTitle"))
                .mimicFont(.body, weight: .semibold).fixedSize(horizontal: false, vertical: true)
            if full {
                Text(text("ci.setup.detail")).mimicFont(.body).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(text("ci.setup.addToken"), action: openSettings)
                .buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
                .accessibilityIdentifier("ci.setup.addToken")
        }.frame(maxWidth: .infinity, alignment: .leading)
            .background(PanelControlRegion())
            .accessibilityIdentifier("ci.setup")
    }
}

/// Shared native form for Settings and the web panel's secure handoff.
struct CIConnectionSettings: View {
    let gitlab: CISettingsModel
    let jenkins: JenkinsSettings
    let hasCheckout: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: MimicMetrics.large) {
            VStack(alignment: .leading, spacing: MimicMetrics.small) {
                Text(text("panel.credentials.title")).mimicFont(.heading).accessibilityAddTraits(.isHeader)
                Text(text("ci.connection.keychain")).mimicFont(.caption).mimicForeground(.muted)
            }
            CISettingsView(settings: gitlab, hasCheckout: hasCheckout, framed: false).id("gitlab")
            JenkinsSettingsView(settings: jenkins, framed: false).id("jenkins")
        }.fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("ci.connections")
    }
}
