//
//  PanelGrid.swift
//  Mimic
//
//  Created by Василий Маслов on 06.10.2026.
import AppKit
import SwiftUI
import MimicCore

/// Editing is an isolated value transaction; expanding a card never modifies the persisted slots.
@MainActor final class PanelLayoutController: ObservableObject {
    @Published private(set) var saved: PanelLayout
    @Published private(set) var draft: PanelLayout?
    @Published var expanded: PanelBlockKind? {
        didSet { if oldValue != expanded { onExpansionChanged?(expanded) } }
    }
    var onExpansionChanged: ((PanelBlockKind?) -> Void)?
    @Published var catalogVisible = false
    @Published private(set) var removing = false
    @Published private(set) var dragging: PanelBlockKind?
    @Published private(set) var dragPreview: PanelLayout?
    private var dragTransaction: PanelDragTransaction?
    var dragAccepted: Bool { dragTransaction?.valid == true }
    var dragChanged: Bool {
        guard let dragTransaction else { return false }
        return dragTransaction.preview != dragTransaction.origin
    }
    @Published private(set) var dragCancellationID = 0
    @Published var message = ""
    let store: PanelLayoutStore
    var editing: Bool { draft != nil }
    var layout: PanelLayout { dragPreview ?? draft ?? saved }
    @Published var customPanels: [PanelBlockKind: ProfilePanel] = [:]
    @Published var servicePanels: [PanelBlockKind: ServiceTool] = [:]
    @Published private(set) var profileTitles: [PanelBlockKind: String] = [:]
    @Published private(set) var macrosAvailable = false
    func title(_ block: PanelBlockKind) -> String { customPanels[block]?.title ?? servicePanels[block]?.title ?? profileTitles[block] ?? text(block.titleKey) }
    func configure(profile: ProfileSnapshot?, checkout: String?, macrosAvailable: Bool = false) {
        self.macrosAvailable = macrosAvailable
        guard !editing, dragging == nil else { return }
        store.compatibility = profile?.profile.compatibility
        profileTitles = Dictionary(uniqueKeysWithValues: PanelBlockKind.allCases.compactMap { block in
            guard let role = block.role else { return nil }
            let title = role.generator.flatMap { profile?.profile.interface?.generatorTitles?[$0.rawValue] }
                ?? ProjectTool.allCases.first(where: { $0.roles.contains(role) }).flatMap { profile?.profile.interface?.toolTitles?[$0.rawValue] }
            return title.map { (block, $0) }
        })
        let panels = profile?.profile.panels(checkout: checkout) ?? []
        customPanels = Dictionary(uniqueKeysWithValues: panels.map { ($0.block(profileID: profile!.id), $0) })
        if let profile, let checkout { saved = store.introduce(panels, profileID: profile.id, checkout: checkout, surface: .desktop) }
        else { saved = store.load(.desktop) }
        let services = profile?.profile.serviceTools?.filter { tool in checkout.map { tool.matches($0) } ?? false } ?? []
        servicePanels = Dictionary(uniqueKeysWithValues: services.map { ($0.block(profileID: profile!.id), $0) })
        if let profile, let checkout { saved = store.introduceServiceTools(services, profileID: profile.id, checkout: checkout, surface: .desktop) }
    }
    var catalog: [PanelBlockKind] { PanelBlockKind.catalog(for: .desktop).filter { $0 != .macros || macrosAvailable } + servicePanels.keys.sorted { $0.rawValue < $1.rawValue } + customPanels.keys.sorted { $0.rawValue < $1.rawValue } }
    var availableBlocks: [PanelBlockKind] { catalog.filter { !saved.blocks.contains($0) } }
    init(defaults: UserDefaults, compatibility: ProfileCompatibility? = nil) { store = PanelLayoutStore(defaults: defaults, compatibility: compatibility); saved = store.prepareForPresentation(.desktop) }
    func begin() { cancelPresentation(); saved = store.load(.desktop); draft = saved; expanded = nil; message = "" }
    func cancel() { cancelDrag(); draft = nil; message = "" }
    func finish() {
        guard let draft else { return }
        do { saved = try store.save(draft, for: .desktop, expectedRevision: saved.revision); cancel() }
        catch { message = text("panel.layout.conflict") }
    }
    func edit(preserving block: PanelBlockKind? = nil, _ mutation: (inout PanelLayout) throws -> Void) {
        guard var next = draft else { return }
        do { try mutation(&next); next.compact(preserving: block); try next.validate(for: .desktop); draft = next; message = "" }
        catch { message = text("panel.layout.invalid") }
    }

    // MARK: - Direct tile management

    func toggleCatalog() {
        guard !editing, dragging == nil else { return }
        removing = false; catalogVisible.toggle(); message = ""
    }
    func toggleRemoval() {
        guard !editing, dragging == nil, !saved.blocks.isEmpty else { return }
        catalogVisible = false; removing.toggle(); expanded = nil; message = ""
    }
    /// Each explicit selection commits once against the visible revision; stale layouts never overwrite a newer save.
    @discardableResult func add(_ block: PanelBlockKind) -> Bool {
        guard !editing, dragging == nil, availableBlocks.contains(block) else { return false }
        guard commit({ try $0.add(block) }) else { return false }
        catalogVisible = false; removing = false
        return true
    }
    @discardableResult func remove(_ block: PanelBlockKind) -> Bool {
        guard removing, !editing, dragging == nil, saved.blocks.contains(block) else { return false }
        guard commit({ $0.remove(block) }) else { return false }
        if expanded == block { expanded = nil }
        removing = false
        return true
    }
    /// Escape consumes an in-panel interaction before the window dismisses.
    @discardableResult func cancelPresentation() -> Bool {
        let active = cancelDrag() || catalogVisible || removing
        catalogVisible = false; removing = false
        return active
    }
    private func commit(_ mutation: (inout PanelLayout) throws -> Void) -> Bool {
        var next = saved
        do {
            try mutation(&next)
            next.compact()
            saved = try store.save(next, for: .desktop, expectedRevision: saved.revision)
            message = ""
            return true
        } catch {
            saved = store.load(.desktop)
            message = text(error as? PanelLayoutError == .conflict ? "panel.layout.drag.conflict" : "panel.layout.invalid")
            if saved.blocks.isEmpty { removing = false }
            return false
        }
    }
    // MARK: - Direct rearrangement

    func beginDrag(_ block: PanelBlockKind) {
        guard !removing, !catalogVisible, dragging == nil, layout.blocks.contains(block) else { return }
        dragTransaction = PanelDragTransaction(origin: layout, block: block)
        dragPreview = layout; dragging = block; message = ""
    }
    @discardableResult func previewDrag(at target: PanelInsertionTarget?, size: PanelBlockSize? = nil, miniSlot: Int? = nil) -> Bool {
        guard var transaction = dragTransaction else { return false }
        let accepted = transaction.propose(target, size: size, miniSlot: miniSlot, surface: .desktop)
        dragTransaction = transaction
        if accepted && dragPreview != transaction.preview { dragPreview = transaction.preview }
        return accepted
    }
    /// A direct drop is one compare-and-save; editing drops remain inside the existing draft.
    func finishDrag() {
        guard let transaction = dragTransaction else { return }
        let origin = transaction.origin, next = transaction.preview
        defer { cancelDrag() }
        guard transaction.valid, next.rows.map(\.slots) != origin.rows.map(\.slots) else { return }
        if editing { draft = next; return }
        do { saved = try store.save(next, for: .desktop, expectedRevision: origin.revision) }
        catch { saved = store.load(.desktop); message = text("panel.layout.drag.conflict") }
    }
    @discardableResult func cancelDrag() -> Bool {
        let active = dragging != nil
        if active { dragCancellationID += 1 }
        dragging = nil; dragTransaction = nil; dragPreview = nil
        return active
    }
    func open(_ block: PanelBlockKind) {
        guard block.supportsExpansion else { return }
        expanded = expanded == block ? nil : block; catalogVisible = false
    }
    func reset() { edit { $0.rows = PanelLayout.standard(for: .desktop).rows } }
}

struct PanelGridCell: Identifiable {
    let row: UUID
    let slot: Int
    let block: PanelBlockKind?
    var id: String { block?.rawValue ?? "empty.\(row).\(slot)" }
}

/// One flat ForEach retains a block's SwiftUI identity when it moves into a different row or half.
struct PanelGridLayout: Layout {
    let rows: [PanelLayoutRow]
    let cells: [PanelGridCell]
    let expanded: PanelBlockKind?
    var singleColumn = false
    var dragging: PanelBlockKind? = nil
    var dragPosition: CGPoint = .zero
    var dragAnchor: UnitPoint = .topLeading
    var initialGrabOffset: CGPoint?
    var transientRow: UUID?
    var frameStore: PanelFrameStore?
    let gap: CGFloat = MimicMetrics.large
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? MimicMetrics.panelWidth - 2 * MimicMetrics.documentInset
        return CGSize(width: width, height: measured(width: width, subviews: subviews, cache: &cache).height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let result = measured(width: bounds.width, subviews: subviews, cache: &cache)
        frameStore?.record(Dictionary(uniqueKeysWithValues: cells.indices.map { (cells[$0].id, result.frames[$0]) }), rows: rows, dragging: dragging)
        for index in subviews.indices {
            let frame = result.frames[index]
            let lifted = cells[index].block == dragging && dragging != nil
            let offset = lifted ? initialGrabOffset : nil
            let position = lifted ? CGPoint(x: dragPosition.x - (offset?.x ?? 0), y: dragPosition.y - (offset?.y ?? 0)) : frame.origin
            subviews[index].place(at: CGPoint(x: bounds.minX + position.x, y: bounds.minY + position.y), anchor: lifted && offset == nil ? dragAnchor : .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
    struct Cache {
        fileprivate struct Key: Equatable {
            let width: CGFloat
            let rows: [PanelLayoutRow]
            let expanded: PanelBlockKind?
            let singleColumn: Bool
            let dragging: PanelBlockKind?
            let transient: UUID?
            let count: Int
        }
        fileprivate var key: Key?
        fileprivate var result: (frames: [CGRect], height: CGFloat)?
    }
    func makeCache(subviews: Subviews) -> Cache { Cache() }
    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = Cache() }

    /// Measurement and placement share one result until SwiftUI invalidates subview layout.
    private func measured(width: CGFloat, subviews: Subviews, cache: inout Cache) -> (frames: [CGRect], height: CGFloat) {
        let key = Cache.Key(width: width, rows: rows, expanded: expanded, singleColumn: singleColumn, dragging: dragging, transient: transientRow, count: subviews.count)
        if cache.key == key, let result = cache.result { return result }
        let interval = ResourceTrace.begin("Panel layout measurement", cause: "layout invalidated")
        defer { ResourceTrace.end("Panel layout measurement", interval) }
        let result = placements(width: width, subviews: subviews)
        cache.key = key; cache.result = result
        return result
    }

    private func placements(width: CGFloat, subviews: Subviews) -> (frames: [CGRect], height: CGFloat) {
        var frames = Array(repeating: CGRect.zero, count: subviews.count), y: CGFloat = 0
        for row in rows {
            if dragging != nil && row.id == transientRow { continue }
            let indices = cells.indices.filter { cells[$0].row == row.id }
            var height: CGFloat = 0
            for index in indices {
                // An expanded card owns its row; invisible siblings must not set its height.
                if let expanded, row.blocks.contains(expanded), cells[index].block != expanded { continue }
                let full = row.size == .full || cells[index].block == expanded
                let half = !full && (!singleColumn || cells[index].block?.isMiniOnly == true)
                let itemWidth = half ? (width - gap) / 2 : width
                let size = subviews[index].sizeThatFits(ProposedViewSize(width: itemWidth, height: nil))
                frames[index] = CGRect(x: half ? CGFloat(cells[index].slot) * (itemWidth + gap) : 0, y: y, width: itemWidth, height: size.height)
                height = max(height, size.height)
                if singleColumn && !full { y += size.height + gap; height = 0 }
            }
            if !singleColumn || row.size == .full || expanded.map({ row.blocks.contains($0) }) == true { y += height + gap }
        }
        return (frames, max(0, y - gap))
    }
}

struct PanelGrid: View {
    private var theme = MimicTheme()
    @Environment(\.mimicTextScale) private var textScale
    @ObservedObject var model: TaskCoordinator
    @ObservedObject var layout: PanelLayoutController
    // Geometry is an input cache. Observing its publisher here would feed layout back into body updates.
    @State private var frameStore: PanelFrameStore
    private var frames: [String: CGRect] { frameStore.logical }
    @State private var dragPlaceholder: CGRect?
    @State private var dragGeometry: PanelDragGeometry?
    @State private var dragSourceSize: PanelBlockSize = .full
    @State private var lastDrop: PanelDragGeometry.Drop?
    @State private var dragPosition: CGPoint = .zero
    @State private var grabOffset: CGPoint = .zero
    @State private var grabAnchor: UnitPoint = .topLeading
    @State private var initialGrabOffset: CGPoint?
    @State private var dragMorph: PanelDragMorph?
    @State private var dragMorphPending = false
    @State private var dragMorphScale = CGSize(width: 1, height: 1)
    /// The same measured geometry drives drag hit testing and fixture verification of complete tiles.
    init(model: TaskCoordinator, layout: PanelLayoutController, frameStore: PanelFrameStore = PanelFrameStore()) {
        self.model = model; self.layout = layout; _frameStore = State(initialValue: frameStore)
    }
    private var visibleExpansion: PanelBlockKind? {
        layout.editing || layout.removing || layout.dragging != nil || layout.expanded?.supportsExpansion == false ? nil : layout.expanded
    }
    private var policy: MimicMotionPolicy { MimicMotionPolicy(source: .pointer, reduceMotion: model.motionSettings.nativeReduceMotion, multiplier: model.motionSettings.multiplier, retro: theme.retro) }
    private var accessibility = MimicAccessibility()
    private var macrosAvailable: Bool { model.macroPilotPreview(for: model.project) != nil }
    private func configureLayout() {
        layout.configure(profile: model.activeProfile, checkout: model.project?.path, macrosAvailable: macrosAvailable)
    }
    private var rows: [PanelLayoutRow] {
        var rows = layout.layout.rows.map { row in
            var row = row; row.slots = row.slots.map { block in block.flatMap {
                if $0 == .macros, !layout.macrosAvailable { return nil }
                return $0.isCustom && layout.customPanels[$0] == nil && layout.servicePanels[$0] == nil ? nil : $0
            } }; return row
        }.filter { !$0.blocks.isEmpty }
        if let block = layout.expanded, block.supportsExpansion, !layout.layout.blocks.contains(block) {
            rows.insert(PanelLayoutRow(id: transientID, slots: [block]), at: 0)
        }
        return rows
    }
    @State private var transientID = UUID()
    private var cells: [PanelGridCell] {
        rows.flatMap { row in
            let suppressEmptyHalf = textScale > 1.2 && !layout.editing && layout.dragging == nil && row.blocks == [.cleanup]
            return row.slots.enumerated().compactMap { slot, block -> PanelGridCell? in
                if suppressEmptyHalf && block == nil { return nil }
                return PanelGridCell(row: row.id, slot: slot, block: block)
            }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: MimicMetrics.large) {
            // An in-flight layout draft retains its save/cancel controls across skin changes.
            if layout.editing { toolbar.disabled(layout.dragging != nil) }
            if !layout.message.isEmpty, !layout.catalogVisible { Text(layout.message).mimicForeground(.warning) }
            if layout.removing {
                HStack {
                    Text(text("panel.tiles.remove.hint")).mimicFont(.body)
                    Spacer(minLength: 0)
                    Button { layout.cancelPresentation() } label: { Text("Esc").mimicFont(.caption) }
                        .buttonStyle(.plain).mimicIconHelp(text("panel.layout.cancel")).accessibilityLabel(text("panel.layout.cancel"))
                }.padding(12).background(theme.color(.accentSoft), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityIdentifier("panel.tiles.removing")
            }
            if layout.layout.blocks.isEmpty {
                Surface {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(text("panel.tiles.empty")).mimicFont(.heading)
                        Text(text("panel.tiles.empty.help")).mimicFont(.body).foregroundStyle(.secondary)
                    }
                }.accessibilityIdentifier("panel.tiles.empty")
            }
            PanelGridLayout(rows: rows, cells: cells, expanded: visibleExpansion, singleColumn: textScale > 1.2, dragging: layout.dragging, dragPosition: dragPosition, dragAnchor: grabAnchor, initialGrabOffset: initialGrabOffset, transientRow: transientID, frameStore: frameStore) {
                ForEach(cells) { cell in
                    let hidden = (layout.dragging != nil && cell.row == transientID) || (rows.first(where: { $0.id == cell.row })?.blocks.contains(visibleExpansion ?? .bootstrap) == true && visibleExpansion != nil && cell.block != visibleExpansion)
                    Group {
                        if let block = cell.block { card(block, row: cell.row) }
                        else { emptySlot(cell) }
                    }.opacity(hidden ? 0 : 1).allowsHitTesting(!hidden).disabled(hidden).accessibilityHidden(hidden)
                        .modifier(PanelCardFeedback(enabled: cell.block != nil && !hidden, lifted: layout.dragging == cell.block && cell.block != nil,
                                                    morphScale: dragMorphScale, grabAnchor: grabAnchor, policy: policy))
                        .transaction { if layout.dragging == cell.block && cell.block != nil { $0.animation = nil } }
                }
            }
            .overlay(alignment: .topLeading) { dragFeedback }
            .background(PanelDragBridge(
                cancellationID: layout.dragCancellationID, enabled: model.panelPage == .home && !layout.removing && model.expandedSection != .branches,
                candidate: dragCandidate, click: { block in open(block) },
                lift: { block, press, _, _ in lift(block, at: press) },
                move: { point, _, time, visible in dragMoved(point, time, visible) }, end: { point, _, time in
                    dragMoved(point, time, true)
                    withAnimation(policy.animation(.dragGeometry)) { layout.finishDrag() }
                }, cancel: { withAnimation(policy.animation(.dragGeometry)) { _ = layout.cancelDrag() } }
            ))
            .padding(.bottom, layout.editing || layout.dragging != nil ? 32 : 0)
            if model.expandedSection == .tasks {
                Surface {
                    TaskHistoryContent(model: model)
                }.id(PanelSection.tasks.scrollID)
            }
        }.accessibilityIdentifier("panel.grid")
            .onExitCommand { if !layout.cancelPresentation() { if layout.editing { layout.cancel() } else { layout.expanded = nil } } }
            .onDisappear { layout.cancelPresentation() }
            .task(id: (model.project?.path ?? "") + (model.activeProfile?.revision ?? "") + String(macrosAvailable)) { configureLayout() }
            .onChange(of: layout.editing) { _, editing in if !editing { configureLayout() } }
            .onChange(of: theme.appearance) { _, _ in layout.cancelPresentation() }
            .onChange(of: textScale) { _, _ in layout.cancelDrag() }
            .onChange(of: layout.dragging) { _, block in
                if block == nil {
                    dragPlaceholder = nil; dragGeometry = nil; lastDrop = nil; initialGrabOffset = nil
                    dragMorph = nil; dragMorphPending = false; dragMorphScale = CGSize(width: 1, height: 1)
                }
            }
            .onReceive(frameStore.changes) { change in
                if let block = layout.dragging, change.rows == rows, layout.dragAccepted {
                    dragPlaceholder = change.next[block.rawValue]
                }
                let old = change.old, next = change.next
                if let block = layout.dragging, let offset = initialGrabOffset, let frame = next[block.rawValue] {
                    grabAnchor = UnitPoint(x: min(1, max(0, offset.x / max(1, frame.width))), y: min(1, max(0, offset.y / max(1, frame.height))))
                    initialGrabOffset = nil
                }
                guard dragMorphPending, let block = layout.dragging, let from = old[block.rawValue], let to = next[block.rawValue], from.size != to.size else { return }
                dragMorphPending = false
                let now = ProcessInfo.processInfo.systemUptime
                let correction = dragMorph?.scale(at: now) ?? CGSize(width: 1, height: 1)
                dragMorph = PanelDragMorph(from: CGSize(width: from.width * correction.width, height: from.height * correction.height), to: to.size, started: now, duration: policy.duration(.dragGeometry))
                dragMorphScale = dragMorph!.scale(at: now)
            }
            .onChange(of: model.expandedSection) { _, section in
                guard !layout.editing, !layout.removing, layout.dragging == nil else { return }
                if layout.expanded?.section == section { return }
                if let block = PanelBlockKind.section(section) { layout.expanded = block }
                else if section == .tasks || section == .branches { layout.expanded = nil }
            }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            if layout.editing {
                Menu(text("panel.layout.add")) {
                    ForEach(layout.catalog.filter { !layout.layout.blocks.contains($0) }, id: \.self) { block in
                        Button(layout.title(block)) { layout.edit { try $0.add(block) } }
                    }
                }.mimicMenu(text("panel.layout.add"), items: availableBlocks.map { block in .init(layout.title(block), id: block.rawValue, enabled: { layout.editing && !layout.layout.blocks.contains(block) }) { layout.edit { try $0.add(block) } } })
                Button(text("panel.layout.done")) { layout.finish() }.keyboardShortcut(.return, modifiers: .command)
                Button(text("panel.layout.cancel")) { layout.cancel() }
                Button(text("panel.layout.reset")) { layout.reset() }
            } else {
                Button(text("panel.new.action")) { layout.catalogVisible.toggle() }
                Spacer(minLength: 0)
                Button { model.toggleHistory() } label: { Label { Text(text("tasks")).frame(width: nil).clipped() } icon: { Image(systemName: "clock.arrow.circlepath") } }
                Button { layout.begin() } label: { Label { Text(text("panel.layout.short")).frame(width: nil).clipped() } icon: { Image(systemName: "slider.horizontal.3") } }.mimicActionHelp(text("panel.layout.edit"), describing: true)
            }
        }.mimicFont(.caption)
    }
    private var catalog: some View {
        Surface {
            ForEach(PanelBlockKind.catalog(for: .desktop), id: \.self) { block in
                Button { open(block) } label: { Label(layout.title(block), systemImage: block.symbol).frame(maxWidth: .infinity, alignment: .leading) }
                    .buttonStyle(RowButtonStyle()).accessibilityIdentifier("panel.catalog." + block.rawValue)
            }
        }
    }

    func card(_ block: PanelBlockKind, row: UUID) -> some View {
        let expanded = visibleExpansion == block
        let compactTools = block == .utils && !expanded && !layout.editing
        let compactSimulators = block == .simulators && !expanded
        let compactCleanup = block == .cleanup && !layout.editing
        let compactMacros = block == .macros && !layout.editing
        let compactRetroCI = block == .ci && theme.retro && !expanded && !layout.editing
        let inlineUsageHeader = block == .ai && !layout.editing
        let hasRetroCaption = theme.retro && !compactMacros && !inlineUsageHeader
        let standaloneCI = block.remoteKind != nil && !layout.editing
        return VStack(alignment: .leading, spacing: 0) {
            // The retained zero-height catalog must not reserve a trailing gap below favorites.
            VStack(alignment: .leading, spacing: compactTools ? 0 : compactSimulators ? 8 : block == .ci ? 4 : 6) {
                if compactMacros, let preview = model.macroPilotPreview(for: model.project) {
                    MacroLauncherPreview(model: preview, layoutSize: layout.layout.size(of: block) == .full ? .wide : .mini, source: model.project)
                        .id([model.project?.path, model.project?.branch, model.project?.commit])
                } else if let tool = layout.servicePanels[block], let project = model.project, let snapshot = model.activeProfile, !layout.editing {
                    ServiceToolView(model: model, tool: tool, project: project, snapshot: snapshot,
                                    titleVisible: !theme.retro, full: expanded || layout.layout.size(of: block) == .full,
                                    environment: serviceEnvironment(for: tool), toggle: { open(block) })
                        .id(project.path + project.branch + project.commit + snapshot.revision + block.rawValue)
                } else if let panel = layout.customPanels[block], let project = model.project, let snapshot = model.activeProfile, !layout.editing {
                    if !theme.retro { blockHeader(block, expanded: expanded) }
                    ProfilePanelView(model: model, panel: panel, project: project, snapshot: snapshot, full: layout.layout.size(of: block) == .full)
                        .id(project.path + project.branch + project.commit + snapshot.revision + block.rawValue)
                } else if block == .workItem, !layout.editing {
                    WorkCardView(model: model, full: expanded || layout.layout.size(of: block) == .full)
                } else if compactCleanup {
                    CleanupCardView(model: model)
                } else if let kind = block.remoteKind, let launch = model.ciActionLaunch[kind], standaloneCI {
                    if !theme.retro { blockHeader(block, expanded: expanded) }
                    CILaunchActions(launch: launch, preferences: model.ciLaunchPreferences,
                                    presented: model.panelPage == .home && model.panelVisible && (visibleExpansion == nil || expanded),
                                    standalone: kind, full: expanded || layout.layout.size(of: block) == .full,
                                    project: model.project, connect: { model.openSettings(group: .ci) })
                } else if block == .bootstrap, !layout.editing {
                    BootstrapCard(model: model, mode: expanded ? .expanded : layout.layout.size(of: block) == .full ? .full : .mini,
                                  header: theme.retro ? nil : AnyView(blockHeader(block, expanded: expanded)), hidesDefaultHeader: theme.retro)
                } else {
                    if layout.editing { editHeader(block) }
                    else {
                        if !compactTools && !compactRetroCI {
                            let inline = !theme.retro || inlineUsageHeader
                            blockHeader(block, expanded: expanded).frame(height: inline ? nil : 0).opacity(inline ? 1 : 0)
                                .allowsHitTesting(inline).accessibilityHidden(!inline)
                        }
                        if !expanded, block == .builds {
                            BuildCardView(model: model, builds: model.builds, full: layout.layout.size(of: block) == .full)
                        } else if !expanded, block == .ci {
                            CICompactSummaryView(state: model.ci, model: model, settings: model.ciSettings, full: layout.layout.size(of: block) == .full,
                                                 openSettings: { model.openSettings(group: .ci) }, open: { model.showCI($0) })
                        } else if !expanded, block == .ai {
                            AICompactProviders(usage: model.aiUsage, full: layout.layout.size(of: block) == .full, open: { open(.ai) })
                        } else if !expanded, block == .utils {
                            ToolsCompactView(model: model, preferences: model.toolsPreferences, full: layout.layout.size(of: block) == .full)
                        } else if !expanded, block == .simulators {
                            SimulatorCompactDevices(model: model, full: layout.layout.size(of: block) == .full, open: { open(.simulators) })
                        } else if !expanded { Text(summary(block)).mimicFont(.caption).foregroundStyle(.secondary).lineLimit(2).mimicHelp(summary(block)) }
                    }
                }
                // Bootstrap owns its retained subtree; another hidden card would reserve spacing and reparent its screen.
                if block != .bootstrap && block != .workItem && !block.isCustom && block.supportsExpansion {
                    // A single container prevents retained ForEach children from reserving collapsed row gaps.
                    MimicCollapse(expanded: expanded, source: layout.dragging == nil ? model.navigationSource : .keyboard, retainsContent: true) {
                        VStack(alignment: .leading, spacing: 8) { content(block) }
                            .environment(\.mimicPresentationVisible, expanded && !layout.editing && model.panelPage == .home && model.panelVisible)
                            // Hosted forms can expose only their container to AppKit hit testing.
                            // Keep their entire surface out of the card's click/hold recognizer.
                            .background(PanelControlRegion())
                    }.frame(minWidth: 0, maxWidth: .infinity)
                }
            }.frame(maxHeight: (compactCleanup || standaloneCI || (block == .ci || block == .ai || block == .simulators || block == .utils) && !expanded && !layout.editing) ? .infinity : nil, alignment: .topLeading)
                // Bootstrap marks only its controls and terminal so its text and free surface can disclose.
                // Other hosted forms retain their whole-surface control exclusion.
                .background { if block != .bootstrap && !compactCleanup || layout.editing { PanelControlRegion() } }
        }.padding(compactMacros ? EdgeInsets() : compactTools && !theme.retro ? EdgeInsets(top: MimicTheme.metric(.toolCardInset) * textScale, leading: MimicTheme.metric(.toolCardInset) * textScale, bottom: MimicTheme.metric(.toolCardInset) * textScale, trailing: MimicTheme.metric(.toolCardInset) * textScale) : block == .bootstrap || block == .ci || inlineUsageHeader || compactCleanup || standaloneCI ? EdgeInsets(top: compactRetroCI || standaloneCI && theme.retro ? 4 : 12, leading: 12, bottom: 12, trailing: 12) : block == .workItem && !expanded ? EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16) : compactSimulators ? SimulatorCompactLayout.tileInsets : MimicMetrics.cardInsets)
            .padding(.top, hasRetroCaption ? NativeRetro.titleHeight(theme.appearance) * textScale + (theme.appearance == .windows95 ? 3 : 0) : 0).frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
            // Content changes never give one collapsed tile a different height from its neighbours.
            .frame(height: expanded ? nil : MimicMetrics.collapsedCardHeight * (max(1, textScale)), alignment: .topLeading)
            .modifier(PanelCardBackground(block: block, cornerScale: compactTools ? textScale : 1,
                                          usesUsageCardFrame: inlineUsageHeader, hasRetroCaption: hasRetroCaption))
            .overlay(alignment: .top) {
                if hasRetroCaption {
                    let account = block == .ci ? (expanded ? model.ciPresentedState : model.ci).user.map { "@" + $0.username } : nil
                    NativeRetroTitle(block: block, title: block == .ai && expanded ? text("usage.title") : layout.title(block),
                                     expanded: expanded, detail: account) { open(block) }
                        .padding(theme.appearance == .windows95 ? EdgeInsets(top: 3, leading: 3, bottom: 0, trailing: 3) : EdgeInsets())
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius * (compactTools ? textScale : 1), style: .circular))
            .disabled(layout.removing).accessibilityHidden(layout.removing)
            .overlay {
                if layout.removing {
                    Button {
                        if layout.remove(block), model.expandedSection == block.section { model.expandedSection = nil }
                    } label: {
                        RoundedRectangle(cornerRadius: theme.cardRadius)
                            .fill(theme.color(.accent).opacity(0.001))
                            .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).strokeBorder(theme.color(.accent), lineWidth: 1.5))
                            .contentShape(RoundedRectangle(cornerRadius: theme.cardRadius))
                    }.buttonStyle(.plain).accessibilityLabel(text("panel.layout.remove") + ": " + layout.title(block))
                        .accessibilityIdentifier("panel.remove." + block.rawValue).mimicIconHelp(text("panel.layout.remove") + ": " + layout.title(block))
                }
            }
            .environment(\.mimicInsideSurface, true)
            .id(block.scrollID).accessibilityIdentifier("panel.block." + block.rawValue)
    }

    /// Reveal the profile's environment card and only add it after an explicit click.
    private func serviceEnvironment(for tool: ServiceTool) -> (present: Bool, open: () -> Void)? {
        guard let target = layout.customPanels.first(where: { $0.value.id == tool.source.panelID })?.key else { return nil }
        return (layout.layout.blocks.contains(target), {
            guard layout.layout.blocks.contains(target) || layout.add(target) else { return }
            if layout.expanded != target { open(target) }
            model.scrollPanel(to: target.scrollID)
        })
    }

    private func blockHeader(_ block: PanelBlockKind, expanded: Bool) -> some View {
        Button { open(block) } label: {
            HStack(alignment: .top, spacing: 6) {
                if block != .ai || !expanded {
                    Image(systemName: block.symbol).foregroundStyle(Color.primary).accessibilityHidden(true)
                }
                if block == .ai {
                    Text(expanded ? text("usage.title") : layout.title(block)).mimicFont(.heading, weight: .semibold)
                } else {
                    Text(layout.title(block))
                        .font(.system(size: (block == .simulators && !expanded ? 14 : MimicTheme.metric(.heading)) * textScale, weight: .semibold))
                        .lineLimit(2)
                }
                if block == .ci, let username = (expanded ? model.ciPresentedState : model.ci).user?.username {
                    Text("@" + username).mimicFont(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.tail).frame(maxWidth: 110, alignment: .leading).mimicHelp("@" + username)
                }
                Spacer(minLength: 0)

            }.frame(maxWidth: .infinity, minHeight: 20, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(RowButtonStyle(contentInsets: EdgeInsets(), showsHoverBackground: false))
            .background(PanelDragHeaderRegion()).accessibilityValue(disclosureValue(expanded))
    }
    private func editHeader(_ block: PanelBlockKind) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "line.3.horizontal").mimicHelp(text("panel.layout.drag.hint"))
                    .background(PanelDragHeaderRegion())
                Text(layout.title(block)).mimicFont(.heading).lineLimit(2)
                    .background(PanelDragHeaderRegion())
                Spacer(minLength: 0)
                Menu {
                    if !block.isMiniOnly {
                        Button(text("panel.layout.full")) { layout.edit(preserving: block) { try $0.resize(block, to: .full) } }
                        Button(text("panel.layout.mini")) { layout.edit(preserving: block) { try $0.resize(block, to: .mini) } }
                    }
                    Button(text("panel.layout.up")) { move(block, direction: -1) }
                        .disabled(!canMove(block, direction: -1))
                    Button(text("panel.layout.down")) { move(block, direction: 1) }
                        .disabled(!canMove(block, direction: 1))
                    Menu(text("panel.layout.replace")) {
                        ForEach(availableBlocks, id: \.self) { replacement in
                            Button(layout.title(replacement)) { layout.edit { try $0.replace(block, with: replacement) } }
                        }
                    }.disabled(availableBlocks.isEmpty)
                    Menu(text("panel.layout.join")) {
                        ForEach(joinRows) { row in
                            Button(row.blocks.map { layout.title($0) }.joined(separator: " · ")) {
                                join(block, rowID: row.id)
                            }.disabled(row.blocks.contains(block))
                        }
                    }.disabled(!joinRows.contains { !$0.blocks.contains(block) })
                    Button(text("panel.layout.remove")) { layout.edit { $0.remove(block) } }
                } label: { Image(systemName: "ellipsis").accessibilityLabel(text("panel.layout.edit")) }.menuStyle(.borderlessButton).fixedSize()
                    .mimicMenu("…", items: retroLayoutMenu(block))
                    .mimicIconHelp(text("panel.layout.edit"))
                    .background(PanelControlRegion())
            }
        }
    }
    private func emptySlot(_ cell: PanelGridCell) -> some View {
        Color.clear.frame(height: MimicMetrics.collapsedCardHeight * (max(1, textScale))).overlay {
            if layout.editing {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [4]))
                Menu {
                    ForEach(layout.catalog.filter { !layout.layout.blocks.contains($0) }, id: \.self) { block in
                        Button(layout.title(block)) { layout.edit(preserving: block) { try $0.add(block, size: .mini); try $0.move(block, to: cell.row, slot: cell.slot) } }
                    }
                } label: { Image(systemName: "plus") }.menuStyle(.borderlessButton).fixedSize().mimicActionHelp(text("panel.layout.add"), describing: true)
                    .mimicMenu("+", items: availableBlocks.map { block in .init(layout.title(block), id: block.rawValue, enabled: { layout.editing && !layout.layout.blocks.contains(block) }) { layout.edit(preserving: block) { try $0.add(block, size: .mini); try $0.move(block, to: cell.row, slot: cell.slot) } } })
            }
        }
    }
    // MARK: - Gesture geometry

    private var availableBlocks: [PanelBlockKind] { layout.catalog.filter { !layout.layout.blocks.contains($0) } }
    private var joinRows: [PanelLayoutRow] {
        layout.layout.rows.filter { $0.slots.count == 2 && $0.slots.contains(nil) }
    }
    private func join(_ block: PanelBlockKind, rowID: UUID) {
        guard layout.editing,
              let row = joinRows.first(where: { $0.id == rowID }), !row.blocks.contains(block),
              let slot = row.slots.firstIndex(of: nil) else { return }
        layout.edit(preserving: block) {
            try $0.resize(block, to: .mini)
            try $0.move(block, to: rowID, slot: slot)
        }
    }
    private func retroLayoutMenu(_ block: PanelBlockKind) -> [NativeRetroMenuEntry] {
        let enabled = { layout.editing && layout.layout.blocks.contains(block) }
        let replacements = availableBlocks.map { replacement in NativeRetroMenuEntry(layout.title(replacement), id: replacement.rawValue, enabled: { layout.editing && !layout.layout.blocks.contains(replacement) }) { layout.edit { try $0.replace(block, with: replacement) } } }
        let joins = joinRows.map { row in
            NativeRetroMenuEntry(row.blocks.map { layout.title($0) }.joined(separator: " · "), id: row.id.uuidString, enabled: { layout.editing && !row.blocks.contains(block) && layout.layout.rows.contains { $0.id == row.id && $0.slots.contains(nil) } }) {
                join(block, rowID: row.id)
            }
        }
        let resize: [NativeRetroMenuEntry] = block.isMiniOnly ? [] : [
            .init(text("panel.layout.full"), enabled: enabled) { layout.edit(preserving: block) { try $0.resize(block, to: .full) } },
            .init(text("panel.layout.mini"), enabled: enabled) { layout.edit(preserving: block) { try $0.resize(block, to: .mini) } }
        ]
        return resize + [
            .init(text("panel.layout.up"), enabled: { enabled() && canMove(block, direction: -1) }) { move(block, direction: -1) },
            .init(text("panel.layout.down"), enabled: { enabled() && canMove(block, direction: 1) }) { move(block, direction: 1) },
            .init(text("panel.layout.replace"), enabled: { enabled() && !replacements.isEmpty }, children: replacements),
            .init(text("panel.layout.join"), enabled: { enabled() && joinRows.contains { !$0.blocks.contains(block) } }, children: joins),
            .init(text("panel.layout.remove"), enabled: enabled) { layout.edit { $0.remove(block) } }
        ]
    }

    private func dragCandidate(_ point: CGPoint) -> PanelDragBridge.Candidate? {
        // The branch overlay owns the click even where its rows overlap cards.
        guard model.panelPage == .home, model.expandedSection != .branches, let cell = cells.first(where: { cell in
            guard let block = cell.block, frames[cell.id]?.contains(point) == true else { return false }
            return visibleExpansion == nil || visibleExpansion == block || rows.first(where: { $0.id == cell.row })?.blocks.contains(visibleExpansion!) != true
        }),
              let block = cell.block, layout.layout.blocks.contains(block) else { return nil }
        return .init(block: block)
    }
    private func lift(_ block: PanelBlockKind, at point: CGPoint) {
        let measured = frameStore.geometry
        guard let frame = measured.frames[block.rawValue], measured.rows == rows,
              let size = layout.layout.size(of: block) else { return }
        // Expanded rows and hidden empty halves need the first collapsed layout pass.
        let addsEmptyHalf = textScale > 1.2 && !layout.editing && rows.contains { $0.blocks == [.cleanup] }
        dragGeometry = visibleExpansion == nil && !addsEmptyHalf ? dropGeometry(frames: measured.frames) : nil
        dragSourceSize = size
        grabOffset = CGPoint(x: point.x - frame.minX, y: visibleExpansion == block ? min(point.y - frame.minY, 96) : point.y - frame.minY)
        if visibleExpansion == block && layout.layout.size(of: block) == .mini {
            grabOffset.x = min(grabOffset.x, (frame.width - 12) / 2)
        }
        dragPosition = point
        // Cards collapse to their actual design height; measurements replace this seed after layout.
        let width = frames.values.map(\.maxX).max() ?? 488
        let compactSize = CGSize(width: layout.layout.size(of: block) == .mini ? (width - MimicMetrics.large) / 2 : width, height: MimicMetrics.collapsedCardHeight)
        let anchorSize = visibleExpansion == block ? compactSize : frame.size
        grabAnchor = UnitPoint(x: min(1, max(0, grabOffset.x / max(1, anchorSize.width))), y: min(1, max(0, grabOffset.y / max(1, anchorSize.height))))
        initialGrabOffset = grabOffset
        dragMorph = nil; dragMorphPending = false; dragMorphScale = CGSize(width: 1, height: 1)
        dragPlaceholder = frame; lastDrop = nil
        layout.beginDrag(block)
    }

    private func dropGeometry(frames: [String: CGRect]) -> PanelDragGeometry {
        let measured = cells.compactMap { cell -> PanelDragGeometry.Cell? in
            guard cell.row != transientID, let frame = frames[cell.id], !frame.isEmpty else { return nil }
            return .init(row: cell.row, slot: cell.slot, frame: frame)
        }
        return PanelDragGeometry(rows: rows, cells: measured)
    }

    private func dragMoved(_ point: CGPoint, _ time: TimeInterval, _ visible: Bool) {
        guard let block = layout.dragging else { return }
        if dragPosition != point { dragPosition = point }
        if let dragMorph { dragMorphScale = dragMorph.scale(at: time) }
        let measured = frameStore.geometry
        if dragGeometry == nil {
            if measured.rows == rows, measured.dragging == block {
                dragGeometry = dropGeometry(frames: measured.frames)
            }
        }
        // Once a result is visible, dropping inside its outline accepts that same result.
        if visible, layout.dragAccepted, layout.dragChanged, measured.rows == rows,
           measured.frames[block.rawValue]?.contains(point) == true { return }
        let drop = visible ? dragGeometry?.drop(at: point, sourceSize: dragSourceSize, miniOnly: block.isMiniOnly) : nil
        guard drop != lastDrop else { return }
        lastDrop = drop
        let previousSize = layout.layout.size(of: block)
        withAnimation(policy.animation(.dragGeometry)) {
            if layout.previewDrag(at: drop?.target, size: drop?.size, miniSlot: drop?.miniSlot),
               let drop {
                dragMorphPending = previousSize != drop.size || dragMorphPending
            }
        }
    }

    /// The accepted placeholder is the only drag indicator and never participates in measurement.
    @ViewBuilder private var dragFeedback: some View {
        if layout.dragging != nil, layout.dragAccepted, let source = dragPlaceholder {
            RoundedRectangle(cornerRadius: theme.cardRadius).fill(Color.accentColor.opacity(0.07))
                .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [5])))
                .frame(width: source.width, height: source.height).offset(x: source.minX, y: source.minY)
                .allowsHitTesting(false).accessibilityHidden(true).zIndex(50)
        }
    }
    private func canMove(_ block: PanelBlockKind, direction: Int) -> Bool {
        let rows = layout.layout.rows
        guard let index = rows.firstIndex(where: { $0.blocks.contains(block) }) else { return false }
        return rows.indices.contains(index + direction)
    }
    private func move(_ block: PanelBlockKind, direction: Int) {
        guard canMove(block, direction: direction),
              let index = layout.layout.rows.firstIndex(where: { $0.blocks.contains(block) }) else { return }
        let target = direction < 0 ? index - 1 : index + 2
        guard target >= 0 else { return }
        let row = layout.layout.rows.indices.contains(target) ? layout.layout.rows[target].id : nil
        layout.edit(preserving: block) { try $0.move(block, before: row) }
    }
    private func open(_ block: PanelBlockKind) {
        guard block.supportsExpansion, !layout.editing, layout.dragging == nil else { return }
        if block == .builds, let record = model.builds.panelActivity, !record.status.isPending { model.showBuildResult(record.id); return }
        let policy = MimicMotionPolicy(source: .current, reduceMotion: model.motionSettings.nativeReduceMotion, multiplier: model.motionSettings.multiplier, retro: theme.retro)
        withAnimation(policy.moves ? policy.animation(.disclosure) : nil) { layout.open(block) }
        if block == .ci { model.clearCIInspection() }
        if block == .utils { model.selectedProjectTool = nil }
        if let section = block.section { model.expandedSection = layout.expanded == nil ? nil : section }
        if let generator = block.role?.generator { model.generatorKind = generator }
    }
    private func summary(_ block: PanelBlockKind) -> String {
        switch block {
        case .bootstrap: model.bootstrapRecord.map { text("status." + $0.status.rawValue) } ?? text("panel.ready")
        case .builds: model.builds.records.last.map { text("build.status." + $0.status.rawValue) } ?? text("panel.ready")
        case .ai: model.aiUsage.percentage
        case .simulators: model.simulators.first(where: \.isBooted)?.name ?? text("simulators.not.running")
        default: text("panel.open.tool")
        }
    }
    @ViewBuilder private func content(_ block: PanelBlockKind) -> some View {
        switch block {
        case .bootstrap: EmptyView()
        case .utils:
            ToolsDetailView(model: model)
        case .builds: BuildConfigurationView(model: model, builds: model.builds)
        case .ci, .uiTests, .qualityGates, .beta:
            if let inspection = model.ciInspection, inspection.checkout != model.project?.path {
                HStack {
                    Text(URL(fileURLWithPath: inspection.checkout).lastPathComponent).mimicFont(.caption).mimicHelp(inspection.checkout)
                    Spacer(minLength: 4)
                    Button(text("ci.compact.currentProject")) { model.clearCIInspection() }
                }
            }
            CISection(model: model, state: model.ciPresentedState, settings: model.ciSettings, launch: block == .ci && (model.ciInspection == nil || model.ciInspection?.checkout == model.project?.path) ? model.ciLaunch : nil, jenkins: model.jenkinsSettings, openSettings: { model.openSettings(group: .ci) }, showsHeader: false, presented: layout.expanded == block && !layout.editing && model.panelPage == .home && model.panelVisible, expanded: .constant(true))
        case .simulators: SimulatorCatalogContent(model: model)
        case .ai: AIUsageSection(model: model, usage: model.aiUsage, showsHeader: false)
        default:
            if let action = block.role?.localAction { ToolContent(model: model, action: action) }
        }
    }
}

// MARK: - Tile-local pointer feedback

/// Scroll-driven pointer crossings update one tile, without invalidating the grid or sibling content.
private struct PanelCardFeedback: ViewModifier {
    let enabled: Bool
    let lifted: Bool
    let morphScale: CGSize
    let grabAnchor: UnitPoint
    let policy: MimicMotionPolicy
    @State private var hovered = false
    func body(content: Content) -> some View {
        let hovering = enabled && hovered && !policy.retro
        // Shadow the clipped card itself; a solid backing leaks through its antialiased edge.
        content
        .shadow(color: .black.opacity(hovering && !lifted ? 0.10 : 0), radius: 5, y: 3)
        .shadow(color: .black.opacity(lifted && !policy.retro ? 0.18 : 0), radius: 12, y: 10)
        .scaleEffect(x: lifted && !policy.retro ? morphScale.width : 1, y: lifted && !policy.retro ? morphScale.height : 1, anchor: grabAnchor)
        // Scaling or reordering a hovered tile changes the hit test that triggered its hover.
        .scaleEffect(policy.moves && lifted ? 1.04 : 1, anchor: grabAnchor)
        .animation(policy.animation(.feedback), value: hovering)
        .animation(policy.animation(.feedback), value: lifted)
        .zIndex(lifted ? 100 : 0)
        .onHover { inside in
            guard hovered != inside else { return }
            hovered = inside
            FramePerformanceTrace.event("Panel hover changed")
        }
    }
}

extension PanelBlockKind {
    var section: PanelSection? {
        switch self {
        case .bootstrap: nil
        case .utils: .tool(.generation)
        case .builds: .builds
        case .ci, .uiTests, .qualityGates, .beta: .ci
        case .simulators: .simulators
        case .ai: .usage
        default: role?.localAction.map(PanelSection.tool)
        }
    }
    var remoteKind: RemoteCIKind? { switch self { case .uiTests: .uiTests; case .qualityGates: .qualityGates; case .beta: .beta; default: nil } }
    var scrollID: String { self == .bootstrap ? "section.bootstrap" : section?.scrollID ?? "panel.block." + rawValue }
    static func section(_ section: PanelSection?) -> Self? {
        switch section {
        case .builds: .builds
        case .ci: .ci
        case .simulators: .simulators
        case .usage: .ai
        case .tool(let action):
            switch action { case .generation, .fullCleanup, .derivedDataCleanup: .utils; case .localization: .localization; case .proto: .protocols; case .format: .format; default: nil }
        default: nil
        }
    }
}
