//
//  OpenCodeSettingsView.swift
//  Mimic
//
//  Created by Василий Маслов on 15.11.2026.
import AppKit
import SwiftUI
import MimicCore

/// Registration is copied for review because the OpenCode configuration may contain other plugins and comments.
struct OpenCodeSettingsView: View {
    @ObservedObject var settings: AISettingsModel
    var analysisActive: Bool
    var setupStatus: Binding<String>? = nil
    @State private var localStatus = ""
    private var status: String { setupStatus?.wrappedValue ?? localStatus }

    @ViewBuilder var body: some View {
        if setupStatus != nil {
            VStack(alignment: .leading, spacing: 8) {
                Text("OpenCode Desktop").mimicFont(.heading)
                Text(text("opencode.settings.detail")).mimicFont(.caption).mimicForeground(.muted)
                modelField
                actions
                if !status.isEmpty { Text(text(status)).mimicFont(.caption).textSelection(.enabled) }
            }
        } else {
            SettingsRow(title: "OpenCode Desktop", detail: status.isEmpty ? text("opencode.settings.detail") : text(status)) {
                actions
            }
            modelField
        }
    }

    private var actions: some View {
        MimicActionLayout {
            Button(text("opencode.settings.copy")) { self.copyRegistration() }
            Button(text(setupStatus == nil ? "ai.cli.check" : "setup.openCode.check")) { self.check() }
        }
    }

    private var modelField: some View {
        SettingsField(title: text("settings.ai.model"), connectionControl: setupStatus != nil) {
            TextField(OpenCodeAI.defaultModel, text: Binding(
                get: { self.settings.settings.openCodeModel ?? "" },
                set: { self.settings.settings.openCodeModel = $0.isEmpty ? nil : $0 }
            )).mimicInput().disabled(self.analysisActive)
        }
    }

    private func record(_ status: String) {
        if let setupStatus { setupStatus.wrappedValue = status }
        else { localStatus = status }
    }

    private func copyRegistration() {
        let app = Bundle.main.bundleURL
        let package = app.appendingPathComponent("Contents/Resources/OpenCodePlugin")
        guard FileManager.default.fileExists(atPath: package.appendingPathComponent("package.json").path),
              let data = try? JSONSerialization.data(withJSONObject: ["package": package.path, "options": ["appPath": app.path]],
                                                     options: [.sortedKeys, .withoutEscapingSlashes]),
              let entry = String(data: data, encoding: .utf8) else { record("opencode.settings.missingPackage"); return }
        NSPasteboard.general.clearContents()
        record(NSPasteboard.general.setString(entry, forType: .string) ? "opencode.settings.copied" : "opencode.settings.missingPackage")
    }

    private func check() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "ai.opencode.desktop"),
              let version = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
            record("opencode.settings.missingApp"); return
        }
        record(version == OpenCodeAI.version ? "OpenCode Desktop " + version : version + " · " + text("opencode.settings.version"))
    }
}
