//
//  CICredentialAccessView.swift
//  Mimic
//
//  Created by Василий Маслов on 05.10.2026.
import SwiftUI
import MimicCore

/// One native action owns interactive access; ordinary refreshes stay silent.
struct CICredentialAccessView: View {
    @ObservedObject var session: CICredentialSession
    let id: UUID
    let service: String
    var alwaysShow = false
    var openSettings: (() -> Void)? = nil
    let action: () async -> Void

    var body: some View {
        if let failure = self.session.failures[self.id] {
            VStack(alignment: .leading, spacing: MimicMetrics.small) {
                Text((self.alwaysShow ? "" : self.service + " · ") + text(failure.localizationKey))
                    .mimicForeground(.warning).fixedSize(horizontal: false, vertical: true)
                if failure == .missing, let openSettings {
                    Button(text("settings"), action: openSettings).buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
                } else {
                    Button(text("ci.connection.requestAccess")) { Task { await self.action() } }
                        .buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
                        .disabled(self.session.granting.contains(self.id))
                }
            }.mimicFont(.caption)
        } else if self.alwaysShow {
            Button(text("credentials.reload")) { Task { await self.action() } }
                .disabled(self.session.granting.contains(self.id))
        }
    }
}
