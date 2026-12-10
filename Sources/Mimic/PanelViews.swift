//
//  PanelViews.swift
//  Mimic
//
//  Created by Василий Маслов on 01.10.2026.
import AppKit
import SwiftUI
import MimicCore

/// Both documents retain their view identity and scroll position inside one bounded panel.
struct MimicPanel: View {
    private var theme = MimicTheme()
    @ObservedObject
    var model: TaskCoordinator
    @ObservedObject private var layout: PanelLayoutController
    @Environment(\.mimicTextScale) private var textScale

    // The home list meets the control row so the scroll edge starts directly below it.
    private var chromeBottomInset: CGFloat {
        model.panelPage == .home && model.appearance.selection == .tileGrid ? 0 : MimicMetrics.medium
    }

    init(model: TaskCoordinator) { self.model = model; self.layout = model.panelLayout }

    var body: some View {
        VStack(spacing: 0) {
            MimicChrome {
                VStack(spacing: 0) {
                    TileGridIdentity(model: model)
                }.frame(minHeight: MimicMetrics.footerRow)
                    .padding(.horizontal, MimicMetrics.documentInset)
                    .padding(.top, MimicMetrics.medium)
                    .padding(.bottom, chromeBottomInset)
            }
            PanelNoticeBanner(center: model.panelNotices, checkout: model.project?.path, browserOwnsBranch: model.expandedSection == .branches,
                              openDraft: model.openPanelNoticeDraft)
            if let updater = self.model.updater { MimicUpdateNotice(updater: updater) }
            GeometryReader { bounds in
                ZStack(alignment: .topLeading) {
                    MimicDocumentHost(model: model, visible: model.panelVisible && model.panelPage == .home, content: MimicHomeDocument(model: model)
                        .environment(\.mimicPresentationVisible, model.panelPage == .home && model.panelVisible))
                        .frame(width: bounds.size.width, height: bounds.size.height)
                        .modifier(MimicPageInteraction(visible: self.model.panelPage == .home))
                    MimicDocumentHost(model: model, visible: model.panelVisible && model.panelPage == .settings, content: SettingsDocument(model: model)
                        .environment(\.mimicPresentationVisible, model.panelPage == .settings && model.panelVisible))
                        .frame(width: bounds.size.width, height: bounds.size.height)
                        .modifier(MimicPageInteraction(visible: self.model.panelPage == .settings))
                }
            }
            MimicFooter(model: self.model)
        }.frame(width: model.appearance.selection.panelWidth).frame(maxHeight: .infinity).mimicFont(.body).tint(theme.color(.accent)).buttonStyle(MimicButtonStyle())
            .background(theme.color(.paper)).clipShape(RoundedRectangle(cornerRadius: theme.panelRadius))
            .overlay(alignment: .topTrailing) { chromeOverlay }
            .modifier(MimicAppearanceRoot(store: model.appearance))
            .environment(\.mimicMotionSettings, self.model.motionSettings)
            .environment(\.mimicPresentationVisible, model.panelVisible)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("toolbox.panel")
            .disabled(self.model.updateReserved)
            .onChange(of: model.panelPage) { _, _ in layout.cancelPresentation() }
            .onChange(of: model.selectedProjectPath) { _, _ in layout.cancelPresentation() }
    }

    /// Keep popovers in the owning window so click-away dismissal and Escape share the panel's lifecycle.
    @ViewBuilder private var chromeOverlay: some View {
        if model.panelPage == .home, layout.catalogVisible || model.expandedSection == .branches {
            GeometryReader { bounds in
                let top = max(32, 24 * textScale) + 2 * MimicMetrics.medium + chromeBottomInset
                ZStack(alignment: .topTrailing) {
                    Color.black.opacity(0.001).contentShape(Rectangle()).onTapGesture { dismissChromeOverlay() }.accessibilityHidden(true)
                    Group {
                        if layout.catalogVisible {
                            PanelTileCatalog(model: model, layout: layout, maximumHeight: bounds.size.height - top - 48)
                                .frame(width: min(292 * max(1, textScale), max(1, bounds.size.width - 64)))
                        } else {
                            BranchPicker(model: model, maximumHeight: min(400, max(1, bounds.size.height - top - 16)) - 32)
                                .frame(width: max(1, bounds.size.width - 64))
                        }
                    }.padding(16).background(theme.color(.raised), in: RoundedRectangle(cornerRadius: theme.retro ? 0 : 18))
                        .modifier(NativeRetroSurface())
                        .overlay {
                            if !theme.retro {
                                RoundedRectangle(cornerRadius: 18).strokeBorder(theme.color(.line), lineWidth: 1).allowsHitTesting(false)
                            }
                        }
                        .shadow(color: .black.opacity(theme.retro ? 0 : 0.16), radius: 24, y: 8)
                        .padding(.horizontal, 16)
                }.padding(.top, top)
            }
        }
    }
    private func dismissChromeOverlay() {
        layout.cancelPresentation()
        if model.expandedSection == .branches { model.expandedSection = nil }
    }

}

/// The native clip view drives the fades independently of the retained document.
private struct MimicHomeDocument: View {
    let model: TaskCoordinator
    @Environment(\.mimicPresentationVisible) private var visible
    @State private var scrollEdges = MimicScrollEdgeController()
    private var accessibility = MimicAccessibility()

    var body: some View {
        let usesGradient = model.appearance.selection == .tileGrid
        let materialEdges = usesGradient && !accessibility.reduceTransparency && !accessibility.increasedContrast
        let inset = MimicMetrics.documentInset
        let topInset = usesGradient ? MimicMetrics.small : inset
        ScrollViewReader { proxy in
            ScrollView {
                MimicHomeContent(model: model)
                    .padding(.horizontal, inset)
                    .padding(.top, topInset)
                    .padding(.bottom, topInset)
                    // The R1 rail overlays the native clip view; keep the document inset beside it.
                    .padding(.trailing, usesGradient ? 0 : 17)
                    .background(MimicDocumentVisibility(page: .home, visible: visible, scrollEdges: materialEdges ? scrollEdges : nil, verticalInset: topInset))
            }.scrollIndicators(.hidden).modifier(MimicScrollEdges(gradient: usesGradient, scrollEdges: scrollEdges))
                .modifier(MimicPanelScrollDriver(model: self.model, scroll: self.model.panelScroll, page: .home, proxy: proxy))
        }
    }
}

private struct MimicHomeContent: View {
    @ObservedObject var model: TaskCoordinator
    var body: some View {
        VStack(alignment: .leading, spacing: MimicMetrics.large) {
            if model.macroPilotPreview(for: model.project) == nil, let preview = model.macroPreview {
                MacroLauncherPreview(model: preview)
            }
            if model.hasCompatibleProfile { HomePage(model: model) }
            else { ProfileSetupView(model: model) }
        }
    }
}

// MARK: - Retained document graphs

/// A scroll transaction updates only its own graph, leaving the other document's controls retained.
private struct MimicDocumentHost<Content: View>: NSViewRepresentable {
    let model: TaskCoordinator
    let visible: Bool
    let content: Content

    /// The documents observe their own data. Only environment changes cross the hosting boundary.
    struct Inputs: Equatable {
        let model: ObjectIdentifier
        let visible: Bool
        let appearance: PanelAppearance
        let textScale: CGFloat
        let colorScheme: ColorScheme
        let contrast: ColorSchemeContrast
        let reduceMotion: Bool
        let reduceTransparency: Bool
        let enabled: Bool
        let motionSettings: ObjectIdentifier?
        #if DEBUG
        let preview: ObjectIdentifier?
        #endif

        init(model: TaskCoordinator, visible: Bool, environment: EnvironmentValues) {
            self.model = ObjectIdentifier(model)
            self.visible = visible
            appearance = environment.mimicPanelAppearance
            textScale = environment.mimicTextScale
            colorScheme = environment.colorScheme
            contrast = environment.colorSchemeContrast
            reduceMotion = environment.accessibilityReduceMotion
            reduceTransparency = environment.accessibilityReduceTransparency
            enabled = environment.isEnabled
            motionSettings = environment.mimicMotionSettings.map(ObjectIdentifier.init)
            #if DEBUG
            preview = environment[MimicAppearancePreview.self].map(ObjectIdentifier.init)
            #endif
        }
    }

    func makeNSView(context: Context) -> DocumentView {
        let inputs = Inputs(model: model, visible: visible, environment: context.environment)
        let view = DocumentView(rootView: MimicDocumentRoot(content: content, inherited: context.environment), inputs: inputs)
        view.desiredVisible = visible
        return view
    }
    func updateNSView(_ view: DocumentView, context: Context) {
        let visibilityChanged = view.desiredVisible != visible
        let inputs = Inputs(model: model, visible: visible, environment: context.environment)
        guard visibilityChanged || visible && view.inputs != inputs else { return }
        view.desiredVisible = visible
        if visibilityChanged, !visible, view.hasLaidOut { view.updateDocumentVisibility() }
        if visible, view.hosting.isHidden { view.hosting.isHidden = false }
        // Commit the inner scroll's visibility once before freezing the inactive graph.
        // Otherwise it never captures the offset that must be restored when returning.
        view.inputs = inputs
        FramePerformanceTrace.event("Document inputs changed")
        view.hosting.rootView = MimicDocumentRoot(content: content, inherited: context.environment)
        if visibilityChanged, visible, view.hasLaidOut {
            view.hosting.layoutSubtreeIfNeeded()
            view.updateDocumentVisibility()
        }
        // Commit inner scroll visibility and its retained offset before excluding the complete graph.
        if view.hasLaidOut, !visible, !view.hosting.isHidden {
            view.hosting.layoutSubtreeIfNeeded(); view.hosting.isHidden = true
        }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DocumentView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    /// Opacity alone retains native hosting work in the window's layout and hover passes.
    /// Mount once to establish scroll identities, then hide the whole inactive document.
    final class DocumentView: NSView {
        let hosting: NSHostingView<MimicDocumentRoot<Content>>
        var inputs: Inputs
        private weak var documentVisibility: MimicDocumentVisibility.Marker?
        var desiredVisible = true
        private(set) var hasLaidOut = false
        override var isFlipped: Bool { true }
        init(rootView: MimicDocumentRoot<Content>, inputs: Inputs) {
            self.inputs = inputs
            hosting = NSHostingView(rootView: rootView)
            super.init(frame: .zero)
            // The panel's bounded viewport owns size; intrinsic height must not resize it.
            hosting.sizingOptions = []
            addSubview(hosting)
        }
        required init?(coder: NSCoder) { nil }
        override func layout() {
            super.layout()
            hosting.frame = bounds
            if !hasLaidOut, !desiredVisible { hosting.layoutSubtreeIfNeeded() }
            if !hasLaidOut { updateDocumentVisibility() }
            hasLaidOut = true
            if hosting.isHidden == desiredVisible { hosting.isHidden = !desiredVisible }
        }

        /// Native visibility cannot wait for a SwiftUI update after its hosting graph is hidden.
        func updateDocumentVisibility() {
            // A hidden hosting view may defer rebuilding its native descendants.
            // The retained marker still owns the scroll view and its saved offset.
            if let marker = documentVisibility, marker.isDescendant(of: hosting) {
                marker.visible = desiredVisible; marker.updateVisibility()
                return
            }
            func visit(_ view: NSView) {
                if let marker = view as? MimicDocumentVisibility.Marker {
                    documentVisibility = marker
                    marker.hostVisibility = { [weak self] in self?.desiredVisible ?? false }
                    marker.visible = desiredVisible; marker.updateVisibility()
                }
                view.subviews.forEach(visit)
            }
            visit(hosting)
        }
    }
}

/// Carry the owning panel's theme, font, accessibility and interaction environment across the host boundary.
private struct MimicDocumentRoot<Content: View>: View {
    let content: Content
    let inherited: EnvironmentValues
    var body: some View { content.mimicTooltipCoordinateRoot().environment(\.self, inherited) }
}

/// The available width selects sidebar or menu without replacing retained category bodies.
struct SettingsDocument: View {
    let model: TaskCoordinator
    @Environment(\.mimicTextScale) private var textScale
    @Environment(\.mimicPresentationVisible) private var visible
    private var theme = MimicTheme()
    var body: some View {
        GeometryReader { bounds in
            VStack(spacing: 0) {
                SettingsNavigationBar(model: model)
                let compact = bounds.size.width < 500 || textScale > 1.2
                if compact {
                    SettingsCategoryNavigation(model: model, compact: true)
                        .padding(.horizontal, 16).padding(.top, 8)
                }
                HStack(alignment: .top, spacing: compact ? 0 : 12) {
                    if !compact {
                        ScrollView { SettingsCategoryNavigation(model: model) }.scrollIndicators(.hidden)
                            .frame(width: 148).padding(.leading, 16).padding(.top, 8).padding(.bottom, 12)
                    }
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                Color.clear.frame(height: 0).id("settings.top").accessibilityHidden(true)
                                SettingsContent(model: model)
                            }.padding(.top, 8).padding(.bottom, 16)
                                .padding(.trailing, 16).padding(.leading, compact ? 16 : 0)
                                .padding(.trailing, theme.retro ? 17 : 0)
                                .background(MimicDocumentVisibility(page: .settings, visible: visible))
                        }.scrollIndicators(.hidden).modifier(MimicScrollEdges(gradient: model.appearance.selection == .tileGrid))
                            .modifier(MimicPanelScrollDriver(model: model, scroll: model.settingsScroll, page: .settings, proxy: proxy))
                    }
                }
            }
        }.background(theme.color(.paper)).foregroundStyle(theme.color(.ink)).tint(theme.color(.accent))
            .buttonStyle(TileGridButtonStyle())
            // Settings retain the shared typography and text-scaling policy.
            .environment(\.mimicPanelAppearance, theme.retro ? theme.appearance : .tileGrid)
    }
}

/// Observes only scroll requests, without rebuilding the panel document on cancellation.
private struct MimicPanelScrollDriver: ViewModifier {
    let model: TaskCoordinator
    @ObservedObject var scroll: MimicPanelScroll
    let page: PanelPage
    let proxy: ScrollViewProxy
    func body(content: Content) -> some View {
        content.background(MimicScrollCancellation(cancel: { self.model.panelPage == self.page && self.scroll.cancel() }))
            .onChange(of: scroll.request) { _, _ in scrollPanel(using: proxy) }
            .onAppear { scrollPanel(using: proxy) }
    }
    private func scrollPanel(using proxy: ScrollViewProxy) {
        let request = self.scroll.request, target = self.scroll.target
        guard self.model.panelPage == self.page, !target.isEmpty else { return }
        let policy = MimicMotionPolicy(source: self.scroll.source, reduceMotion: self.model.motionSettings.nativeReduceMotion, multiplier: self.model.motionSettings.multiplier, retro: self.model.appearance.selection.isRetro)
        // Reveal the lazy history row before seeking a terminal or analysis inside it.
        DispatchQueue.main.async {
            guard self.model.panelPage == self.page, self.scroll.isActive(request) else { return }
            if let selected = self.model.selectedTaskID, target.hasPrefix("terminal.") || target.hasPrefix("analysis.") {
                proxy.scrollTo("task." + selected.uuidString, anchor: .top)
            }
            DispatchQueue.main.async {
                guard self.model.panelPage == self.page, self.scroll.isActive(request) else { return }
                withAnimation(policy.moves ? policy.animation(.disclosure) : nil) { proxy.scrollTo(target, anchor: .top) }
                if policy.moves {
                    DispatchQueue.main.asyncAfter(deadline: .now() + policy.duration(.disclosure)) { self.scroll.complete(request) }
                } else { self.scroll.complete(request) }
            }
        }
    }
}

func disclosureValue(_ expanded: Bool) -> String { text(expanded ? "panel.expanded" : "panel.collapsed") }

struct ProjectBar: View {
    @ObservedObject var model: TaskCoordinator
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let project = model.project {
                    Button { model.toggleSection(.branches); if model.expandedSection == .branches { model.loadBranches() } } label: {
                        Label(project.branch, systemImage: "arrow.triangle.branch").lineLimit(1).truncationMode(.middle)
                    }.buttonStyle(.plain).mimicFont(.caption).disabled(model.switchingBranch)
                        .accessibilityIdentifier("branch.toggle")
                        .accessibilityLabel(text("branch.choose")).accessibilityValue(project.branch)
                        .layoutPriority(-1)
                    Spacer(minLength: 2)
                    Toggle(text("branch.rebase"), isOn: Binding(
                        get: { model.branchSwitch.rebaseEnabled(path: project.path) },
                        set: { value in do { try model.branchSwitch.setRebase(value, path: project.path) } catch { model.branchError = text("branch.blocked") } }
                    )).toggleStyle(MimicCheckboxStyle()).mimicFont(.caption).fixedSize()
                        .disabled(model.switchingBranch).mimicActionHelp(text("branch.rebase.help"), describing: true)
                        .accessibilityIdentifier("branch.rebase")
                } else { Text(text("project.no.branch")).mimicFont(.caption); Spacer() }
                Button { model.toggleSettings() } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.plain).mimicActionHelp(text("settings"), describing: true).accessibilityIdentifier("settings.toggle")
            }.foregroundStyle(.secondary)
            if let operation = model.branchStatusOperation {
                BranchSwitchStatus(model: model, operation: operation)
            }
        }
    }
}

struct BranchSwitchStatus: View {
    @ObservedObject var model: TaskCoordinator
    let operation: BranchSwitchOperation
    @State private var conflictActionError: String?
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            if operation.phase != .succeeded || operation.worktreeRelease != nil || operation.completedAt.map({ timeline.date.timeIntervalSince($0) < 5 }) == true {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if model.branchSwitch.isExecuting { ProgressView().controlSize(.mini) }
                        Text(text("branch.phase." + operation.phase.rawValue)).lineLimit(2)
                            .mimicHelp(operation.source.path + " → " + operation.target)
                        Spacer(minLength: 0)
                        if let thread = operation.ownerThreadID, let url = URL(string: "codex://threads/" + thread.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!) {
                            Button(text("branch.codex.open")) { NSWorkspace.shared.open(url) }.buttonStyle(.plain)
                        } else if [.awaitingAgent, .rebaseConflict].contains(operation.phase) && ![.reserved, .sent, .unknown].contains(operation.delivery) {
                            Button(text("branch.codex.resolve")) {
                                self.conflictActionError = nil
                                Task {
                                    do { try await model.openBranchConflictChat(operation.id) }
                                    catch let blocker as BranchSwitchBlocker { self.conflictActionError = blocker.message }
                                    catch BranchSwitchError.command(let key) { self.conflictActionError = text(key) }
                                    catch { self.conflictActionError = text("branch.error.review") }
                                }
                            }.buttonStyle(.plain).disabled(model.branchSwitch.isExecuting)
                        }
                        if (operation.phase.holdsCheckout || [.rebaseConflict, .awaitingWorktreeRelease].contains(operation.phase)) && (operation.ownerThreadID == nil || operation.phase == .needsReview) {
                            Button(text(operation.phase == .needsReview ? "branch.review.acknowledge" : "branch.picker.cancel")) {
                                self.conflictActionError = nil
                                Task {
                                    do { _ = try await model.branchSwitch.cancel(operation.id) }
                                    catch let blocker as BranchSwitchBlocker { self.conflictActionError = blocker.message }
                                    catch { self.conflictActionError = text("branch.error.review") }
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                    if operation.phase == .awaitingAgent {
                        Text(text("branch.delivery." + operation.delivery.rawValue)).foregroundStyle(.secondary)
                    }
                    if let conflictActionError { Text(conflictActionError).mimicForeground(.warning).lineLimit(3) }
                    if let error = operation.error { Text(text(error)).mimicForeground(.warning).lineLimit(3).mimicHelp(text(error)) }
                    if let release = operation.worktreeRelease {
                        BranchWorktreeReleaseControls(model: model, operation: operation, release: release)
                    }
                    if operation.stashSHA != nil, let stash = operation.stashName { Text(text("branch.stash.backup") + " " + operation.source.branch).lineLimit(1).truncationMode(.middle).mimicHelp(stash) }
                    if let backup = operation.rebaseBackupRef {
                        Text(text("branch.rebase.backup")).mimicHelp(backup)
                    }
                }.mimicFont(.caption).accessibilityIdentifier("branch.progress")
            }
        }
    }
}

struct BranchPicker: View {
    private var theme = MimicTheme()
    @ObservedObject var model: TaskCoordinator
    var maximumHeight: CGFloat = 368
    @FocusState private var searchFocused: Bool
    @State private var headerHeight: CGFloat = 32
    @State private var documentHeight: CGFloat = 320
    @State private var requestedBranch: String?

    private var branches: [LocalBranch] {
        let matching = self.model.localBranches.filter { self.model.branchSearch.isEmpty || $0.displayName.localizedCaseInsensitiveContains(self.model.branchSearch) }
        return matching.filter { !$0.isRemote && $0.name == self.model.project?.branch } + matching.filter { $0.isRemote || $0.name != self.model.project?.branch }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MimicMetrics.medium) {
            HStack(spacing: MimicMetrics.medium) {
                Text(text("branch.picker.title")).mimicFont(.heading).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                MimicChromeIconButton(symbol: "xmark", label: text("panel.chrome.close"), identifier: "branch.close") { model.expandedSection = nil }
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { headerHeight = $0 }
            // Search, rows and Rebase share the window's one scroll document.
            ScrollView {
                pickerDocument
                    .padding(.trailing, theme.retro ? 17 : 0)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { documentHeight = $0 }
            }
            .scrollIndicators(theme.retro ? .hidden : .automatic)
            .frame(height: min(documentHeight, max(1, maximumHeight - headerHeight - MimicMetrics.medium)))
            .mimicRetroScrollbars()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("branch.viewport")
        }
        .task { searchFocused = !model.switchingBranch }
        .onExitCommand { model.expandedSection = nil }
    }

    private var pickerDocument: some View {
        VStack(alignment: .leading, spacing: MimicMetrics.medium) {
            TextField(text("branch.search"), text: $model.branchSearch)
                .mimicRoundedInput().mimicFont(.body).mimicImmediate()
                .focused($searchFocused).disabled(model.switchingBranch).accessibilityIdentifier("branch.search")
            if let project = model.project {
                Text(String(format: text("branch.picker.current"), project.branch))
                    .mimicFont(.caption).mimicForeground(.muted)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("branch.current")
            }
            Group {
                if let blocker = model.branchSwitchBlocker, !model.loadingBranches {
                    Text(blocker.message).mimicFont(.caption).mimicForeground(.warning).accessibilityIdentifier("branch.blocker")
                }
                if model.loadingBranches {
                    Label(text("branch.picker.loading"), systemImage: "clock").mimicFont(.caption)
                } else {
                    if !branches.isEmpty {
                        branchList
                    } else if !model.loadingOriginBranches && !model.originBranchesUnavailable && model.branchSelectionError == nil {
                        Text(text("branch.picker.empty")).mimicFont(.caption).mimicForeground(.muted)
                            .accessibilityIdentifier("branch.empty")
                    }
                    if model.loadingOriginBranches {
                        Label(text("branch.picker.loadingOrigin"), systemImage: "clock").mimicFont(.caption)
                    } else if model.originBranchesUnavailable {
                        Text(text("branch.picker.originUnavailable")).mimicFont(.caption).mimicForeground(.warning)
                        Button(text("branch.picker.retry")) { model.loadBranches() }.accessibilityIdentifier("branch.origin.retry")
                    }
                }
                if let error = model.branchSelectionError, !model.loadingBranches {
                    Text(error).mimicFont(.caption).mimicForeground(.warning).accessibilityIdentifier("branch.error")
                    Button(text("branch.picker.retry")) {
                        if let requestedBranch, model.canSwitchBranch { select(requestedBranch) }
                        else { model.loadBranches() }
                    }.accessibilityIdentifier("branch.retry")
                }
            }
            if let project = model.project {
                theme.color(.line).frame(height: 1).accessibilityHidden(true)
                Toggle(text("branch.rebase"), isOn: Binding(
                    get: { model.branchSwitch.rebaseEnabled(path: project.path) },
                    set: { value in do { try model.branchSwitch.setRebase(value, path: project.path) } catch { model.branchError = text("branch.blocked") } }
                )).toggleStyle(MimicCheckboxStyle()).mimicFont(.body).disabled(model.switchingBranch)
                    .mimicActionHelp(text("branch.rebase.help"), describing: true).accessibilityIdentifier("branch.rebase")
                Text(text("branch.rebase.help")).mimicFont(.caption).mimicForeground(.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 1)
    }

    private func select(_ name: String) {
        requestedBranch = name
        model.switchBranch(name)
    }

    private var branchList: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(branches) { branch in
                let current = !branch.isRemote && branch.name == model.project?.branch
                Button { select(branch.id) } label: {
                    BranchSelectionLabel(branch: branch, current: current)
                }.buttonStyle(BranchSelectionButtonStyle(current: current))
                    .focusEffectDisabled()
                    .disabled(!model.canSwitchBranch && !current)
                    .mimicActionHelp(self.model.canSwitchBranch ? branch.displayName : self.model.branchSwitchBlocker?.message ?? branch.displayName, describing: true)
                    .accessibilityLabel(branch.displayName)
                    .accessibilityIdentifier("branch.select." + branch.id)
                    .accessibilityAddTraits(current ? .isSelected : [])
            }
        }
    }
}

struct BranchSelectionLabel: View {
    let branch: LocalBranch
    let current: Bool
    @Environment(\.mimicTextScale) private var textScale
    private var theme = MimicTheme()

    var body: some View {
        HStack {
            Circle().fill(theme.color(branch.isRemote ? .branchOrigin : .branchLocal))
                .frame(width: 6, height: 6).accessibilityHidden(true)
            Text(branch.name).mimicRetrofittedFont(.system(size: MimicTheme.metric(.body) * textScale, design: .monospaced))
                .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
            Text(branch.isRemote ? "origin" : "local").mimicFont(.caption).foregroundStyle(.secondary).fixedSize()
            Image(systemName: "checkmark").frame(width: 14)
                .opacity(current ? 1 : 0).accessibilityHidden(true)
        }.padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}

/// Approved B variant: full-row lavender feedback with a reserved trailing
/// action arrow. Disabled rows retain their geometry and never imply activation.
struct BranchSelectionButtonStyle: ButtonStyle {
    let current: Bool
    var keyboardHighlighted = false
    private var theme = MimicTheme()
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let keyboardFocus = focused || keyboardHighlighted
        let highlighted = enabled && (hovered || keyboardFocus || configuration.isPressed)
        configuration.label.padding(.horizontal, 10)
            .foregroundStyle(theme.retro && highlighted ? theme.color(.onAccent) : theme.color(.ink))
            .opacity(enabled ? 1 : 0.45)
            .background(highlighted ? theme.color(theme.retro ? .accent : .accentSoft) : .clear,
                        in: RoundedRectangle(cornerRadius: theme.retro ? 0 : 8))
            .overlay(alignment: .trailing) {
                if !current {
                    Image(systemName: "arrow.right").foregroundStyle(theme.color(theme.retro ? .onAccent : .accent))
                        .frame(width: 14).padding(.trailing, 10).opacity(highlighted ? 1 : 0)
                        .accessibilityHidden(true).allowsHitTesting(false)
                }
            }
            .mimicFocusOutline(enabled && keyboardFocus, cornerRadius: 8, inverted: theme.retro)
            .contentShape(Rectangle()).onHover { hovered = $0 }
    }
}

struct HomePage: View {
    @ObservedObject var model: TaskCoordinator
    var body: some View { PanelGrid(model: model, layout: model.panelLayout) }
}

struct ToolRow: View {
    @ObservedObject
    var model: TaskCoordinator
    let action: MimicAction
    private var expanded: Bool { self.model.expandedSection == .tool(self.action) }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { self.model.toggleSection(.tool(self.action)) } label: {
                HStack(spacing: MimicMetrics.medium) {
                    Image(systemName: ActionPresentation.symbol(self.action)).foregroundStyle(.secondary).frame(width: 20)
                    Text(text("tool.name." + self.action.rawValue)).font(.system(size: 12, weight: .medium))
                    Spacer()
                    if let missing = model.readiness[action], !missing.isEmpty { Image(systemName: "exclamationmark.circle").mimicForeground(.warning).mimicHelp(missing.joined(separator: ", ")) }
                    Image(systemName: self.expanded ? "chevron.down" : "chevron.right").font(.system(size: 9)).foregroundStyle(.tertiary)
                }.contentShape(Rectangle())
            }.buttonStyle(RowButtonStyle(contentInsets: EdgeInsets(top: MimicMetrics.medium, leading: MimicMetrics.medium, bottom: MimicMetrics.medium, trailing: MimicMetrics.medium))).accessibilityIdentifier(self.action.rawValue).accessibilityValue(disclosureValue(self.expanded))
            MimicCollapse(expanded: self.expanded, source: self.model.navigationSource) { ToolContent(model: self.model, action: self.action).padding(.bottom, 12) }
        }.id(PanelSection.tool(self.action).scrollID)
    }
}
