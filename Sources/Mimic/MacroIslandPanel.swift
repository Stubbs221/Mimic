//
//  MacroIslandPanel.swift
//  Mimic
//
//  Created by Василий Маслов on 02.12.2026.
import AppKit
import SwiftUI
import MimicCore

struct MacroIslandActivity: Identifiable, Equatable {
    let preview: MacroPreviewModel
    let run: MacroPreviewModel.Run?
    let history: MacroPreviewModel.HistoryItem?
    let id: UUID
    let macroID: String
    let phase: MacroPreviewModel.Phase

    init?(preview: MacroPreviewModel, run: MacroPreviewModel.Run?, history: MacroPreviewModel.HistoryItem?) {
        guard let id = run?.id ?? history?.id, let macroID = run?.macroID ?? history?.macroID,
              let phase = run?.phase ?? history?.phase else { return nil }
        self.preview = preview
        self.run = run
        self.history = history
        self.id = id
        self.macroID = macroID
        self.phase = phase
    }

    @MainActor var title: String { run?.title ?? preview.entry(macroID)?.title ?? "Макрос" }
    var branch: String? { run?.branch ?? history?.branch }
    var startedAt: Double? { run?.startedAt ?? history?.startedAt }
    var attempts: [MacroPreviewModel.ProfileActionResult] {
        history?.steps?.flatMap { $0.result?.profileActions ?? [] }
            ?? run?.stepResults?.values.flatMap { $0.profileActions ?? [] } ?? []
    }
    var report: UUID? { attempts.last { $0.diagnosticsArtifacts?.contains(.report) == true }?.id }
    var log: UUID? { phase == .working ? run?.diagnosticsTaskID : attempts.last { $0.diagnosticsArtifacts != nil }?.id }
    var status: String {
        switch phase {
        case .working: run?.actionTitle ?? "В работе"
        case .completed: report == nil ? "Выполнено" : "Отчёт готов"
        case .accepted: "Jenkins принял запуск"
        case .failed: "Ошибка запуска"
        case .cancelled: "Отменено"
        case .interrupted: report == nil ? "Нужно действие" : "Частичный отчёт"
        case .conflict: "Конфликт rebase"
        case .push: "Подтвердить push"
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.preview === rhs.preview && lhs.run == rhs.run && lhs.history == rhs.history
    }

    /// Keep working runs visible even when a newer checkout is waiting for input.
    static func progress(in activities: [Self]) -> Self? {
        activities.lazy.filter { $0.run != nil && $0.phase.active }.max { lhs, rhs in
            (lhs.phase == .working ? 1 : 0, lhs.startedAt ?? 0, lhs.id.uuidString)
                < (rhs.phase == .working ? 1 : 0, rhs.startedAt ?? 0, rhs.id.uuidString)
        }
    }
}

// MARK: - Anchored popovers

/// Close the AppKit presentation before its moving anchor changes size.
@MainActor
final class MacroIslandPopover: NSObject, NSPopoverDelegate {
    private var popover: NSPopover?
    private var onClose: (() -> Void)?

    var isShown: Bool { popover?.isShown == true }

    @discardableResult
    func show<Content: View>(_ content: Content, at anchor: NSView, onClose: @escaping () -> Void) -> Bool {
        guard popover == nil, anchor.window?.isVisible == true, !anchor.bounds.isEmpty else { return false }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.delegate = self
        let hosting = NSHostingController(rootView: content)
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
        self.popover = popover
        self.onClose = onClose
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        guard self.popover === popover else {
            if popover.isShown { popover.close() }
            return false
        }
        guard popover.isShown else { close(); return false }
        hosting.view.window?.makeKey()
        return popover.isShown
    }

    func close() {
        let current = popover
        popover = nil
        onClose = nil
        current?.delegate = nil
        if let current, current.isShown { current.close() }
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, popover === closed else { return }
        let callback = onClose
        popover = nil
        onClose = nil
        callback?()
    }
}

private struct MacroIslandPopoverAnchor<Content: View>: NSViewRepresentable {
    let popover: MacroIslandPopover
    let content: Content
    let isCurrent: () -> Bool
    let onClose: () -> Void

    final class Coordinator { var didShow = false }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NativeRetroPopupAnchorView { NativeRetroPopupAnchorView() }

    func updateNSView(_ view: NativeRetroPopupAnchorView, context: Context) {
        let coordinator = context.coordinator
        view.attached = { [weak view, weak coordinator] in
            guard let view, let coordinator, !coordinator.didShow, isCurrent() else { return }
            coordinator.didShow = popover.show(content, at: view, onClose: onClose)
        }
        view.attached?()
    }

    static func dismantleNSView(_ view: NativeRetroPopupAnchorView, coordinator: Coordinator) {
        view.attached = nil
    }
}

// MARK: - Launch branch picker

private struct MacroIslandBranchPicker: View {
    let source: ProjectContext
    let service: any GitBranchService
    let close: () -> Void
    let launch: (LocalBranch) -> String?
    @State private var branches: [LocalBranch] = []
    @State private var query = ""
    @State private var highlightedBranch: String?
    @State private var loading = true
    @State private var loadingOrigin = false
    @State private var listError: String?
    @State private var launchError: String?
    @State private var retry = 0
    @State private var rowsHeight: CGFloat = 240
    @FocusState private var searchFocused: Bool

    private var matches: [LocalBranch] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return branches.filter { term.isEmpty || $0.displayName.localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        let results = matches
        VStack(alignment: .leading, spacing: MimicMetrics.medium) {
            TextField(text("branch.search"), text: $query)
                .mimicRoundedInput().mimicFont(.body)
                .focused($searchFocused)
                .accessibilityLabel(text("macro.island.branch.choose"))
                .accessibilityIdentifier("macro.island.branch.search")
                .onKeyPress(.downArrow) { moveHighlight(by: 1) }
                .onKeyPress(.upArrow) { moveHighlight(by: -1) }
                .onSubmit { submitSearch() }
                .onChange(of: query) { highlightedBranch = nil; launchError = nil }
            if !results.isEmpty { suggestions(results) }
            if loading || loadingOrigin {
                Label(text(loading ? "branch.picker.loading" : "branch.picker.loadingOrigin"), systemImage: "clock")
                    .mimicFont(.caption).mimicForeground(.muted)
            } else if results.isEmpty && listError == nil {
                Text(text("branch.picker.empty")).mimicFont(.caption).mimicForeground(.muted)
            }
            if let listError {
                Text(listError).mimicFont(.caption).mimicForeground(.warning)
                Button(text("branch.picker.retry")) { retry += 1 }.buttonStyle(MimicAuxiliaryButtonStyle())
            }
            if let launchError { Text(launchError).mimicFont(.caption).mimicForeground(.warning) }
        }
        .padding(12).frame(width: 340, alignment: .leading)
        .mimicImmediate()
        .onExitCommand(perform: close)
        .task(id: retry) {
            searchFocused = true
            await loadBranches()
        }
    }

    private func suggestions(_ results: [LocalBranch]) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(results) { branch in
                        let current = branch.name == source.branch && !branch.isRemote
                        Button { launchError = launch(branch) } label: {
                            BranchSelectionLabel(branch: branch, current: current)
                        }
                        .buttonStyle(BranchSelectionButtonStyle(current: current, keyboardHighlighted: highlightedBranch == branch.id))
                        .focusEffectDisabled()
                        .mimicActionHelp(branch.displayName, describing: true)
                        .accessibilityLabel(branch.displayName)
                        .accessibilityHint(text("macro.island.branch.choose"))
                        .accessibilityIdentifier("macro.island.branch.select." + branch.id)
                        .accessibilityAddTraits(highlightedBranch == branch.id ? .isSelected : [])
                        .id(branch.id)
                    }
                }
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { rowsHeight = $0 }
            }
            .frame(height: max(1, min(rowsHeight, 240)))
            .onChange(of: highlightedBranch) { if let highlightedBranch { scroll.scrollTo(highlightedBranch, anchor: .center) } }
            .onChange(of: query) { if let first = matches.first { scroll.scrollTo(first.id, anchor: .top) } }
        }
    }

    private func moveHighlight(by offset: Int) -> KeyPress.Result {
        let results = matches
        guard !results.isEmpty else { return .ignored }
        let index = results.firstIndex { $0.id == highlightedBranch } ?? (offset > 0 ? -1 : results.count)
        highlightedBranch = results[max(0, min(index + offset, results.count - 1))].id
        return .handled
    }

    private func submitSearch() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let match = matches.first { $0.id == highlightedBranch }
            ?? matches.first { $0.name == term || $0.displayName == term }
        if let match { launchError = launch(match) }
    }

    private func loadBranches() async {
        loading = true
        listError = nil
        let cached: [LocalBranch]
        do {
            cached = try await service.branches(source)
            guard !Task.isCancelled else { return }
            showBranches(LocalBranch.merging(cached, with: cached.filter(\.isRemote)))
            loading = false
            loadingOrigin = true
        } catch {
            guard !Task.isCancelled else { return }
            loading = false
            listError = text("branch.blocker.unavailable")
            return
        }
        do {
            let origin = try await service.originBranches(source)
            guard !Task.isCancelled else { return }
            showBranches(LocalBranch.merging(cached, with: origin))
        } catch {
            guard !Task.isCancelled else { return }
            listError = text("branch.picker.originUnavailable")
        }
        loadingOrigin = false
    }

    private func showBranches(_ choices: [LocalBranch]) {
        let available = choices.filter { $0.name != "develop" }
        let current = available.first { !$0.isRemote && $0.name == source.branch }
        branches = current.map { primary in [primary] + available.filter { $0.id != primary.id } } ?? available
        if !branches.contains(where: { $0.id == highlightedBranch }) { highlightedBranch = nil }
    }
}

// MARK: - Macro progress

struct MacroIslandProgress {
    let roles: [PanelColorRole]
    let description: String

    init(run: MacroPreviewModel.Run) {
        let current: PanelColorRole
        let status: String
        switch run.phase {
        case .working: (current, status) = (.accent, run.actionTitle)
        case .interrupted: (current, status) = (.warning, run.buildIssue?.short ?? run.failure ?? run.stageHelp)
        case .conflict, .push: (current, status) = (.warning, run.stageHelp)
        case .completed, .accepted: (current, status) = (.success, run.message)
        case .failed: (current, status) = (.error, run.message)
        case .cancelled: (current, status) = (.muted, run.message)
        }
        let completed = run.completedStages
        if run.nodes.isEmpty {
            roles = [current]
            description = status
        } else {
            roles = run.nodes.indices.map { index in
                if index < completed { return .success }
                return index == run.step ? current : .line
            }
            description = "\(status)\nЗавершено \(completed) из \(run.nodes.count)"
        }
    }

    init(message: String) {
        roles = [.warning]
        description = message
    }

    func spacing(width: CGFloat) -> CGFloat {
        min(2, width / (2 * CGFloat(roles.count)))
    }
}

private struct MacroIslandProgressStrip: View {
    let title: String
    let progress: MacroIslandProgress
    let width: CGFloat
    var open: (() -> Void)?
    private var theme = MimicTheme()

    var body: some View {
        Group {
            if let open {
                Button(action: open) { segments }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Ход макроса «\(title)»")
            } else {
                segments.accessibilityLabel(title)
            }
        }
        .mimicHelp("\(title)\n\(progress.description)", describing: false)
        .accessibilityValue(progress.description)
        .accessibilityIdentifier("macro.island.progress")
    }

    private var segments: some View {
        HStack(spacing: progress.spacing(width: width)) {
            ForEach(progress.roles.indices, id: \.self) { index in
                Capsule()
                    .fill(theme.color(progress.roles[index]))
                    .overlay { Capsule().strokeBorder(.black.opacity(0.72), lineWidth: 0.5) }
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(width: width, height: MacroIslandLayout.progressHeight)
        .contentShape(Rectangle())
    }
}

// MARK: - Island geometry

private enum MacroIslandLayout {
    static let lip = NSSize(width: 156, height: 6)
    static let body = NSSize(width: 332, height: 64)
    static let expandedRadius: CGFloat = 10
    static let lipRadius: CGFloat = 4
    static let neckShoulderRadius: CGFloat = 5
    // Keep the painted edge outside the camera housing across backing-pixel rounding.
    static let notchSideCoverage: CGFloat = 1
    static let seamOverlap: CGFloat = 2
    static let progressHeight: CGFloat = 4
    static let progressTop: CGFloat = 1
    static let progressInset: CGFloat = 6
    static let progressNeckHeight = progressTop + progressHeight + progressInset

    static func neckHeight(width: CGFloat, height: CGFloat, showsProgress: Bool) -> CGFloat {
        showsProgress && width > 2 * progressInset && height >= progressNeckHeight ? progressNeckHeight : 0
    }

    /// Each side needs room for both the inward and outward turn. Equal-width sections share a straight edge.
    static func shoulderRadius(width: CGFloat, neckWidth: CGFloat, reveal: CGFloat, limit: CGFloat = expandedRadius) -> CGFloat {
        min(limit * reveal, max(0, (width - neckWidth) / 4))
    }

    static func progress(height: CGFloat, expandedHeight: CGFloat, collapsedHeight: CGFloat = lip.height) -> CGFloat {
        let travel = expandedHeight - collapsedHeight
        guard travel > 0 else { return 0 }
        return min(1, max(0, (height - collapsedHeight) / travel))
    }
}

/// Concave corners join the fixed-width neck to the expanding body below it.
private struct MacroIslandNeckShoulders: Shape {
    func path(in rect: CGRect) -> Path {
        let depth = rect.height
        var path = Path()
        path.move(to: CGPoint(x: 0, y: depth))
        path.addQuadCurve(to: CGPoint(x: depth, y: 0), control: CGPoint(x: depth, y: depth))
        path.addLine(to: CGPoint(x: depth, y: depth))
        path.closeSubpath()
        path.move(to: CGPoint(x: rect.width, y: depth))
        path.addQuadCurve(to: CGPoint(x: rect.width - depth, y: 0), control: CGPoint(x: rect.width - depth, y: depth))
        path.addLine(to: CGPoint(x: rect.width - depth, y: depth))
        path.closeSubpath()
        return path
    }
}

struct MacroIslandCarouselLayout {
    enum Edge: Int { case leading = -1, trailing = 1 }

    static let edge: CGFloat = 44
    static let spacing: CGFloat = 8
    static let pitch = edge + spacing

    static func rowWidth(count: Int) -> CGFloat { max(0, CGFloat(count) * pitch - spacing) }

    static func inset(bodyHeight: CGFloat) -> CGFloat { max(0, (bodyHeight - edge) / 2) }

    let viewportWidth: CGFloat
    let inset: CGFloat
    let fadeWidth: CGFloat
    let maxOffset: CGFloat
    let rowOrigin: CGFloat

    init(panelSize: NSSize, count: Int) {
        viewportWidth = panelSize.width
        inset = Self.inset(bodyHeight: panelSize.height)
        fadeWidth = min(Self.edge, viewportWidth / 4)
        let rowWidth = Self.rowWidth(count: count)
        maxOffset = max(0, rowWidth + 2 * inset - viewportWidth)
        rowOrigin = max(inset, (viewportWidth - rowWidth) / 2)
    }

    func clamped(_ offset: CGFloat) -> CGFloat { min(maxOffset, max(0, offset)) }

    func fadeOpacity(_ edge: Edge, at offset: CGFloat) -> Double {
        let remaining = edge == .leading ? offset : maxOffset - offset
        return min(1, max(0, remaining / max(1, inset)))
    }

    func hoverEdge(at x: CGFloat, offset: CGFloat) -> Edge? {
        guard (0..<viewportWidth).contains(x) else { return nil }
        if x < fadeWidth, fadeOpacity(.leading, at: offset) > 0 { return .leading }
        if x >= viewportWidth - fadeWidth, fadeOpacity(.trailing, at: offset) > 0 { return .trailing }
        return nil
    }

    func offset(revealing index: Int, from current: CGFloat) -> CGFloat {
        let tileStart = rowOrigin + CGFloat(index) * Self.pitch
        let tileEnd = tileStart + Self.edge
        let margin = max(inset, fadeWidth)
        return clamped(min(tileStart - margin, max(current, tileEnd + margin - viewportWidth)))
    }
}

/// Screen coordinates for the part of the display available below the menu bar or camera housing.
struct MacroIslandDisplay {
    let visible: NSRect
    let notch: NSRect?

    @MainActor static func current() -> Self? {
        guard let screen = NSScreen.screens.first(where: { $0.auxiliaryTopLeftArea != nil && $0.auxiliaryTopRightArea != nil })
            ?? NSScreen.main ?? NSScreen.screens.first else { return nil }
        var visible = screen.visibleFrame
        guard let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
              right.minX > left.maxX, screen.safeAreaInsets.top > 0 else { return Self(visible: visible, notch: nil) }

        let hardwareBottom = screen.frame.maxY - screen.safeAreaInsets.top
        let cameraBounds = NSRect(x: left.maxX, y: hardwareBottom, width: right.minX - left.maxX, height: screen.safeAreaInsets.top)
        let notch = screen.backingAlignedRect(cameraBounds, options: [.alignMinXOutward, .alignMaxXOutward,
                                                                      .alignMinYNearest, .alignMaxYNearest])
        visible.size.height = max(0, notch.minY - visible.minY)
        return Self(visible: visible, notch: notch)
    }
}

/// Owns the window, its pointer interaction, and the current launch context.
@MainActor final class MacroIslandPanel: ObservableObject {
    static let windowTitle = "Панель макросов"
    private static let preference = "macro.island.enabled"

    enum Detail {
        case review(MacroPreviewModel, MacroPreviewModel.Entry, ProjectContext)
        case catalog(MacroPreviewModel, ProjectContext?)
        case activity(MacroIslandActivity)
        case branches(MacroPreviewModel.Entry, ProjectContext)

        enum Target: Equatable {
            case review(String), catalog, activity(UUID), branches(String)
        }

        var target: Target {
            switch self {
            case let .review(_, entry, _): .review(entry.id)
            case .catalog: .catalog
            case let .activity(activity): .activity(activity.id)
            case let .branches(entry, _): .branches(entry.id)
            }
        }
    }

    struct DetailPresentation {
        let id = UUID()
        let value: Detail
    }

    private let model: TaskCoordinator
    private let defaults: UserDefaults
    private let display: @MainActor () -> MacroIslandDisplay?
    private let pointerLocation: () -> NSPoint
    let window: NSPanel
    let detailPopover = MacroIslandPopover()
    private let notchWindow: MacroIslandNotchWindow
    private let notchView = MacroIslandNotchView()
    private let motion: MimicWindowMotion
    private var notch: NSRect?
    private var collapsedFrame = NSRect.zero
    private var ignoreHoverUntilExit = false
    private var exitTask: Task<Void, Never>?
    private var feedbackTask: Task<Void, Never>?
    private var spaceObserver: NSObjectProtocol?
    @Published private(set) var expanded = false
    @Published private(set) var detail: DetailPresentation?
    @Published private(set) var heldOpen = false
    @Published private(set) var expandedSize = MacroIslandLayout.body
    @Published private(set) var lipWidth = MacroIslandLayout.lip.width
    @Published private(set) var hasNotch = false
    @Published private(set) var progressNeckHeight: CGFloat = 0
    @Published private(set) var source: ProjectContext?
    @Published private(set) var preview: MacroPreviewModel?
    @Published private(set) var pins: [String] = []
    @Published private(set) var entries: [MacroPreviewModel.Entry] = []
    @Published private(set) var activity: [MacroIslandActivity] = []
    @Published private(set) var keyboardFocus = 0
    @Published private(set) var keyboardNavigation = false
    @Published private var feedback: ProgressPresentation?

    var enabled: Bool { defaults.bool(forKey: Self.preference) }
    var progressActivity: MacroIslandActivity? { MacroIslandActivity.progress(in: activity) }
    var branchService: any GitBranchService { model.branchService }

    struct ProgressPresentation {
        let title: String
        let progress: MacroIslandProgress
        var activity: MacroIslandActivity?
    }

    var progressPresentation: ProgressPresentation? {
        if let activity = progressActivity, let run = activity.run {
            return .init(title: activity.title, progress: .init(run: run), activity: activity)
        }
        return feedback
    }

    init(model: TaskCoordinator, defaults: UserDefaults = .standard,
         display: @escaping @MainActor () -> MacroIslandDisplay? = MacroIslandDisplay.current,
         pointerLocation: @escaping () -> NSPoint = { NSEvent.mouseLocation }) {
        let window = MacroIslandWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: false)
        self.model = model
        self.defaults = defaults
        self.display = display
        self.pointerLocation = pointerLocation
        self.window = window
        self.notchWindow = MacroIslandNotchWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                                   backing: .buffered, defer: false)
        self.motion = MimicWindowMotion(window: window, settings: model.motionSettings)
        window.title = Self.windowTitle
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.hidesOnDeactivate = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications]
        // The join overlaps the camera housing and the body without taking clicks from the menu bar.
        notchWindow.isOpaque = false
        notchWindow.backgroundColor = .clear
        notchWindow.hasShadow = false
        notchWindow.hidesOnDeactivate = false
        notchWindow.ignoresMouseEvents = true
        notchWindow.isExcludedFromWindowsMenu = true
        notchWindow.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        notchWindow.collectionBehavior = window.collectionBehavior
        notchWindow.contentView = notchView
        motion.frameChanged = { [weak self] frame in self?.placeNotchJoin(for: frame) }
        window.dismissFromKeyboard = { [weak self] in
            guard let self, detail == nil, expanded else { return false }
            collapse(source: .keyboard)
            return true
        }
        window.inputChanged = { [weak self] keyboard in
            if let self, keyboardNavigation != keyboard { keyboardNavigation = keyboard }
        }
        let host = MacroIslandHostingView(rootView: MimicWindowRoot(presentation: motion.presentation,
                                                                    settings: model.motionSettings) {
            MacroIslandContent(panel: self)
        })
        host.sizingOptions = []
        host.hoverChanged = { [weak self] inside in self?.hoverChanged(inside) }
        window.contentView = host
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                                         object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.place() }
        }
    }

    func toggle() {
        defaults.set(!enabled, forKey: Self.preference)
        update()
    }

    func revealFromKeyboard() {
        defaults.set(true, forKey: Self.preference)
        heldOpen = true
        update()
        setExpanded(true, source: .keyboard)
        window.makeKeyAndOrderFront(nil)
        keyboardNavigation = true
        keyboardFocus &+= 1
    }

    func update() {
        guard enabled else {
            if motion.desiredVisible {
                dismissDetail()
                exitTask?.cancel()
                clearFeedback()
                heldOpen = false
                ignoreHoverUntilExit = false
                keyboardFocus = 0
                keyboardNavigation = false
                expanded = false
                motion.setVisible(false, source: .keyboard)
                notchWindow.orderOut(nil)
            }
            return
        }
        let current = model.project
        let launcher = model.macroPilotPreview(for: current)
        if source != current { source = current }
        if preview !== launcher { preview = launcher }
        let ids = launcher?.state.pins.ids ?? []
        let pinsChanged = pins != ids
        if pinsChanged { pins = ids }
        let currentEntries = launcher?.state.entries ?? []
        if entries != currentEntries { entries = currentEntries }
        let runs = model.macroIslandActivity(current: launcher)
        let hadProgress = progressPresentation != nil
        if let detail, case let .activity(activity) = detail.value, activity.phase.active,
           let run = activity.preview.state.run, run.id == activity.id, run.phase == .cancelled {
            dismissDetail(detail.id)
        }
        if activity != runs {
            let finished = runs.first { item in
                !item.phase.active && activity.contains { $0.id == item.id && $0.phase.active }
            }
            activity = runs
            if let finished, let run = finished.run {
                if run.phase == .cancelled { clearFeedback() }
                else { retainFeedback(.init(title: finished.title, progress: .init(run: run), activity: finished)) }
            }
        }
        if !motion.desiredVisible {
            place(source: .keyboard)
            motion.setVisible(true, source: .keyboard)
            placeNotchJoin(for: window.frame)
        } else if hadProgress != (progressPresentation != nil) {
            // Change the neck and window together when the run starts or ends.
            place(source: .automatic, immediate: true)
        } else if pinsChanged {
            place(source: .automatic)
        }
    }

    // MARK: - Launch feedback

    func launchPin(_ entry: MacroPreviewModel.Entry) {
        guard let preview, let source, preview.state.run?.macroID != entry.id || preview.state.run?.phase.active != true else { return }
        if let message = preview.launchFromIsland(entry, source: source) {
            let hadProgress = progressPresentation != nil
            retainFeedback(.init(title: entry.title, progress: .init(message: message)))
            if !hadProgress { place(source: .automatic, immediate: true) }
        } else {
            clearFeedback()
            update()
        }
    }

    func launchPin(_ entry: MacroPreviewModel.Entry, on branch: LocalBranch, source: ProjectContext) -> String? {
        guard let preview, self.source == source, model.project == source else { return MacroBootstrapFailure.checkout.errorDescription }
        if let message = preview.launchFromIsland(entry, source: source, branch: branch) { return message }
        clearFeedback()
        update()
        return nil
    }

    /// Leave the outcome readable after a fast run and keep live progress ahead of prior feedback.
    private func retainFeedback(_ presentation: ProgressPresentation) {
        feedbackTask?.cancel()
        feedback = presentation
        feedbackTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            guard let self else { return }
            feedback = nil
            if progressActivity == nil { place(source: .automatic, immediate: true) }
        }
    }

    private func clearFeedback() {
        feedbackTask?.cancel()
        feedbackTask = nil
        feedback = nil
    }

    // MARK: - Pointer and window placement

    /// Read the screen cursor so the carousel can react even when this panel has no keyboard focus.
    func carouselPointer() -> NSPoint? {
        let frame = bodyFrame(for: window.frame)
        guard expanded, window.isVisible, frame.height >= (expandedSize.height + MacroIslandCarouselLayout.edge) / 2 else { return nil }
        let point = pointerLocation()
        guard frame.contains(point) else { return nil }
        return NSPoint(x: point.x - frame.midX + expandedSize.width / 2, y: frame.maxY - point.y)
    }

    func hoverChanged(_ value: Bool) {
        guard enabled else { return }
        if value {
            guard !ignoreHoverUntilExit else { return }
            exitTask?.cancel()
            setExpanded(true, source: .pointer)
        } else {
            if !isHoverTrigger(pointerLocation()) { ignoreHoverUntilExit = false }
            watchHoverExit()
        }
    }

    private func isHoverTrigger(_ point: NSPoint) -> Bool {
        collapsedFrame.contains(point) || isOverNotch(point)
    }

    private func isOverNotch(_ point: NSPoint) -> Bool {
        guard let notch else { return false }
        let coverage = MacroIslandLayout.notchSideCoverage
        return point.x >= notch.minX - coverage && point.x <= notch.maxX + coverage
            && point.y >= min(notch.minY, window.frame.maxY) && point.y <= notch.maxY
    }

    private func watchHoverExit() {
        exitTask?.cancel()
        // The notch overlay passes events through, so leaving it sideways has no native exit event.
        exitTask = Task { [weak self] in
            while !Task.isCancelled {
                // The delay also absorbs synthetic tracking events while the panel is resizing.
                do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
                guard let self, enabled, window.isVisible else { return }
                let point = pointerLocation()
                if window.frame.contains(point) { return }
                if isOverNotch(point) { continue }
                ignoreHoverUntilExit = false
                if !heldOpen, detail == nil { setExpanded(false, source: .pointer) }
                return
            }
        }
    }

    func activateHeader() {
        if heldOpen {
            dismissDetail()
            collapse(source: .current)
        } else {
            heldOpen = true
            setExpanded(true, source: .current)
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// Repeated clicks share the current request. A new request gets a fresh native anchor even before SwiftUI renders.
    @discardableResult
    func presentDetail(_ value: Detail) -> UUID {
        if let detail, detail.value.target == value.target { return detail.id }
        detailPopover.close()
        let presentation = DetailPresentation(value: value)
        detail = presentation
        return presentation.id
    }

    func dismissDetail(_ id: UUID? = nil) {
        guard let detail, id == nil || detail.id == id else { return }
        self.detail = nil
        detailPopover.close()
        guard expanded, !heldOpen else { return }
        let point = pointerLocation()
        if window.frame.contains(point) { return }
        if isOverNotch(point) {
            watchHoverExit()
        } else {
            setExpanded(false, source: .current)
        }
    }

    private func collapse(source: MimicMotionSource) {
        guard detail == nil else { return }
        heldOpen = false
        keyboardFocus = 0
        let point = pointerLocation()
        ignoreHoverUntilExit = isHoverTrigger(point)
        setExpanded(false, source: source)
        window.resignKey()
        if isOverNotch(point) { watchHoverExit() }
    }

    private func setExpanded(_ value: Bool, source: MimicMotionSource) {
        guard expanded != value else { return }
        expanded = value
        if !value { NativeRetroHelpCoordinator.shared.hide() }
        place(source: source)
    }

    func place(source: MimicMotionSource = .keyboard, immediate: Bool = false) {
        guard enabled, let screen = display() else { return }
        let visible = screen.visible
        notch = screen.notch
        let center = notch?.midX ?? visible.midX
        let showsProgress = progressPresentation != nil
        let collapsed = Self.frame(visible: visible, center: center, top: visible.maxY, expanded: false,
                                   notchWidth: notch?.width, showsProgress: showsProgress)
        let opened = Self.frame(visible: visible, center: center, top: visible.maxY, expanded: true,
                                 notchWidth: notch?.width, showsProgress: showsProgress, pinCount: pins.count)
        let neck = MacroIslandLayout.neckHeight(width: collapsed.width, height: collapsed.height, showsProgress: showsProgress)
        let openedBodySize = NSSize(width: opened.width, height: opened.height - neck)
        collapsedFrame = collapsed
        if expandedSize != openedBodySize { expandedSize = openedBodySize }
        if lipWidth != collapsed.width { lipWidth = collapsed.width }
        if hasNotch != (notch != nil) { hasNotch = notch != nil }
        if progressNeckHeight != neck { progressNeckHeight = neck }
        motion.setFrame(expanded ? opened : collapsed, source: source, immediate: immediate,
                        easeOutDuration: expanded ? 0.180 : 0.125)
        placeNotchJoin(for: window.frame)
    }

    static func frame(visible: NSRect, center: CGFloat, top: CGFloat, expanded: Bool, notchWidth: CGFloat? = nil,
                      showsProgress: Bool = false, pinCount: Int = 0) -> NSRect {
        let lip = MacroIslandLayout.lip
        let body = MacroIslandLayout.body
        let lipWidth = notchWidth.map { $0 + 2 * MacroIslandLayout.notchSideCoverage } ?? lip.width
        let rowWidth = MacroIslandCarouselLayout.rowWidth(count: max(1, pinCount))
        let fittedWidth = rowWidth + 2 * MacroIslandCarouselLayout.inset(bodyHeight: body.height)
        let expandedWidth = max(lipWidth, min(body.width, fittedWidth))
        let width = min(expanded ? expandedWidth : lipWidth, visible.width)
        let anchor = max(visible.minY, min(top, visible.maxY))
        let availableHeight = anchor - visible.minY
        let neck = MacroIslandLayout.neckHeight(width: min(lipWidth, visible.width), height: availableHeight, showsProgress: showsProgress)
        let height = min(expanded ? body.height + neck : max(lip.height, neck), availableHeight)
        return NSRect(x: min(max(center - width / 2, visible.minX), visible.maxX - width),
                      y: anchor - height, width: width, height: height)
    }

    /// Paint the full camera band so the silhouette has no exposed starting edge halfway down the cutout.
    static func notchJoin(notch: NSRect, body: NSRect, expandedHeight: CGFloat,
                          seamOverlap: CGFloat = MacroIslandLayout.seamOverlap) -> (frame: NSRect, radius: CGFloat, bodyTopInset: CGFloat) {
        let progress = MacroIslandLayout.progress(height: body.height, expandedHeight: expandedHeight)
        let neck = notch.insetBy(dx: -MacroIslandLayout.notchSideCoverage, dy: 0)
        let sideRoom = min(neck.minX - body.minX, body.maxX - neck.maxX)
        let top = notch.maxY
        let shoulder = MacroIslandLayout.shoulderRadius(width: neck.width + 2 * sideRoom, neckWidth: neck.width, reveal: progress)
        let radius = min(shoulder, max(0, top - body.maxY))
        let bottom = min(notch.minY, body.maxY) - seamOverlap
        let width = min(neck.width, body.width) + 2 * radius
        let frame = NSRect(x: neck.midX - width / 2, y: bottom, width: width, height: top - bottom)
        return (frame: frame, radius: radius, bodyTopInset: top - body.maxY)
    }

    private func bodyFrame(for frame: NSRect) -> NSRect {
        NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: max(0, frame.height - progressNeckHeight))
    }

    private func placeNotchJoin(for frame: NSRect) {
        guard motion.desiredVisible, let notch, abs(frame.maxY - notch.minY) < 12,
              abs(frame.midX - notch.midX) < notch.width / 2 else {
            if notchWindow.isVisible { notchWindow.orderOut(nil) }
            return
        }
        // The progress neck and its shoulders are drawn below the hardware band.
        let width = min(lipWidth, frame.width)
        let cameraBand = progressNeckHeight > 0
            ? NSRect(x: frame.midX - width / 2, y: frame.maxY - MacroIslandLayout.lip.height,
                     width: width, height: MacroIslandLayout.lip.height)
            : frame
        let overlap = progressNeckHeight > 0 ? MacroIslandLayout.progressTop : MacroIslandLayout.seamOverlap
        let join = Self.notchJoin(notch: notch, body: cameraBand, expandedHeight: expandedSize.height, seamOverlap: overlap)
        notchView.update(radius: join.radius, bodyTopInset: join.bodyTopInset)
        if notchWindow.frame != join.frame { notchWindow.setFrame(join.frame, display: true) }
        if !notchWindow.isVisible { notchWindow.orderFrontRegardless() }
    }

    func stop() {
        detailPopover.close()
        detail = nil
        exitTask?.cancel()
        feedbackTask?.cancel()
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        motion.stop()
        notchWindow.orderOut(nil)
        window.orderOut(nil)
        window.contentView = nil
    }
}

private final class MacroIslandNotchWindow: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class MacroIslandNotchView: NSView {
    private var radius: CGFloat = 0
    private var bodyTopInset: CGFloat = 0
    override var isFlipped: Bool { true }

    func update(radius: CGFloat, bodyTopInset: CGFloat) {
        guard self.radius != radius || self.bodyTopInset != bodyTopInset else { return }
        self.radius = radius
        self.bodyTopInset = bodyTopInset
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        guard radius > 0 else {
            NSBezierPath.fill(bounds)
            return
        }
        let width = bounds.width
        let trailing = width - radius
        let startY = bodyTopInset - radius
        let handle = radius * 0.5522847498
        let path = NSBezierPath()
        path.move(to: CGPoint(x: radius, y: 0))
        path.line(to: CGPoint(x: radius, y: startY))
        path.curve(to: CGPoint(x: 0, y: bodyTopInset), controlPoint1: CGPoint(x: radius, y: startY + handle),
                   controlPoint2: CGPoint(x: handle, y: bodyTopInset))
        path.line(to: CGPoint(x: 0, y: bounds.height))
        path.line(to: CGPoint(x: width, y: bounds.height))
        path.line(to: CGPoint(x: width, y: bodyTopInset))
        path.curve(to: CGPoint(x: trailing, y: startY), controlPoint1: CGPoint(x: width - handle, y: bodyTopInset),
                   controlPoint2: CGPoint(x: trailing, y: startY + handle))
        path.line(to: CGPoint(x: trailing, y: 0))
        path.close()
        path.fill()
    }
}

private final class MacroIslandWindow: NSPanel {
    var dismissFromKeyboard: (() -> Bool)?
    var inputChanged: ((Bool) -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown: inputChanged?(true)
        case .leftMouseDown, .rightMouseDown: inputChanged?(false)
        default: break
        }
        if event.type == .keyDown, event.keyCode == 53, dismissFromKeyboard?() == true { return }
        super.sendEvent(event)
    }
}

/// Tracks mouse entry even when another app owns keyboard focus.
private final class MacroIslandHostingView<Content: View>: NSHostingView<Content> {
    private var hover: NSTrackingArea?
    var hoverChanged: ((Bool) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hover { removeTrackingArea(hover) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hover = area
    }

    override func mouseEntered(with event: NSEvent) {
        if event.trackingArea === hover { hoverChanged?(true) }
        else { super.mouseEntered(with: event) }
    }

    override func mouseExited(with event: NSEvent) {
        if event.trackingArea === hover { hoverChanged?(false) }
        else { super.mouseExited(with: event) }
    }
}

// MARK: - Launcher and contextual actions

/// Uses the same native scroll offset for hover, keyboard navigation, trackpad motion and the edge fades.
@MainActor private final class MacroIslandScroll: ObservableObject {
    @Published private(set) var offset: CGFloat = 0
    weak var view: NSScrollView?

    func move(to offset: CGFloat) {
        guard let view else { return }
        let clip = view.contentView
        clip.scroll(to: NSPoint(x: offset, y: clip.bounds.minY))
        view.reflectScrolledClipView(clip)
        readOffset()
    }

    func readOffset() {
        let value = view?.contentView.bounds.minX ?? 0
        if offset != value { offset = value }
    }
}

private struct MacroIslandScrollInput: NSViewRepresentable {
    let scroll: MacroIslandScroll
    let onManualScroll: () -> Void

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        view.scroll = scroll
        view.onManualScroll = onManualScroll
        view.attach()
    }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.detach() }

    final class Anchor: NSView {
        weak var scroll: MacroIslandScroll?
        var onManualScroll: (() -> Void)?
        private weak var observedView: NSScrollView?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { detach() }
            else { attach() }
        }

        override func layout() {
            super.layout()
            attach()
        }

        func attach() {
            guard let scroll, let view = enclosingScrollView, observedView !== view else { return }
            detach()
            observedView = view
            scroll.view = view
            // AppKit can deliver a pending bounds notification when enabling observation during layout.
            Task { @MainActor [weak self, weak view] in
                guard let self, let view, observedView === view else { return }
                view.contentView.postsBoundsChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged),
                    name: NSView.boundsDidChangeNotification, object: view.contentView)
                NotificationCenter.default.addObserver(self, selector: #selector(manualScroll),
                    name: NSScrollView.willStartLiveScrollNotification, object: view)
                scroll.readOffset()
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                if let self, let view = self.observedView, event.window === view.window,
                   view.bounds.contains(view.convert(event.locationInWindow, from: nil)) {
                    self.manualScroll()
                }
                return event
            }
        }

        @objc private func boundsChanged() { scroll?.readOffset() }
        @objc private func manualScroll() { onManualScroll?() }

        func detach() {
            NotificationCenter.default.removeObserver(self)
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            if let observedView, scroll?.view === observedView { scroll?.view = nil }
            observedView = nil
        }
    }
}

private struct MacroIslandContent: View {
    private typealias Edge = MacroIslandCarouselLayout.Edge
    private typealias Detail = MacroIslandPanel.Detail

    @ObservedObject var panel: MacroIslandPanel
    @StateObject private var scroll = MacroIslandScroll()
    @State private var pointerEdge: Edge?
    @State private var scrollingEdge: Edge?
    @State private var hoveredPin: String?
    @FocusState private var focused: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mimicMotionSettings) private var motionSettings
    private let edge = MacroIslandCarouselLayout.edge
    private static let header = "macro.island.header"
    private static let catalog = "macro.island.catalog"

    private var detail: Detail? { panel.detail?.value }

    private var branchDetail: (id: UUID, entry: MacroPreviewModel.Entry, source: ProjectContext)? {
        guard let presentation = panel.detail, case let .branches(entry, source) = presentation.value else { return nil }
        return (presentation.id, entry, source)
    }

    private var auxiliaryDetailID: UUID? {
        switch detail {
        case .review, .catalog: panel.detail?.id
        default: nil
        }
    }

    private var layout: MacroIslandCarouselLayout {
        MacroIslandCarouselLayout(panelSize: panel.expandedSize, count: panel.pins.count)
    }

    private var motion: MimicMotionPolicy {
        MimicMotionPolicy(source: .pointer, reduceMotion: reduceMotion || motionSettings?.nativeReduceMotion == true,
                          multiplier: motionSettings?.multiplier ?? 1)
    }

    var body: some View {
        let auxiliaryID = auxiliaryDetailID
        GeometryReader { geometry in
            let width = geometry.size.width
            let neck = panel.progressNeckHeight
            let neckWidth = min(width, panel.lipWidth)
            let height = max(0, geometry.size.height - neck)
            let expanded = panel.expandedSize
            let progress = MacroIslandLayout.progress(height: height, expandedHeight: expanded.height,
                                                      collapsedHeight: neck > 0 ? 0 : MacroIslandLayout.lip.height)
            let opacity = min(1, max(0, (progress - 0.35) / 0.6))
            let upper = panel.hasNotch || neck > 0
                ? MacroIslandLayout.shoulderRadius(width: width, neckWidth: neckWidth, reveal: progress,
                                                   limit: neck > 0 ? MacroIslandLayout.neckShoulderRadius : MacroIslandLayout.expandedRadius)
                : MacroIslandLayout.expandedRadius * progress
            let lower = MacroIslandLayout.lipRadius + (MacroIslandLayout.expandedRadius - MacroIslandLayout.lipRadius) * progress
            let shell = UnevenRoundedRectangle(topLeadingRadius: upper, bottomLeadingRadius: lower,
                                               bottomTrailingRadius: lower, topTrailingRadius: upper, style: .circular)

            ZStack(alignment: .top) {
                ZStack(alignment: .top) {
                    shell.fill(.black)
                    carousel
                        .frame(width: expanded.width, height: expanded.height)
                        // Anchor the icons to their final center and reveal them through the growing contour.
                        .position(x: width / 2, y: expanded.height / 2)
                        .opacity(opacity)
                        .allowsHitTesting(panel.expanded && height >= (expanded.height + edge) / 2)
                        .accessibilityHidden(!panel.expanded)
                }
                .frame(width: width, height: height)
                .clipShape(shell)
                .padding(.top, neck)

                if neck > 0 {
                    progressNeck(width: neckWidth, height: neck, bodyHeight: height, reveal: progress, radius: upper)
                }
                header(width: neckWidth)
                    .padding(.top, neck > 0 ? MacroIslandLayout.progressTop + MacroIslandLayout.progressHeight : 0)
                if neck > 0, let presentation = panel.progressPresentation {
                    MacroIslandProgressStrip(title: presentation.title, progress: presentation.progress,
                                             width: max(0, neckWidth - 2 * MacroIslandLayout.progressInset),
                                             open: presentation.activity.map { activity in { openActivity(activity) } })
                        .padding(.top, MacroIslandLayout.progressTop)
                }
            }
            .frame(width: width, height: geometry.size.height, alignment: .top)
        }
        .environment(\.mimicPanelAppearance, .tileGrid)
        .environment(\.colorScheme, .dark)
        .accessibilityIdentifier("macro.island")
        .onChange(of: panel.source) { scroll.move(to: 0); clearPointerInteraction(); dismiss() }
        .onChange(of: panel.pins) {
            clampCarousel()
            clearPointerInteraction()
            if let branchDetail, !panel.pins.contains(branchDetail.entry.id) { dismiss() }
        }
        .onChange(of: branchDetail?.entry.id) { previous, current in
            if let previous, current == nil, panel.detail == nil, panel.expanded, panel.keyboardNavigation {
                focused = previous
            }
        }
        .onChange(of: layout.viewportWidth) { clampCarousel(); clearPointerInteraction() }
        .onChange(of: panel.keyboardFocus) {
            guard panel.keyboardFocus > 0 else { return }
            focused = panel.pins.first(where: { id in panel.entries.contains { $0.id == id } }) ?? Self.header
            if panel.pins.isEmpty, panel.preview?.state.recoveryOnly == false { focused = Self.catalog }
        }
        .onChange(of: panel.expanded) { _, expanded in
            if !expanded { clearPointerInteraction(); focused = nil; dismiss() }
        }
        .onChange(of: focused) { revealFocusedPin() }
        .onMoveCommand { direction in
            if direction == .left { moveFocus(.leading) }
            if direction == .right { moveFocus(.trailing) }
        }
        .task(id: panel.expanded) {
            if panel.expanded { await trackPointer() }
        }
        .task(id: scrollingEdge) {
            guard let scrollingEdge else { return }
            await scrollWhileHovering(scrollingEdge)
        }
        .background {
            if let presentation = panel.detail, case let .activity(activity) = presentation.value, let run = activity.run {
                let view = MacroPreviewRunView(model: activity.preview, macroID: run.macroID, lastResult: run,
                                               close: { panel.dismissDetail(presentation.id) })
                    .modifier(MimicTextSizingRoot())
                    .environment(\.mimicPanelAppearance, .tileGrid)
                    .environment(\.colorScheme, .dark)
                MacroIslandPopoverAnchor(popover: panel.detailPopover, content: view,
                                         isCurrent: { panel.detail?.id == presentation.id },
                                         onClose: { panel.dismissDetail(presentation.id) })
                    .id(presentation.id)
                    .accessibilityHidden(true)
            }
        }
        .mimicPopover(isPresented: Binding(get: { auxiliaryID != nil && auxiliaryDetailID == auxiliaryID }, set: { visible in
            if !visible, let auxiliaryID { panel.dismissDetail(auxiliaryID) }
        }),
                      width: 340, keepsPresentationOnThemeChange: true) {
            detailBody
        }
    }

    private func progressNeck(width: CGFloat, height: CGFloat, bodyHeight: CGFloat, reveal: CGFloat, radius: CGFloat) -> some View {
        let join = min(1, bodyHeight)
        let lower = MacroIslandLayout.lipRadius * max(0, 1 - 4 * reveal)
        return ZStack(alignment: .top) {
            UnevenRoundedRectangle(bottomLeadingRadius: lower, bottomTrailingRadius: lower, style: .circular)
                .fill(.black)
                .frame(width: width, height: height + join)
            if radius > 0 {
                MacroIslandNeckShoulders()
                    .fill(.black)
                    .frame(width: width + 2 * radius, height: radius)
                    .padding(.top, height + join - radius)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func header(width: CGFloat) -> some View {
        Button { panel.activateHeader() } label: {
            Color.clear
                .frame(width: width, height: MacroIslandLayout.lip.height)
                .contentShape(Rectangle())
                .overlay {
                    if panel.expanded, panel.keyboardNavigation, focused == Self.header {
                        Capsule().fill(.white).frame(width: min(width, 24), height: 2)
                    }
                }
        }
        .buttonStyle(.plain)
        .focusable()
        .focused($focused, equals: Self.header)
        .focusEffectDisabled()
        .accessibilityIdentifier(Self.header)
        .accessibilityLabel(panel.heldOpen ? "Свернуть карусель макросов" : "Удерживать карусель макросов открытой")
    }

    @ViewBuilder private var carousel: some View {
        if let preview = panel.preview, !panel.pins.isEmpty {
            let layout = self.layout
            ScrollView(.horizontal) {
                LazyHStack(spacing: MacroIslandCarouselLayout.spacing) {
                    ForEach(panel.pins, id: \.self) { id in
                        pin(id, preview: preview)
                    }
                }
                .padding(.horizontal, layout.inset)
                .frame(minWidth: layout.viewportWidth, minHeight: panel.expandedSize.height)
                .background(MacroIslandScrollInput(scroll: scroll, onManualScroll: cancelEdgeScroll))
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: layout.viewportWidth, height: panel.expandedSize.height)
            .overlay(alignment: .leading) { edgeFade(.leading, layout: layout) }
            .overlay(alignment: .trailing) { edgeFade(.trailing, layout: layout) }
        } else {
            let available = panel.preview?.state.recoveryOnly == false
            let title = available ? "Каталог макросов" : "Макросы для выбранного checkout недоступны"
            Button {
                if let preview = panel.preview { present(.catalog(preview, panel.source)) }
            } label: {
                Image(systemName: "square.grid.2x2").font(.system(size: 19)).foregroundStyle(.white)
            }
            .buttonStyle(MacroSquareButtonStyle(edge: edge))
            .disabled(!available)
            .focusable(available)
            .focused($focused, equals: Self.catalog)
            .focusEffectDisabled()
            .mimicFocusOutline(focused == Self.catalog, cornerRadius: 9, inverted: true)
            .accessibilityLabel(title)
            .accessibilityIdentifier(Self.catalog)
            .mimicIconHelp(title, focused: focused == Self.catalog)
        }
    }

    private func pin(_ id: String, preview: MacroPreviewModel) -> some View {
        let entry = panel.entries.first { $0.id == id }
        let latest = panel.activity.first { $0.preview === preview && $0.macroID == id && $0.run != nil }
        let active = latest.flatMap { $0.phase.active ? $0 : nil }
        let title = active?.title ?? entry?.title ?? "Закреплённый макрос недоступен"
        let help = [title, entry.map(preview.pinDescription)].compactMap { $0 }.joined(separator: "\n")
        let available = active != nil || entry != nil && !preview.state.recoveryOnly
        let choosesBranch = entry.map(preview.canChooseIslandBranch) == true
        let highlighted = hoveredPin == id && pointerEdge == nil && available
        let lifted = highlighted && motion.moves
        let keyboardFocused = panel.keyboardNavigation && focused == id
        return Button {
            if MimicMotionSource.current != .keyboard, let point = panel.carouselPointer(),
               layout.hoverEdge(at: point.x, offset: scroll.offset) != nil { return }
            NativeRetroHelpCoordinator.shared.hide()
            if choosesBranch, let entry, let source = panel.source {
                if let active { openActivity(active) }
                else { present(.branches(entry, source)) }
            } else if let entry {
                panel.launchPin(entry)
            }
        } label: {
            MacroPreviewSquare(appearance: entry?.appearance ?? .standard, edge: edge, active: active != nil,
                               enamelHighlight: highlighted, cornerRadius: MacroIslandLayout.expandedRadius)
                .opacity(available ? 1 : 0.45)
                .scaleEffect(lifted ? 1.06 : 1)
                .shadow(color: .black.opacity(lifted ? 0.46 : 0), radius: 5, y: 2)
                .frame(width: edge, height: edge)
                .overlay {
                    if keyboardFocused {
                        RoundedRectangle(cornerRadius: MacroIslandLayout.expandedRadius + 2)
                            .strokeBorder(.white, lineWidth: 1)
                            .padding(-3)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(available)
        .focused($focused, equals: id)
        .focusEffectDisabled()
        .disabled(!available)
        .accessibilityLabel(title)
        .accessibilityHint(choosesBranch && active == nil ? text("macro.island.branch.choose") : "")
        .accessibilityIdentifier("macro.island.pin." + id)
        .mimicActionHelp(help, focused: keyboardFocused, tracksLocalPointer: true)
        .contextMenu {
            if let latest {
                Button("Ход запуска") { openActivity(latest) }
            }
            if let entry, let source = panel.source, active == nil, preview.islandNeedsLaunchInput(entry) {
                Button("Параметры запуска") { present(.review(preview, entry, source)) }
            }
        }
        .allowsHitTesting(pointerEdge == nil)
        .background {
            if let branchDetail, branchDetail.entry.id == id {
                let picker = MacroIslandBranchPicker(source: branchDetail.source, service: panel.branchService,
                                                     close: { panel.dismissDetail(branchDetail.id) }) { branch in
                    guard panel.detail?.id == branchDetail.id else { return nil }
                    let message = panel.launchPin(branchDetail.entry, on: branch, source: branchDetail.source)
                    if message == nil { panel.dismissDetail(branchDetail.id) }
                    return message
                }
                .modifier(MimicTextSizingRoot())
                .environment(\.mimicPanelAppearance, .tileGrid)
                .environment(\.colorScheme, .dark)
                MacroIslandPopoverAnchor(popover: panel.detailPopover, content: picker,
                                         isCurrent: { panel.detail?.id == branchDetail.id },
                                         onClose: { panel.dismissDetail(branchDetail.id) })
                    .id(branchDetail.id)
                    .accessibilityHidden(true)
            }
        }
        .zIndex(lifted ? 1 : 0)
    }

    private func clampCarousel() {
        let offset = layout.clamped(scroll.offset)
        if offset != scroll.offset { scroll.move(to: offset) }
    }

    private func edgeFade(_ edge: Edge, layout: MacroIslandCarouselLayout) -> some View {
        LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.22),
                               .init(color: .clear, location: 1)],
                       startPoint: edge == .leading ? .leading : .trailing,
                       endPoint: edge == .leading ? .trailing : .leading)
        .frame(width: layout.fadeWidth)
        .opacity(layout.fadeOpacity(edge, at: scroll.offset))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func setHoveredPin(_ id: String?) {
        guard hoveredPin != id else { return }
        withAnimation(motion.animation(.feedback)) { hoveredPin = id }
    }

    private func trackPointer() async {
        var lastPoint: NSPoint?
        var lastOffset = scroll.offset
        while !Task.isCancelled, panel.expanded {
            let point = panel.carouselPointer()
            if point != lastPoint || scroll.offset != lastOffset {
                lastPoint = point
                lastOffset = scroll.offset
                updatePointer(point)
            }
            do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
        }
    }

    private func updatePointer(_ point: NSPoint?) {
        guard panel.expanded, detail == nil, let point else { clearPointerInteraction(); return }
        let layout = self.layout
        let next = layout.hoverEdge(at: point.x, offset: scroll.offset)
        if next != pointerEdge {
            pointerEdge = next
            scrollingEdge = next
            if next != nil { NativeRetroHelpCoordinator.shared.hide() }
        }
        let y = abs(point.y - panel.expandedSize.height / 2)
        let rowX = point.x + scroll.offset - layout.rowOrigin
        let pitch = MacroIslandCarouselLayout.pitch
        let index = Int(floor(rowX / pitch))
        guard next == nil, y <= edge / 2, panel.pins.indices.contains(index), rowX - CGFloat(index) * pitch < edge else {
            setHoveredPin(nil)
            return
        }
        setHoveredPin(panel.pins[index])
    }

    private func cancelEdgeScroll() {
        scrollingEdge = nil
        if hoveredPin != nil { setHoveredPin(nil); NativeRetroHelpCoordinator.shared.hide() }
    }

    private func clearPointerInteraction() {
        pointerEdge = nil
        cancelEdgeScroll()
    }

    private func scrollWhileHovering(_ edge: Edge) async {
        do {
            try await Task.sleep(for: .milliseconds(220))
            let start = ProcessInfo.processInfo.systemUptime
            var previousTime = start
            var position = layout.clamped(scroll.offset)
            // Keep the fractional position when AppKit rounds the clip origin to a backing pixel.
            while true {
                try await Task.sleep(for: .milliseconds(16))
                guard panel.expanded, detail == nil, scrollingEdge == edge, scroll.view != nil else { return }
                let time = ProcessInfo.processInfo.systemUptime
                let acceleration = motion.moves ? min(1, (time - start) / 0.14) : 1
                let speed = (motion.moves ? 120.0 : 80.0) / motion.multiplier
                let distance = speed * acceleration * min(time - previousTime, 0.05)
                position = layout.clamped(position + distance * Double(edge.rawValue))
                scroll.move(to: position)
                if position == 0 || position == layout.maxOffset { return }
                previousTime = time
            }
        } catch { return }
    }

    private func revealFocusedPin() {
        guard let focused, let index = panel.pins.firstIndex(of: focused) else { return }
        revealPin(at: index)
    }

    private func revealPin(at index: Int) {
        let offset = layout.offset(revealing: index, from: scroll.offset)
        if offset != scroll.offset { scroll.move(to: offset) }
    }

    private func moveFocus(_ edge: Edge) {
        guard panel.expanded, detail == nil, let preview = panel.preview else { return }
        cancelEdgeScroll()
        let current = focused.flatMap { panel.pins.firstIndex(of: $0) }
        let candidates = edge == .leading ? Array(panel.pins.indices.reversed()) : Array(panel.pins.indices)
        guard let index = candidates.first(where: { index in
            if let current, (index - current) * edge.rawValue <= 0 { return false }
            let id = panel.pins[index]
            return ((!preview.state.recoveryOnly && panel.entries.contains { $0.id == id })
                    || panel.activity.contains { $0.preview === preview && $0.macroID == id && $0.phase.active })
        }) else { return }
        revealPin(at: index)
        focused = panel.pins[index]
    }

    @ViewBuilder private var detailBody: some View {
        switch detail {
        case let .review(preview, entry, source):
            MacroPreviewReview(model: preview, entry: entry, source: source, allowsAlwaysOn: false, close: dismiss, launched: dismiss)
        case let .catalog(preview, source):
            ScrollView { MacroPreviewCatalog(model: preview, source: source) }.frame(width: 360, height: 450)
        case .activity, .branches, nil: EmptyView()
        }
    }

    private func openActivity(_ activity: MacroIslandActivity) {
        guard activity.run != nil else { return }
        present(.activity(activity))
    }

    private func present(_ value: Detail) {
        cancelEdgeScroll()
        panel.presentDetail(value)
    }
    private func dismiss() { panel.dismissDetail() }
}
