//
//  SettingsPage.swift
//  Mimic
//
//  Created by Василий Маслов on 05.10.2026.
import AppKit
import SwiftUI
import MimicCore

// MARK: - Retained documents

struct MimicPageInteraction: ViewModifier {
    let visible: Bool
    func body(content: Content) -> some View {
        content.opacity(self.visible ? 1 : 0).allowsHitTesting(self.visible)
            .disabled(!self.visible).accessibilityHidden(!self.visible)
    }
}

/// Hiding the native scroll view also excludes its controls from AppKit's key-view loop.
/// Its document remains mounted, retaining local state and the clip view's scroll offset.
struct MimicDocumentVisibility: NSViewRepresentable {
    let page: PanelPage
    let visible: Bool
    var scrollEdges: MimicScrollEdgeController?
    var verticalInset: CGFloat = 0
    func makeNSView(context: Context) -> Marker { Marker(page: self.page, visible: self.visible) }
    func updateNSView(_ view: Marker, context: Context) {
        view.scrollEdges = scrollEdges
        view.verticalInset = verticalInset
        view.visible = self.visible; view.appearanceChoice = context.environment.mimicPanelAppearance
        view.updateVisibility()
    }
    static func dismantleNSView(_ view: Marker, coordinator: ()) { view.scrollEdges = nil }
    final class Marker: NSView {
        let page: PanelPage
        var visible: Bool
        /// The retained host wins over delayed SwiftUI updates from an inactive graph.
        var hostVisibility: (() -> Bool)?
        private var effectiveVisible: Bool { hostVisibility?() ?? visible }
        var appearanceChoice = PanelAppearance.tileGrid
        var scrollEdges: MimicScrollEdgeController? {
            didSet { if oldValue !== scrollEdges { oldValue?.detach() } }
        }
        var verticalInset: CGFloat = 0
        private var retroScroller: NativeRetroScrollbar?
        private var retainedOffset: NSPoint?
        init(page: PanelPage, visible: Bool) { self.page = page; self.visible = visible; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); self.updateVisibility() }
        override func viewDidMoveToSuperview() { super.viewDidMoveToSuperview(); self.updateVisibility() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        func updateVisibility() {
            guard let scroll = self.enclosingScrollView else { scrollEdges?.detach(); return }
            if appearanceChoice.isRetro {
                if retroScroller == nil {
                    let scroller = NativeRetroScrollbar(scroll: scroll); scroll.addSubview(scroller); retroScroller = scroller
                }
                retroScroller?.appearanceChoice = appearanceChoice; retroScroller?.refresh()
            } else { retroScroller?.removeFromSuperview(); retroScroller = nil }
            scroll.identifier = NSUserInterfaceItemIdentifier(self.page == .home ? "page.home" : "page.settings")
            if !self.effectiveVisible, !scroll.isHidden {
                // Freeze a reveal already in flight before retaining the hidden document.
                let clip = scroll.contentView
                let animating = clip.layer?.animationKeys()?.isEmpty == false
                let current = animating ? clip.layer?.presentation()?.bounds.origin ?? clip.bounds.origin : clip.bounds.origin
                clip.layer?.removeAllAnimations(); clip.scroll(to: current)
                scroll.reflectScrolledClipView(clip)
                retainedOffset = current
            }
            let restoring = self.effectiveVisible && scroll.isHidden
            if scroll.isHidden == self.effectiveVisible { scroll.isHidden = !self.effectiveVisible }
            if self.effectiveVisible {
                scrollEdges?.attach(clip: scroll.contentView, marker: self, inset: verticalInset, fadeDistance: MimicMetrics.large)
            } else { scrollEdges?.detach() }
            if restoring, let retainedOffset {
                // SwiftUI resets a newly unhidden clip view on its next layout pass.
                // Restore once after that pass; later explicit navigation can seek its own target.
                DispatchQueue.main.async { [weak self, weak scroll] in
                    guard let self, self.effectiveVisible, let scroll, !scroll.isHidden else { return }
                    scroll.layoutSubtreeIfNeeded()
                    scroll.contentView.scroll(to: retainedOffset); scroll.reflectScrolledClipView(scroll.contentView)
                }
            }
        }
        override func layout() { super.layout(); retroScroller?.refresh(); scrollEdges?.refresh() }
    }
}

struct SettingsNavigationBar: View {
    @ObservedObject var model: TaskCoordinator
    private var theme = MimicTheme()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            backButton
            Text(text("settings")).mimicFont(.heading).accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, MimicMetrics.documentInset)
        .padding(.top, 12).padding(.bottom, 4)
        .accessibilityIdentifier("settings.navigation")
    }

    @ViewBuilder private var backButton: some View {
        let button = Button { model.returnHome() } label: {
            Label(text("settings.back.home"), systemImage: "chevron.left")
                .mimicFont(.caption)
                .frame(maxWidth: theme.retro ? .infinity : nil, alignment: .leading)
        }.accessibilityIdentifier("settings.back")
        if theme.retro { button.buttonStyle(NativeRetroPrimitiveButtonStyle(height: 32)) }
        else { button.buttonStyle(RowButtonStyle()) }
    }
}

// MARK: - Retained category documents

/// Category bodies stay mounted, preserving form drafts and asynchronous checks across navigation.
struct SettingsContent: View {
    @ObservedObject var model: TaskCoordinator
    private var theme = MimicTheme()
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(SettingsGroup.allCases) { group in
                VStack(alignment: .leading, spacing: 12) {
                    Text(group.title).mimicFont(.heading).accessibilityAddTraits(.isHeader)
                    contents(group)
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(MimicPageInteraction(visible: model.settingsGroup == group))
                    .frame(height: model.settingsGroup == group ? nil : 0, alignment: .top).clipped()
                    .id(group.scrollID).accessibilityIdentifier(group.scrollID)
            }
        }.controlSize(.small).mimicFont(.body).accessibilityIdentifier("settings.page")
    }

    @ViewBuilder private func contents(_ group: SettingsGroup) -> some View {
        switch group {
        case .application:
            SettingsCard { MimicSystemOptionsView(options: model.systemOptions) }
            if let updater = model.updater { SettingsCard(cornerRadius: .cardRadius) { MimicUpdateSettings(updater: updater) } }
            SettingsCard {
                Text(text("settings.service")).mimicFont(.heading)
                serviceAction(text("setup.title"), identifier: "setup.open") { model.showSetup?() }
                serviceAction(text("interface.map.title"), identifier: "interface.map.open") { model.showInterfaceMap?() }
                serviceAction(text("quit"), identifier: "settings.quit") { NSApp.terminate(nil) }
            }
            SettingsCard { MimicAboutSettings() }
        case .appearance:
            AppearanceSettingsContent(model: model)
        case .environment:
            ProfileSection(model: model, inSettings: true)
            SettingsCard {
                ProjectSelectionSettingsView(model: model)
                VStack(alignment: .leading, spacing: 8) {
                    Text(text("settings.workspace")).mimicFont(.heading)
                    Text(model.project?.appleTarget?.path ?? text("settings.workspace.empty"))
                        .mimicFont(.caption).mimicForeground(.muted)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Button(text("settings.choose")) { model.chooseAppleTarget() }
                        .disabled(model.project == nil || model.busy || model.pendingCount > 0)
                        .accessibilityIdentifier("settings.workspace.choose")
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(text("xcode.selection")).mimicFont(.heading)
                    Text(model.project?.developerDirectory ?? text("xcode.system"))
                        .mimicFont(.caption).mimicForeground(.muted)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    MimicActionLayout {
                        Button(text("xcode.choose")) { model.chooseXcode() }
                        Button(text("xcode.reset")) { model.resetXcode() }
                    }.disabled(model.switchingBranch)
                }
            }
        case .aiIntegrations:
            AIIntegrationsSettingsView(model: model, settings: model.aiSettings, usage: model.aiUsage, analysis: model.analysis)
        case .ci:
            SettingsCard { CISettingsView(settings: model.ciSettings, hasCheckout: model.project != nil, framed: false) }
            SettingsCard { JenkinsSettingsView(settings: model.jenkinsSettings, framed: false) }
            SettingsCard { CILaunchPreferencesView(preferences: model.ciLaunchPreferences, framed: false) }
        case .diagnostics:
            SettingsCard(cornerRadius: .cardRadius, background: .paper) { FrameDiagnosticsSettingsView(settings: model.frameDiagnostics) }
            SettingsCard(cornerRadius: .cardRadius, background: .paper) {
                Text(text("settings.environment.diagnostics")).mimicFont(.heading).accessibilityAddTraits(.isHeader)
                diagnosticsRefresh
                    .disabled(model.project == nil || model.checking || model.switchingBranch)
                    .accessibilityIdentifier("settings.diagnostics.refresh")
                MimicDisclosure(text("settings.details"), isExpanded: $model.settingsDiagnosticsExpanded, trailingIndicator: true) {
                    diagnosticDetails
                }
            }
        }
    }

    @ViewBuilder private var diagnosticsRefresh: some View {
        let refresh = {
            model.settingsDiagnosticsExpanded = true
            model.refresh()
        }
        if theme.retro {
            Button(text("refresh"), action: refresh).buttonStyle(MimicAuxiliaryButtonStyle())
        } else {
            Button(action: refresh) {
                Text(text("refresh")).mimicFont(.heading)
                    .frame(maxWidth: .infinity, minHeight: MimicTheme.metric(.controlHeight), alignment: .leading)
            }.buttonStyle(RowButtonStyle(contentInsets: EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12),
                                         foreground: theme.color(.ink)))
        }
    }

    private var diagnosticDetails: some View {
        let invalid = model.diagnostic == text("project.invalid") || model.diagnostic == text("checkout.changed")
        let path = model.project?.path
        let lines = model.diagnostic.components(separatedBy: "\n")
        // The inspector includes the checkout as its first line. Show the selectable path once.
        let report = lines.first == path ? lines.dropFirst().joined(separator: "\n") : model.diagnostic
        return VStack(alignment: .leading, spacing: 4) {
            if model.checking {
                Text(text("settings.diagnostics.checking")).mimicFont(.caption).mimicForeground(.muted)
            } else if invalid {
                Text(text("settings.diagnostics.invalid")).mimicFont(.caption).mimicForeground(.warning)
            } else {
                if !report.isEmpty { diagnosticLine(report) }
                if let path { diagnosticLine(path) }
            }
        }
        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("settings.environment.status")
    }

    private func diagnosticLine(_ value: String) -> some View {
        Text(value).mimicRetrofittedFont(.system(size: 11, design: .monospaced), role: .caption).mimicForeground(.muted)
    }

    private func serviceAction(_ title: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").accessibilityHidden(true)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(RowButtonStyle()).accessibilityIdentifier(identifier)
    }
}

/// Product identity stays at the end of application settings, independent of the updater.
struct MimicAboutSettings: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(text("settings.about.title")).mimicFont(.heading).accessibilityAddTraits(.isHeader)
            Text(String(format: text("settings.about.version"), MimicVersion.version, MimicVersion.build))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings.about.version")
            Text(text("settings.about.author")).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("settings.about.author")
        }.mimicFont(.caption).accessibilityIdentifier("settings.about")
    }
}

/// Project choice belongs to environment settings; full paths distinguish identically named checkouts.
struct ProjectSelectionSettingsView: View {
    @ObservedObject var model: TaskCoordinator
    private var theme = MimicTheme()
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text("project")).mimicFont(.heading).accessibilityAddTraits(.isHeader)
            Text(text("settings.project.checkout")).mimicFont(.caption)
            Menu {
                ForEach(self.model.projects) { project in
                    Button { self.model.selectProject(project) } label: {
                        if project.path == self.model.selectedProjectPath { Label(project.path, systemImage: "checkmark") }
                        else { Text(project.path) }
                    }
                }
            } label: {
                Text(self.model.project.map { URL(fileURLWithPath: $0.path).lastPathComponent } ?? text("checkout.choose"))
                    .lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.menuStyle(.borderlessButton)
                .mimicMenu(self.model.project.map { URL(fileURLWithPath: $0.path).lastPathComponent } ?? text("checkout.choose"), items: model.projects.map { project in
                .init(project.path, id: project.path, enabled: { model.canSelectProject }, checked: model.selectedProjectPath == project.path) { model.selectProject(project) }
            })
                .frame(height: 32)
                .padding(.horizontal, theme.retro ? 0 : 8)
                .background(theme.retro ? Color.clear : theme.color(.raised),
                            in: RoundedRectangle(cornerRadius: MimicTheme.metric(.controlRadius)))
                .overlay {
                    if !theme.retro {
                        RoundedRectangle(cornerRadius: MimicTheme.metric(.controlRadius))
                            .strokeBorder(theme.color(.inputLine)).allowsHitTesting(false)
                    }
                }
                .disabled(!self.model.canSelectProject || self.model.projects.isEmpty)
                .accessibilityLabel(text("project.choose"))
                .accessibilityValue(self.model.project?.path ?? text("project.no.branch"))
                .accessibilityIdentifier("settings.project.select")
            if let project = self.model.project {
                Text(project.path).mimicFont(.caption).foregroundStyle(.secondary)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.project.path")
                Text(text("task.commit") + " · " + project.commit)
                    .mimicFont(.caption).mimicForeground(.muted)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Button(text("project.add")) { self.model.chooseProject() }
                .disabled(!self.model.canSelectProject).accessibilityIdentifier("settings.project.add")
        }.accessibilityIdentifier("settings.project")
    }
}

// MARK: - Shared form vocabulary

/// A single frame can be omitted when the form is already inside a settings group.
struct SettingsFormContainer<Content: View>: View {
    var framed = true
    @ViewBuilder let content: () -> Content
    var body: some View {
        if self.framed { Surface(content: self.content) }
        else { self.content() }
    }
}

struct SettingsField<Content: View>: View {
    let title: String
    var connectionControl = false
    @ViewBuilder let content: () -> Content
    @FocusState private var focused: Bool
    private var theme = MimicTheme()

    var body: some View {
        VStack(alignment: .leading, spacing: MimicMetrics.small) {
            Text(self.title).mimicFont(.caption).foregroundStyle(.secondary)
            if connectionControl && !theme.retro {
                let shape = RoundedRectangle(cornerRadius: MimicTheme.metric(.controlRadius))
                self.content().textFieldStyle(.plain).focused($focused).accessibilityLabel(self.title)
                    .padding(.horizontal, MimicMetrics.large)
                    .frame(minHeight: MimicTheme.metric(.controlHeight))
                    .background(theme.color(.paper), in: shape)
                    .overlay(shape.strokeBorder(theme.color(focused ? .accent : .inputLine),
                                                lineWidth: MimicTheme.metric(focused ? .focusWidth : .borderWidth)))
            } else {
                self.content().textFieldStyle(.roundedBorder).accessibilityLabel(self.title)
            }
        }
    }
}

/// Connection identity and verification are separate: Check never implies Save.
struct CIConnectionForm<Fields: View, Credential: View>: View {
    let service: String
    let connected: Bool
    let checking: Bool
    let verified: Bool
    let error: String?
    var unavailable: String? = nil
    let check: () -> Void
    let save: () -> Void
    let disconnect: () -> Void
    let identifier: String
    @ViewBuilder let fields: () -> Fields
    @ViewBuilder let credential: () -> Credential

    var body: some View {
        VStack(alignment: .leading, spacing: MimicMetrics.medium) {
            VStack(alignment: .leading, spacing: 4) {
                Text(self.service).mimicFont(.heading).accessibilityAddTraits(.isHeader)
                Text(text(self.connected ? "settings.connection.connected" : "settings.connection.disconnected"))
                    .mimicFont(.caption).mimicForeground(self.connected ? .success : .muted)
            }
            self.fields()
            if self.connected { Text(text("settings.token.keep")).mimicFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            self.credential()
            if let unavailable = self.unavailable { Text(unavailable).mimicFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            MimicActionLayout {
                Button(text("ci.check"), action: self.check)
                    .buttonStyle(MimicAuxiliaryButtonStyle(primary: !self.verified))
                    .disabled(self.unavailable != nil).accessibilityIdentifier(self.identifier + ".check")
                Button(text("ci.save"), action: self.save).buttonStyle(MimicAuxiliaryButtonStyle(primary: self.verified))
                    .disabled(!self.verified || self.unavailable != nil).accessibilityIdentifier(self.identifier + ".save")
                if self.connected { Button(text("ci.disconnect"), action: self.disconnect).accessibilityIdentifier(self.identifier + ".disconnect") }
            }
            if self.checking {
                HStack { ProgressView().controlSize(.small); Text(text("settings.connection.checking")) }
                    .accessibilityIdentifier(self.identifier + ".checking")
            } else if let error = self.error {
                Text(error).mimicForeground(.warning).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(self.identifier + ".error")
            } else if self.verified {
                Label(text("settings.connection.verified"), systemImage: "checkmark.circle.fill").mimicForeground(.success).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(self.identifier + ".verified")
            }
        }.mimicFont(.body).disabled(self.checking).accessibilityIdentifier(self.identifier + ".settings")
    }
}
