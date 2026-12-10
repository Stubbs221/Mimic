//
//  AIViews.swift
//  Mimic
//
//  Created by Василий Маслов on 02.10.2026.
import AppKit
import SwiftUI
import MimicCore

/// One task-local editor, preview and result; opening/collapsing never invokes a provider.
struct AnalysisView: View {
    @ObservedObject
    var model: TaskCoordinator
    let id: UUID
    var body: some View {
        AnalysisEditor(model: self.model, coordinator: self.model.analysis, settings: self.model.aiSettings, id: self.id)
    }
}

private struct AnalysisEditor: View {
    private var theme = MimicTheme()
    @ObservedObject
    var model: TaskCoordinator
    @ObservedObject
    var coordinator: AnalysisCoordinator
    @ObservedObject
    var settings: AISettingsModel
    let id: UUID
    @State
    private var previewExpanded = false
    @State private var requestSource = MimicMotionSource.automatic
    @State
    private var copied = false
    @FocusState
    private var editorFocused: Bool
    @AccessibilityFocusState
    private var accessibilityFocused: Bool
    private var session: AnalysisSession? { self.coordinator.sessions[self.id] }
    private var active: Bool { self.coordinator.activeTaskID == self.id }
    private var providerName: String { self.session?.provider.displayName ?? AIProvider.codex.displayName }
    private var fieldShape: RoundedRectangle { RoundedRectangle(cornerRadius: theme.retro ? 0 : MimicTheme.metric(.controlRadius)) }

    var body: some View {
        if let session {
            VStack(alignment: .leading, spacing: 10) {
                if !session.result.isEmpty {
                    Text(text("ai.result.title")).mimicFont(.heading, weight: .semibold).accessibilityAddTraits(.isHeader)
                    Text(session.result).mimicFont(.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .mimicImmediate().accessibilityIdentifier("ai.analysis.result")
                }
                if !session.requestExpanded {
                    Button { self.requestSource = .current; self.coordinator.setRequestExpanded(id: self.id, expanded: true) } label: {
                        Text(text("ai.request.show")).frame(maxWidth: .infinity)
                    }.buttonStyle(BootstrapControlStyle())
                }
                MimicCollapse(expanded: session.requestExpanded, source: self.requestSource) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(text("ai.analysis.provider.label")).mimicFont(.caption).mimicForeground(.muted)
                        HStack(spacing: 6) {
                            ForEach(AIProvider.allCases, id: \.self) { provider in
                                Button { self.coordinator.edit(id: self.id, provider: provider) } label: {
                                    Text(provider.displayName).lineLimit(1).frame(maxWidth: .infinity)
                                }
                                .buttonStyle(BootstrapControlStyle(primary: session.provider == provider, selected: session.provider == provider))
                                .disabled(self.active)
                                .accessibilityAddTraits(session.provider == provider ? .isSelected : [])
                                .accessibilityValue(text(session.provider == provider ? "bootstrap.platform.selected" : "bootstrap.platform.unselected"))
                                .accessibilityIdentifier("ai.analysis.provider." + provider.rawValue)
                            }
                        }
                        if session.snapshot.outputUnavailable { Text(text("ai.fragment.unavailable")).mimicFont(.caption).mimicForeground(.muted) }
                        if session.snapshot.truncated { Text(text("ai.fragment.truncated")).mimicFont(.caption).mimicForeground(.warning) }
                        Text(text("ai.fragment")).mimicFont(.caption).mimicForeground(.muted)
                        TextEditor(text: Binding(get: { self.session?.fragment ?? "" }, set: { self.coordinator.edit(id: self.id, fragment: $0) }))
                            .font(.system(size: 11, design: .monospaced)).scrollContentBackground(.hidden)
                            .padding(6).frame(height: 150).mimicInput()
                            .background(theme.color(.raised), in: fieldShape)
                            .overlay(fieldShape.strokeBorder(theme.retro ? .clear : theme.color(editorFocused ? .accent : .line), lineWidth: editorFocused ? 2 : 1).allowsHitTesting(false))
                            .disabled(self.active).focused(self.$editorFocused).accessibilityFocused(self.$accessibilityFocused)
                            .accessibilityLabel(text("ai.fragment")).mimicImmediate().accessibilityIdentifier("ai.analysis.fragment")
                        Text(text("ai.comment")).mimicFont(.caption).mimicForeground(.muted)
                        TextField(text("ai.comment.placeholder"), text: Binding(get: { self.session?.comment ?? "" }, set: { self.coordinator.edit(id: self.id, comment: $0) }), axis: .vertical)
                            .textFieldStyle(.plain).lineLimit(1 ... 3).padding(8).frame(minHeight: 32).mimicInput()
                            .background(theme.color(.raised), in: fieldShape)
                            .overlay(fieldShape.strokeBorder(theme.retro ? .clear : theme.color(.line)).allowsHitTesting(false))
                            .disabled(self.active).accessibilityLabel(text("ai.comment")).mimicImmediate().accessibilityIdentifier("ai.analysis.comment")
                        MimicDisclosure(text("ai.request.full"), isExpanded: self.$previewExpanded) {
                            Text(session.prompt).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                                .background(theme.color(.raised), in: fieldShape)
                                .overlay(fieldShape.strokeBorder(theme.color(.line)).allowsHitTesting(false))
                                .accessibilityIdentifier("ai.analysis.preview")
                        }
                        Text(String(format: text("ai.transmission.provider.format"), self.providerName))
                            .mimicFont(.caption).mimicForeground(.muted).fixedSize(horizontal: false, vertical: true)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                self.sendAction(session).frame(minWidth: 160)
                                self.copyAction.frame(minWidth: 160)
                            }
                            VStack(spacing: 6) { self.sendAction(session); self.copyAction }
                        }
                        if self.copied { Text(text("ai.copied")).mimicFont(.caption).mimicForeground(.success).accessibilityIdentifier("ai.analysis.copied") }
                        if self.active {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(text("ai.state." + session.state.rawValue)).mimicStatus(session.state)
                                MimicActivityClock(running: true) { now in
                                    Text(String(format: text("ai.elapsed.format"), Int(max(0, (session.finishedAt ?? now).timeIntervalSince(session.startedAt ?? now))))).monospacedDigit()
                                }
                            }.foregroundStyle(.secondary).accessibilityIdentifier("ai.analysis.state")
                        } else if session.state == .cancelled { Text(text("ai.state.cancelled")).foregroundStyle(.secondary) }
                        if self.coordinator.isActive, !self.active { Text(text("ai.error.busy")).foregroundStyle(.secondary) }
                        if let error = session.error, error != .cancelled {
                            Text(text(error.localizationKey)).mimicForeground(.error).textSelection(.enabled).accessibilityIdentifier("ai.analysis.error")
                        } else if let error = self.settings.errors[session.provider] {
                            Text(text(error.localizationKey)).mimicForeground(.warning)
                        }
                        if !session.result.isEmpty {
                            Button(text("ai.request.hide")) { self.requestSource = .current; self.coordinator.setRequestExpanded(id: self.id, expanded: false) }
                                .buttonStyle(.plain)
                        }
                    }
                }
            }.mimicFont(.body).padding(.top, 10).frame(maxWidth: .infinity, alignment: .leading)
                .onAppear { self.focusEditor() }.onChange(of: self.model.analysisFocusRequest) { _, _ in self.focusEditor() }
                .onChange(of: session.requestExpanded) { _, expanded in
                    if expanded { self.focusEditor() }
                    else { self.editorFocused = false; self.accessibilityFocused = false }
                }
                .onChange(of: self.model.analysisEditorFocusTaskID) { _, id in
                    if id != self.id { self.editorFocused = false; self.accessibilityFocused = false }
                }
                .onChange(of: session.prompt) { _, _ in self.copied = false }
                .onChange(of: session.state) { _, state in if state == .succeeded { self.previewExpanded = false } }
                .accessibilityIdentifier("ai.analysis")
        }
    }

    @ViewBuilder
    private func sendAction(_ session: AnalysisSession) -> some View {
        if self.active {
            Button(text("ai.stop")) { self.coordinator.cancel() }.buttonStyle(BootstrapControlStyle()).accessibilityIdentifier("ai.analysis.stop")
        } else {
            Button {
                self.coordinator.submit(id: self.id, settings: self.settings.settings)
            } label: {
                Text(String(format: text(session.requestID == nil ? "ai.send.provider.format" : "ai.retry.provider.format"), self.providerName))
                    .fixedSize().frame(maxWidth: .infinity)
            }.buttonStyle(MimicAuxiliaryButtonStyle(primary: true)).disabled(self.coordinator.isActive || self.settings.checking != nil).accessibilityIdentifier("ai.analysis.send")
        }
    }

    private var copyAction: some View {
        Button { self.copied = self.model.copyAnalysisRequest(id: self.id) } label: {
            Text(text("ai.copy.request")).fixedSize().frame(maxWidth: .infinity)
        }.buttonStyle(MimicAuxiliaryButtonStyle()).accessibilityIdentifier("ai.analysis.copy")
    }

    private func focusEditor() {
        guard self.model.analysisEditorFocusTaskID == self.id, self.session?.requestExpanded == true, !self.active else { return }
        self.editorFocused = true; self.accessibilityFocused = true
    }
}

// MARK: - Provider settings

/// One provider section combines independent capabilities without coupling their disabled states.
struct AIIntegrationsSettingsView: View {
    @ObservedObject var model: TaskCoordinator
    @ObservedObject var settings: AISettingsModel
    let usage: AIUsageCoordinator
    @ObservedObject var analysis: AnalysisCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: MimicMetrics.large) {
            SettingsCard {
                SettingsField(title: text("settings.ai.default")) {
                    Picker(text("settings.ai.default"), selection: self.$settings.settings.provider) {
                        ForEach(AIProvider.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }.labelsHidden().accessibilityIdentifier("ai.settings.provider")
                        .mimicSelection(text("settings.ai.default"), selection: self.$settings.settings.provider, options: AIProvider.allCases.map { .init($0.displayName, $0) }, labelsHidden: true)
                        .disabled(self.settings.checking != nil || self.analysis.isActive)
                }
            }
            ForEach(AIProvider.cliProviders, id: \.self) { provider in
                SettingsCard {
                    Text(provider == .codex ? "Codex CLI" : "Claude CLI").mimicFont(.heading).accessibilityAddTraits(.isHeader)
                    AIProviderSettingsView(provider: provider, settings: self.settings, analysis: self.analysis)
                    SettingsField(title: text("settings.usage.period")) {
                        Picker(text("settings.usage.period"), selection: Binding(
                            get: { self.usage.settings.preference(for: provider) },
                            set: { self.usage.setPreference($0, for: provider) }
                        )) {
                            ForEach(AIUsagePreference.allCases, id: \.self) { preference in
                                Text(text("usage.preference." + preference.rawValue)).tag(preference)
                            }
                        }.labelsHidden().accessibilityIdentifier("usage.preference." + provider.rawValue)
                            .mimicSelection(text("settings.usage.period"), selection: Binding(get: { self.usage.settings.preference(for: provider) }, set: { self.usage.setPreference($0, for: provider) }), options: AIUsagePreference.allCases.map { .init(text("usage.preference." + $0.rawValue), $0) }, labelsHidden: true)
                    }
                }
            }
            if let integration = self.model.integration {
                SettingsCard { MimicIntegrationSettingsView(integration: integration, framed: false) }
            }
            SettingsCard { OpenCodeSettingsView(settings: self.settings, analysisActive: self.analysis.isActive) }
            Text(text("ai.cli.auth")).mimicFont(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }.mimicFont(.body)
    }
}

/// Native settings and onboarding share the saved CLI fields and check state.
struct AIProviderSettingsView: View {
    let provider: AIProvider
    @ObservedObject var settings: AISettingsModel
    @ObservedObject var analysis: AnalysisCoordinator

    var inSetup = false

    var body: some View {
        VStack(alignment: .leading, spacing: MimicMetrics.medium) {
            if inSetup {
                HStack(alignment: .bottom, spacing: 8) {
                    SettingsField(title: text("settings.ai.path"), connectionControl: true) { pathField }
                    Button(text("ai.cli.choose")) { choose() }.fixedSize()
                        .accessibilityIdentifier("ai.settings.choose." + provider.rawValue)
                }
            } else {
                Text(text("settings.ai.analysis")).mimicFont(.body, weight: .medium)
                Text(text("settings.ai.analysis.detail")).mimicFont(.caption).foregroundStyle(.secondary)
                SettingsField(title: text("settings.ai.path")) {
                    HStack {
                        pathField
                        Button { choose() } label: { Image(systemName: "folder") }
                            .mimicIconHelp(text("ai.cli.choose")).accessibilityLabel(text("ai.cli.choose"))
                            .accessibilityIdentifier("ai.settings.choose." + provider.rawValue)
                    }
                }
            }
            SettingsField(title: text("settings.ai.model"), connectionControl: inSetup) {
                TextField(text("settings.ai.model.placeholder"), text: self.model).mimicInput().accessibilityIdentifier("ai.settings.model." + self.provider.rawValue)
            }
            HStack {
                Button(text("ai.cli.check")) { self.settings.check(self.provider) }
                    .accessibilityIdentifier("ai.settings.check." + self.provider.rawValue)
                if self.settings.checking == self.provider { ProgressView().controlSize(.small) }
            }
            if let capability = self.settings.capabilities[self.provider] {
                Text(capability.version).mimicForeground(inSetup ? .success : .muted).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = self.settings.errors[self.provider] {
                Text(text(error.localizationKey)).mimicForeground(.warning).fixedSize(horizontal: false, vertical: true)
            }
        }.disabled(self.settings.checking != nil || self.analysis.isActive)
    }

    private var pathField: some View {
        TextField(text("settings.ai.path.placeholder"), text: self.path).mimicInput()
            .accessibilityIdentifier("ai.settings.path." + provider.rawValue)
    }

    private var path: Binding<String> {
        Binding(get: { self.settings.settings.path(for: self.provider) }, set: {
            if self.provider == .codex { self.settings.settings.codexPath = $0 }
            else { self.settings.settings.claudePath = $0 }
        })
    }
    private var model: Binding<String> {
        Binding(get: { self.settings.settings.model(for: self.provider) }, set: {
            if self.provider == .codex { self.settings.settings.codexModel = $0 }
            else { self.settings.settings.claudeModel = $0 }
        })
    }
    private func choose() {
        let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        self.path.wrappedValue = url.path
    }
}
