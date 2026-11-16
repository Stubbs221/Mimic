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
    @State private var status = ""

    var body: some View {
        SettingsRow(title: "OpenCode Desktop", detail: self.status.isEmpty ? text("opencode.settings.detail") : self.status) {
            MimicActionLayout {
                Button(text("opencode.settings.copy")) { self.copyRegistration() }
                Button(text("ai.cli.check")) { self.check() }
            }
        }
        SettingsField(title: text("settings.ai.model")) {
            TextField(OpenCodeAI.defaultModel, text: Binding(
                get: { self.settings.settings.openCodeModel ?? "" },
                set: { self.settings.settings.openCodeModel = $0.isEmpty ? nil : $0 }
            )).mimicInput().disabled(self.analysisActive)
        }
    }

    private func copyRegistration() {
        let app = Bundle.main.bundleURL
        let package = app.appendingPathComponent("Contents/Resources/OpenCodePlugin")
        guard FileManager.default.fileExists(atPath: package.appendingPathComponent("package.json").path),
              let data = try? JSONSerialization.data(withJSONObject: ["package": package.path, "options": ["appPath": app.path]],
                                                     options: [.sortedKeys, .withoutEscapingSlashes]),
              let entry = String(data: data, encoding: .utf8) else { self.status = text("opencode.settings.missingPackage"); return }
        NSPasteboard.general.clearContents()
        self.status = NSPasteboard.general.setString(entry, forType: .string) ? text("opencode.settings.copied") : text("opencode.settings.missingPackage")
    }

    private func check() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "ai.opencode.desktop"),
              let version = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
            self.status = text("opencode.settings.missingApp"); return
        }
        self.status = version == OpenCodeAI.version ? "OpenCode Desktop " + version : version + " · " + text("opencode.settings.version")
    }
}
