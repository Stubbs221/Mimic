//
//  ProfileViews.swift
//  Mimic
//
//  Created by Василий Маслов on 05.10.2026.
import SwiftUI
import CryptoKit
import MimicCore

struct ProfilePreview {
    let plan: GenerationPlan
    let project: ProjectContext
    let execution: ProfileExecution
}

/// A single global profile feeds the same native forms and MCP catalogue.
struct ProfileSection: View {
    @ObservedObject var model: TaskCoordinator
    var inSettings = false
    var showsHeading = true

    var body: some View {
        SettingsCard {
            if showsHeading {
                Text(text(inSettings ? "settings.profile.global" : "profile.team"))
                    .mimicFont(.heading).accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(model.activeProfile?.profile.title ?? text("profile.empty"))
                    .mimicFont(.body, weight: .semibold)
                    .fixedSize(horizontal: false, vertical: true)
                if showsHeading { profileDetail(profileDescription) }
            }
            Button(text("profile.import")) { model.importProfile() }
                .buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
                .disabled(model.importingProfile)
                .accessibilityIdentifier("settings.profile.import")
            if !showsHeading { profileDetail(profileDescription) }
            if model.importingProfile {
                VStack(alignment: .leading, spacing: 4) {
                    profileDetail(text("profile.import.loading"))
                    ProgressView().progressViewStyle(MimicActivityProgressStyle())
                        .accessibilityLabel(text("profile.import.loading"))
                }.accessibilityIdentifier("profile.import.loading")
            } else if model.profileImportFailed {
                Text(text("profile.import.retry")).mimicFont(.caption).mimicForeground(.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("profile.import.error")
            }
            if inSettings {
                if model.hasCompatibleProfile { macroPilot }
            } else {
                Button(text("profile.apple.choose")) { model.chooseAppleTarget() }
                    .buttonStyle(MimicAuxiliaryButtonStyle())
                    .disabled(model.project == nil || model.busy || model.importingProfile)
                if let target = model.project?.appleTarget { profileDetail(target.path).textSelection(.enabled) }
            }
        }
    }

    private var profileDescription: String {
        guard let snapshot = model.activeProfile else { return text("profile.empty.description") }
        return snapshot.profile.version + " · " + String(snapshot.revision.prefix(12))
    }

    private var macroPilot: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text("panel.block.macros")).mimicFont(.heading)
            profileDetail(text("profile.macroPilot.description"))
            Button(text(model.macroPilotEnabled ? "profile.macroPilot.disable" : "profile.macroPilot.enable")) {
                if !model.setMacroPilotEnabled(!model.macroPilotEnabled) { model.message = text("profile.macroPilot.error") }
            }
            .buttonStyle(MimicAuxiliaryButtonStyle())
            .disabled(model.importingProfile || model.hasActiveMacroPilotRun)
            .accessibilityIdentifier("settings.profile.macroPilot")
        }
    }

    private func profileDetail(_ value: String) -> some View {
        Text(value).mimicFont(.caption).mimicForeground(.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Mandatory import gates the working panel; optional CI setup remains in the existing wizard.
struct ProfileSetupView: View {
    @ObservedObject var model: TaskCoordinator
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(text("profile.setup.title")).mimicFont(.heading)
            Text(text("profile.setup.description")).mimicFont(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ProfileSection(model: self.model)
            Button(text("setup.title")) { self.model.showSetup?() }.buttonStyle(MimicAuxiliaryButtonStyle())
        }.accessibilityIdentifier("profile.setup")
    }
}

extension ProfilePreview {
    /// Different chat drafts can retain independently reviewed plans for the same generator and checkout.
    static func cacheKey(project: ProjectContext, execution: ProfileExecution) -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let fields = execution.parameters.filter { $0.key != "expectedDigest" }
        let bytes = (try? encoder.encode(fields)) ?? Data()
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return project.path + "|" + execution.actionID + "|" + execution.snapshot.revision + "|" + digest
    }
}
