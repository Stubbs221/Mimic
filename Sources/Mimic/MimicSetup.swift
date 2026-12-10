//
//  MimicSetup.swift
//  Mimic
//
//  Created by Василий Маслов on 04.10.2026.
import AppKit
import Combine
import ServiceManagement
import SwiftUI
import MimicCore
import UserNotifications

@MainActor protocol MimicSetupSystem {
    var loginStatus: String { get }
    func setLogin(enabled: Bool) async throws
    func notifications(enabled: Bool) async -> String
    func notificationStatus() async -> String
}
extension MimicSetupSystem {
    func notificationStatus() async -> String { "setup.disabled" }
}
@MainActor struct NativeMimicSetupSystem: MimicSetupSystem {
    var loginStatus: String {
        switch SMAppService.mainApp.status {
        case .enabled: "setup.enabled"
        case .requiresApproval: "setup.approval"
        default: "setup.disabled"
        }
    }
    func setLogin(enabled: Bool) async throws {
        if enabled { if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() } }
        else if SMAppService.mainApp.status != .notRegistered { try await SMAppService.mainApp.unregister() }
    }
    func notificationStatus() async -> String {
        guard Bundle.main.bundleIdentifier != nil else { return "setup.failed" }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return "setup.enabled"
        case .denied: return "setup.denied"
        default: return "setup.disabled"
        }
    }
    func notifications(enabled: Bool) async -> String {
        guard enabled else { return "setup.disabled" }
        guard Bundle.main.bundleIdentifier != nil else { return "setup.failed" }
        do {
            let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            return allowed ? "setup.enabled" : "setup.denied"
        } catch { return "setup.failed" }
    }
}

/// One session per window. Existing CI models own validation and credentials throughout setup.
@MainActor final class MimicSetupModel: ObservableObject {
    enum Step: Int, CaseIterable {
        case project, agents, ci, options, result

        var caption: String {
            switch self {
            case .project: "setup.step.project"
            case .agents: "setup.step.agents"
            case .ci: "setup.step.ciShort"
            case .options: "setup.step.options"
            case .result: "setup.step.result"
            }
        }

        var title: String { text(self == .ci ? "setup.step.ci" : caption) }
    }

    enum CIService: String { case gitlab = "GitLab", jenkins = "Jenkins" }

    @Published var step = Step.project
    @Published var agent: AIProvider = .codex
    @Published var ciService = CIService.gitlab
    @Published var autoOpen = true
    @Published var login = true
    @Published var notify = true
    @Published private(set) var working = false { didSet { self.model.setupBusy = self.working } }
    @Published private(set) var statuses: [String: String] = [:]
    @Published private(set) var finished = false
    let model: TaskCoordinator
    private let defaults: UserDefaults
    private let home: URL
    private let system: any MimicSetupSystem
    private let codex: URL?
    private let app: URL
    init(model: TaskCoordinator, defaults: UserDefaults = .standard, home: URL = MimicSetupRules.codexHome(), system: any MimicSetupSystem = NativeMimicSetupSystem(), codex: URL? = MimicPluginInstaller.findCodex(), app: URL = Bundle.main.bundleURL) {
        self.model = model; self.defaults = defaults; self.home = home; self.system = system; self.codex = codex; self.app = app
        self.login = defaults.object(forKey: "setupLoginChoice") as? Bool ?? true
        self.notify = defaults.object(forKey: "setupNotificationChoice") as? Bool ?? true
        if let path = model.project?.path, let choices = defaults.dictionary(forKey: "setupAutoOpen") as? [String: Bool] { self.autoOpen = choices[path] ?? true }
    }
    func selectionChanged() {
        let choices = self.defaults.dictionary(forKey: "setupAutoOpen") as? [String: Bool] ?? [:]
        self.autoOpen = choices[self.model.selectedProjectPath] ?? true
    }
    var navigationLocked: Bool {
        model.admissionsClosed || working || model.importingProfile
            || model.ciSettings.checking || model.jenkinsSettings.checking
            || (step == .agents && model.aiSettings.checking != nil)
    }

    var canContinue: Bool {
        guard !navigationLocked else { return false }
        switch step {
        case .project:
            return model.hasCompatibleProfile && model.project != nil && !model.checking && !model.switchingBranch
        case .ci:
            let gitlab = model.ciSettings, jenkins = model.jenkinsSettings
            return (gitLabSaved || jenkinsSaved) && gitlab.enteredToken.isEmpty && jenkins.enteredToken.isEmpty
                && !gitlab.verified && !jenkins.verified
        case .agents, .options: return true
        case .result: return false
        }
    }

    private var gitLabSaved: Bool {
        let settings = model.ciSettings
        guard let connection = settings.connection else { return false }
        return settings.enteredToken.isEmpty && settings.error == nil && !settings.verified
            && settings.address == connection.baseURL.absoluteString && settings.projectPath == connection.projectPath
    }

    private var jenkinsSaved: Bool {
        let settings = model.jenkinsSettings
        guard let connection = settings.connection else { return false }
        return settings.enteredToken.isEmpty && settings.error == nil && !settings.verified
            && settings.address == connection.baseURL.absoluteString && settings.username == connection.username
    }

    func back() {
        guard !navigationLocked, let previous = Step(rawValue: step.rawValue - 1) else { return }
        step = previous
    }

    func next(skip: Bool = false) {
        guard !navigationLocked, let next = Step(rawValue: step.rawValue + 1), step != .options else { return }
        guard skip ? step == .agents || step == .ci : canContinue else { return }
        if step == .agents {
            for provider in AIProvider.cliProviders {
                let key = provider == .codex ? "setup.codex" : "setup.claude"
                guard provider != .codex || statuses[key] == nil else { continue }
                let settings = model.aiSettings
                statuses[key] = settings.errors[provider]?.localizationKey ?? (settings.capabilities[provider] == nil ? "setup.skipped" : "setup.cli.ready")
            }
            statuses["setup.openCode"] = statuses["setup.openCode"] ?? "setup.skipped"
        }
        if step == .ci {
            statuses["setup.gitlab"] = gitLabSaved ? "setup.connected" : "setup.skipped"
            statuses["setup.jenkins"] = jenkinsSaved ? "setup.connected" : "setup.skipped"
            if skip {
                model.ciSettings.enteredToken = ""
                model.ciSettings.invalidate()
                model.jenkinsSettings.enteredToken = ""
            }
        }
        step = next
    }

    var openCodeStatus: String {
        get { statuses["setup.openCode"].flatMap { $0 == "setup.skipped" ? nil : $0 } ?? "" }
        set { statuses["setup.openCode"] = newValue }
    }

    func connect() async {
        guard !self.model.admissionsClosed, !self.working else { return }; self.working = true; defer { self.working = false }
        guard let codex else { self.statuses["setup.codex"] = "setup.codex.missing"; return }
        do {
            let root = try MimicPluginExporter.export(app: self.app, readme: text("mcp.install.instructions"), description: text("mcp.plugin.description"), shortDescription: text("mcp.plugin.shortDescription"))
            try await MimicPluginInstaller.install(marketplace: root, codex: codex)
            self.statuses["setup.codex"] = "setup.connected"
        } catch { self.statuses["setup.codex"] = "setup.codex.failed" }
    }
    func apply() async {
        guard !self.model.admissionsClosed, !self.working, let path = self.model.project?.path else { return }
        self.working = true; defer { self.working = false }
        do {
            try MimicSetupRules.update(project: path, enabled: self.autoOpen, home: self.home)
            var choices = self.defaults.dictionary(forKey: "setupAutoOpen") as? [String: Bool] ?? [:]
            choices[path] = self.autoOpen; self.defaults.set(choices, forKey: "setupAutoOpen")
            self.statuses["setup.autoOpen"] = self.autoOpen ? "setup.enabled" : "setup.disabled"
        } catch { self.statuses["setup.autoOpen"] = "setup.rules.failed" }
        self.defaults.set(self.login, forKey: "setupLoginChoice")
        do {
            let previouslyRegistered = self.system.loginStatus == "setup.enabled" || self.system.loginStatus == "setup.approval"
            try await self.system.setLogin(enabled: self.login)
            if self.login && !previouslyRegistered { self.defaults.set(true, forKey: "setupOwnsLogin") }
            if !self.login { self.defaults.set(false, forKey: "setupOwnsLogin") }
            self.statuses["setup.login"] = self.system.loginStatus
        } catch { self.statuses["setup.login"] = "setup.login.failed" }
        self.defaults.set(self.notify, forKey: "setupNotificationChoice")
        let notificationStatus = await self.system.notifications(enabled: self.notify)
        self.defaults.set(self.notify && notificationStatus == "setup.enabled", forKey: "setupNotifications")
        self.statuses["setup.notify"] = notificationStatus
        self.statuses["setup.codex"] = self.statuses["setup.codex"] ?? "setup.skipped"
        self.step = .result; self.finished = true
    }
    /// Keeps credentials and history; partial failures remain visible and retryable.
    func uninstall() async {
        guard !self.model.admissionsClosed, !self.working else { return }; self.working = true; defer { self.working = false }
        if let codex {
            do { try await MimicPluginInstaller.uninstall(codex: codex); self.statuses["setup.codex"] = "setup.disabled" }
            catch { self.statuses["setup.codex"] = "setup.codex.removeFailed" }
        } else { self.statuses["setup.codex"] = "setup.codex.missing" }
        var choices = self.defaults.dictionary(forKey: "setupAutoOpen") as? [String: Bool] ?? [:]
        // Also cover the pilot rule when it has not yet been migrated by this wizard.
        let paths = Set(choices.keys).union(self.model.project.map { [$0.path] } ?? [])
        var failed = false
        for path in paths {
            do { try MimicSetupRules.update(project: path, enabled: false, home: self.home); choices[path] = nil }
            catch { failed = true }
        }
        self.defaults.set(choices, forKey: "setupAutoOpen")
        self.statuses["setup.autoOpen"] = failed ? "setup.rules.failed" : "setup.disabled"
        if self.defaults.bool(forKey: "setupOwnsLogin") {
            do { try await self.system.setLogin(enabled: false); self.defaults.set(false, forKey: "setupOwnsLogin"); self.statuses["setup.login"] = self.system.loginStatus }
            catch { self.statuses["setup.login"] = "setup.login.failed" }
        }
        self.step = .result; self.finished = true
    }
    var summaryKeys: [String] {
        ["setup.autoOpen", "setup.codex", "setup.claude", "setup.openCode", "setup.gitlab", "setup.jenkins", "setup.login", "setup.notify"]
            .filter { statuses[$0] != nil }
    }

    var report: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        return "Mimic \(version)\nmacOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n" + summaryKeys.map {
            text($0) + ": " + text(statuses[$0] ?? "setup.skipped")
        }.joined(separator: "\n")
    }
}

// MARK: - Setup wizard

struct MimicSetupView: View {
    @Environment(\.colorScheme) private var scheme
    private var appearance: PanelAppearance { model.appearance.selection }
    @ObservedObject var setup: MimicSetupModel
    @ObservedObject var model: TaskCoordinator
    let uninstallMode: Bool
    let close: () -> Void
    @State private var confirming = false
    @State private var copiedReport = false
    private var disconnecting: Bool { uninstallMode && !setup.finished }
    private var scrollDocumentID: String {
        switch setup.step {
        case .agents: "agents." + setup.agent.rawValue
        case .ci: "ci." + setup.ciService.rawValue
        default: String(setup.step.rawValue)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if !disconnecting {
                if setup.step == .agents {
                    serviceTabs([(.codex, "Codex"), (.claude, "Claude"), (.glm, "OpenCode")], selection: $setup.agent)
                        .accessibilityLabel(text("setup.step.agents"))
                } else if setup.step == .ci {
                    serviceTabs([(.gitlab, "GitLab"), (.jenkins, "Jenkins")], selection: $setup.ciService)
                        .accessibilityLabel(text("setup.step.ci"))
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    contents
                    if setup.working {
                        Text(text("setup.working")).mimicFont(.caption).mimicForeground(.muted)
                        ProgressView().accessibilityLabel(text("setup.working"))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, appearance.isRetro ? 17 : 0)
            }
            .scrollIndicators(appearance.isRetro ? .hidden : .automatic)
            .mimicRetroScrollbars()
            .id(scrollDocumentID)
            .accessibilityIdentifier("setup.body")
            footer
        }
        .padding(24)
        .frame(minWidth: 560, minHeight: 520)
        .disabled(model.updateReserved)
        .buttonStyle(MimicAuxiliaryButtonStyle())
        .onExitCommand { if !setup.navigationLocked { close() } }
        .onChange(of: model.selectedProjectPath) { _, _ in setup.selectionChanged() }
        .onChange(of: setup.step) { _, _ in copiedReport = false }
        .background(color(.paper))
        .mimicFont(.body)
        .mimicWindowChrome()
        .modifier(MimicAppearanceRoot(store: model.appearance))
        .mimicConfirmationDialog(text("setup.uninstall"), isPresented: $confirming, message: text("setup.uninstall.detail"),
                                 confirmation: text("setup.uninstall"), store: model.appearance) { Task { await setup.uninstall() } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(text(disconnecting ? "setup.uninstall" : "setup.title"))
                .mimicRetrofittedFont(.system(size: 18, weight: .semibold), role: .heading, bold: true)
                .accessibilityAddTraits(.isHeader)
            if !disconnecting {
                Text("\(setup.step.rawValue + 1). " + setup.step.title)
                    .mimicFont(.heading).accessibilityIdentifier("setup.step")
                HStack(alignment: .top, spacing: 5) {
                    ForEach(MimicSetupModel.Step.allCases, id: \.self) { step in
                        VStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: appearance.isRetro ? 0 : 2)
                                .fill(color(step.rawValue <= setup.step.rawValue ? .accent : .line)).frame(height: 3)
                            Text("\(step.rawValue + 1). " + text(step.caption))
                                .mimicFont(.caption).mimicForeground(step == setup.step ? .ink : .muted)
                                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        }.frame(maxWidth: .infinity)
                    }
                }.accessibilityHidden(true)
            }
        }.accessibilityIdentifier("setup.header")
    }

    private func serviceTabs<Value: Hashable>(_ tabs: [(Value, String)], selection: Binding<Value>) -> some View {
        HStack(spacing: 12) {
            ForEach(tabs.indices, id: \.self) { index in
                let (value, title) = tabs[index], selected = value == selection.wrappedValue
                Button { selection.wrappedValue = value } label: {
                    Text(title).frame(maxWidth: .infinity, minHeight: appearance.isRetro ? 0 : 20)
                }
                .buttonStyle(TileGridButtonStyle(primary: selected, selected: selected))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("setup.service." + title)
            }
        }.accessibilityElement(children: .contain)
    }

    @ViewBuilder private var contents: some View {
        if disconnecting {
            Text(text("setup.uninstall.detail"))
            Button(text("setup.uninstall")) { confirming = true }.disabled(setup.navigationLocked)
                .accessibilityIdentifier("setup.uninstall")
        } else {
            switch setup.step {
            case .project:
                ProfileSection(model: model, showsHeading: false)
                Text(text("setup.project.detail"))
                Text(model.project?.path ?? text("setup.project.none"))
                    .mimicFont(.caption).mimicForeground(.muted).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Button(text("project.add")) { model.chooseProject() }.disabled(!model.canSelectProject)
                if !model.message.isEmpty && !model.profileImportFailed {
                    Text(model.message).mimicFont(.caption).mimicForeground(.warning)
                }
            case .agents: agentForm
            case .ci:
                SettingsCard(cornerRadius: .cardRadius) {
                    switch setup.ciService {
                    case .gitlab: CISettingsView(settings: model.ciSettings, hasCheckout: model.project != nil, framed: false)
                    case .jenkins: JenkinsSettingsView(settings: model.jenkinsSettings, framed: false)
                    }
                }
            case .options:
                VStack(alignment: .leading, spacing: 16) {
                    Toggle(text("setup.autoOpen"), isOn: $setup.autoOpen).toggleStyle(MimicCheckboxStyle())
                        .accessibilityIdentifier("setup.autoOpen")
                    Text(text("setup.autoOpen.detail")).mimicFont(.caption).mimicForeground(.muted)
                    Toggle(text("setup.login"), isOn: $setup.login).toggleStyle(MimicCheckboxStyle()).accessibilityIdentifier("setup.login")
                    Toggle(text("setup.notify"), isOn: $setup.notify).toggleStyle(MimicCheckboxStyle()).accessibilityIdentifier("setup.notify")
                    Text(text("setup.options.detail")).mimicFont(.caption).mimicForeground(.muted)
                }.disabled(setup.working)
            case .result: result
            }
        }
    }

    private var agentForm: some View {
        SettingsCard(cornerRadius: .cardRadius) {
            if setup.agent == .glm {
                OpenCodeSettingsView(settings: model.aiSettings, analysisActive: model.analysis.isActive,
                                     setupStatus: $setup.openCodeStatus)
            } else {
                Text(setup.agent.displayName + " CLI").mimicFont(.heading)
                AIProviderSettingsView(provider: setup.agent, settings: model.aiSettings, analysis: model.analysis, inSetup: true)
                if setup.agent == .codex {
                    Text(text("setup.codex.panel")).mimicFont(.heading)
                    Button(text("mcp.connect")) { Task { await setup.connect() } }
                        .disabled(setup.navigationLocked).accessibilityIdentifier("setup.connect")
                    if let status = setup.statuses["setup.codex"] { statusView(status, for: "setup.codex") }
                }
            }
        }.id(setup.agent)
    }

    private var result: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(text("setup.summary.detail"))
            ForEach(setup.summaryKeys, id: \.self) { key in
                VStack(alignment: .leading, spacing: 4) {
                    Text(text(key)).mimicFont(.heading)
                    if let status = setup.statuses[key] { statusView(status, for: key) }
                }
            }
            if !uninstallMode { Text(text("setup.autoOpen.notRun")).mimicFont(.caption).mimicForeground(.muted) }
            MimicActionLayout {
                Button(text("setup.copyReport")) {
                    NSPasteboard.general.clearContents()
                    copiedReport = NSPasteboard.general.setString(setup.report, forType: .string)
                }
                Button(text("setup.systemSettings")) { SMAppService.openSystemSettingsLoginItems() }
            }
            if copiedReport { Text(text("setup.report.copied")).mimicFont(.caption).mimicForeground(.success) }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            HStack(spacing: 12) {
                if !uninstallMode && setup.step != .project {
                    Button(text("setup.back")) { setup.back() }.disabled(setup.navigationLocked)
                }
                Spacer()
                if uninstallMode || setup.step == .result {
                    Button(text("setup.close"), action: close).disabled(setup.navigationLocked)
                } else {
                    if setup.step == .agents || setup.step == .ci {
                        Button(text("setup.skip")) { setup.next(skip: true) }.disabled(setup.navigationLocked)
                    }
                    Button {
                        if setup.step == .options { Task { await setup.apply() } }
                        else { setup.next() }
                    } label: {
                        Text(text(setup.step == .options ? "setup.apply" : "setup.next"))
                            .frame(minWidth: setup.step == .agents || setup.step == .ci ? 90 : 48)
                    }
                    .buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
                        .disabled(!setup.canContinue).keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("setup.next")
                }
            }
        }.accessibilityIdentifier("setup.footer")
    }

    private func color(_ role: PanelColorRole) -> Color {
        Color(nsColor: MimicTheme.resolved(role, appearance: appearance, dark: scheme == .dark))
    }

    private func statusView(_ status: String, for key: String) -> some View {
        let warnings = ["setup.denied", "setup.approval", "setup.failed", "setup.codex.missing", "setup.codex.failed",
                        "setup.codex.removeFailed", "setup.rules.failed", "setup.login.failed"]
        return Text(text(status)).mimicFont(.caption)
            .mimicForeground(warnings.contains(status) || status.hasPrefix("ai.error.") || status.hasPrefix("opencode.settings.missing") ? .warning
                             : ["setup.connected", "setup.enabled", "setup.cli.ready"].contains(status) ? .success : .muted)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("setup.status." + key)
    }
}

/// Observes transitions only; historical results are never re-notified when the app starts.
@MainActor final class MimicTaskNotifications {
    private let defaults: UserDefaults
    private var previous: [UUID: TaskStatus] = [:]
    private var remote: [UUID: String] = [:]
    private let deliver: (@MainActor (UUID, Bool) -> Void)?
    init(defaults: UserDefaults = .standard, deliver: (@MainActor (UUID, Bool) -> Void)? = nil) { self.defaults = defaults; self.deliver = deliver }
    func update(records: [TaskRecord], runs: [RemoteTestRun]) {
        for record in records {
            if let old = self.previous[record.id], old != record.status, record.status == .succeeded || record.status == .failed {
                self.send(id: record.id, success: record.status == .succeeded)
            }
        }
        for run in runs {
            if let old = self.remote[run.id], old != run.status, run.status == "SUCCESS" || run.status == "FAILURE" || run.status == "success" || run.status == "failed" {
                self.send(id: run.id, success: run.status == "SUCCESS" || run.status == "success")
            }
        }
        self.previous = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.status) })
        self.remote = Dictionary(uniqueKeysWithValues: runs.map { ($0.id, $0.status) })
    }
    private func send(id: UUID, success: Bool) {
        guard self.defaults.bool(forKey: "setupNotifications") else { return }
        if let deliver { deliver(id, success); return }
        let content = UNMutableNotificationContent(); content.title = text("app.name")
        content.body = text(success ? "setup.notification.success" : "setup.notification.failure"); content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id.uuidString, content: content, trigger: nil)) { _ in }
    }
}
