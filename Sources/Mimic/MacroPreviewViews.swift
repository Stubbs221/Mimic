//
//  MacroPreviewViews.swift
//  Mimic
//
//  Created by Василий Маслов on 15.11.2026.
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MimicCore

private extension MacroPreviewModel.Command {
    static func pin(_ operation: Operation, _ id: String, revision: UInt64) -> Self {
        Self(operation: operation, macroID: id, revision: revision)
    }
}

// MARK: - Launcher

struct MacroLauncherPreview: View {
    @ObservedObject var model: MacroPreviewModel
    var layoutSize: MacroLauncherTile.Size? = nil
    var source: ProjectContext? = nil
    @Environment(\.mimicTextScale) private var scale
    private var theme = MimicTheme()
    @State private var previewSize: MacroLauncherTile.Size = .mini
    @State private var editing = false
    @State private var editPage = 0
    @State private var catalogRoute: CatalogRoute?
    @State private var editorPinID: String?
    @State private var openRun = false
    @State private var reviewID: String?
    @State private var selected: String?
    @FocusState private var focus: String?

    private enum CatalogRoute: Identifiable {
        case catalog
        case edit(MacroPreviewModel.Entry)

        var id: String {
            switch self {
            case .catalog: "catalog"
            case .edit(let draft): "edit:" + draft.id
            }
        }
    }

    private var active: MacroPreviewModel.Run? { model.state.run.flatMap { $0.phase.active ? $0 : nil } }
    private var visibleRun: MacroPreviewModel.Run? { model.state.recoveryOnly ? model.state.run : active }
    private var size: MacroLauncherTile.Size { editing ? .wide : layoutSize ?? previewSize }

    var body: some View {
        GeometryReader { geometry in
            let width = max(0, geometry.size.width - 24)
            let columns = size.columns(fitting: Double(width))
            let minimumGap = CGFloat(size.gap)
            let edge = min(52, max(0, (width - minimumGap * CGFloat(columns - 1)) / CGFloat(columns)))
            let capacity = 2 * columns
            let lastPage = max(0, (model.state.pins.ids.count - 1) / capacity)
            let page = editing ? min(editPage, lastPage) : 0
            let tile = MacroLauncherTile(size: size, pins: model.state.pins,
                availableIDs: Set(model.state.entries.map(\.id)),
                active: active.map { .init(macroID: $0.macroID, runID: $0.id) }, contentWidth: Double(width), offset: page * capacity)
            let wrapsAction = scale >= 1.5 && width < 300
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text("Макросы").mimicFont(.body, weight: .semibold)
                        .lineLimit(1).layoutPriority(1)
                    Spacer(minLength: 2)
                    if !editing, !wrapsAction, let run = visibleRun { currentAction(run) }
                    if editing {
                        Button { moveSelected(-1, capacity: capacity) } label: { Image(systemName: "arrow.left").accessibilityLabel("Переместить раньше") }
                            .mimicActionHelp(selected == nil ? "Выберите макрос для перемещения" : "Переместить закрепление раньше", describing: true)
                        Button { moveSelected(1, capacity: capacity) } label: { Image(systemName: "arrow.right").accessibilityLabel("Переместить позже") }
                            .mimicActionHelp(selected == nil ? "Выберите макрос для перемещения" : "Переместить закрепление позже", describing: true)
                        Button {
                            guard let id = selected else { return }
                            model.apply(.pin(.unpin, id, revision: model.state.pins.revision)); selected = nil
                        } label: { Image(systemName: "pin.slash").accessibilityLabel("Открепить") }
                        .disabled(selected == nil)
                        .mimicActionHelp(selected == nil ? "Выберите макрос, чтобы открепить его" : "Убрать макрос из сетки", describing: true)
                        if lastPage > 0 {
                            Button("\(page + 1)/\(lastPage + 1)") { editPage = (page + 1) % (lastPage + 1); selected = nil }
                                .accessibilityLabel("Следующая страница закреплений")
                                .mimicActionHelp("Показать следующую страницу закреплений", describing: true)
                        }
                    }
                    Menu {
                        if !model.state.recoveryOnly {
                            Button("Каталог макросов") { catalogRoute = .catalog }
                            if layoutSize == nil {
                                Button(previewSize == .mini ? "Широкая плитка" : "Плитка Mini") {
                                    previewSize = previewSize == .mini ? .wide : .mini
                                    editing = false
                                }
                            }
                            Button(editing ? "Готово" : "Настроить закрепления") {
                                editing.toggle(); selected = nil; editPage = 0
                            }
                        }
                        if let run = model.state.run, model.state.recoveryOnly || !run.phase.active {
                            Button(run.phase.active ? "Ход запуска" : "Результат запуска") { openRun = true }
                        }
                    } label: { Image(systemName: "ellipsis").accessibilityLabel("Меню макросов") }
                    .menuStyle(.borderlessButton)
                    .mimicMenu("…", items: launcherMenu)
                    .fixedSize()
                    .mimicActionHelp("Открыть меню макросов", describing: true)
                }
                .frame(height: 18 * max(1, scale))
                .accessibilityIdentifier("macro.preview.header")
                if !editing, wrapsAction, let run = visibleRun {
                    HStack(spacing: 6) {
                        currentAction(run)
                        Spacer(minLength: 0)
                    }.padding(.vertical, 2)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(edge), spacing: minimumGap), count: columns),
                          alignment: .leading, spacing: minimumGap) {
                    ForEach(Array(tile.slots.enumerated()), id: \.offset) { _, slot in square(slot, edge: edge) }
                }
                .padding(.top, MimicTheme.metric(.spaceSmall))
                Spacer(minLength: 0)
                if !editing, let run = visibleRun {
                    MacroStageStrip(run: run) { openRun = true }
                }
            }
            .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 4)
        }
        .frame(maxWidth: layoutSize == nil && size == .mini ? 258 : .infinity)
        .frame(height: MimicMetrics.collapsedCardHeight * max(1, scale))
        .background(theme.color(.surface), in: RoundedRectangle(cornerRadius: theme.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).strokeBorder(theme.color(.line)).allowsHitTesting(false))
        .mimicPopover(isPresented: $openRun, width: 340, keepsPresentationOnThemeChange: true) {
            MacroPreviewRunView(model: model, close: { openRun = false })
        }
        .sheet(item: $catalogRoute, onDismiss: restoreEditorPinFocus) { route in
            switch route {
            case .catalog:
                MacroPreviewCatalog(model: model, source: source)
            case .edit(let draft):
                MacroPreviewEditor(model: model, draft: draft) { _ in catalogRoute = nil }
            }
        }
        .onChange(of: model.state.recoveryOnly) { _, recoveryOnly in
            if recoveryOnly { catalogRoute = nil; reviewID = nil; editing = false; selected = nil }
        }
    }

    private var launcherMenu: [NativeRetroMenuEntry] {
        if model.state.recoveryOnly {
            return [.init(active == nil ? "Результат запуска" : "Ход запуска") { openRun = true }]
        }
        var entries = [NativeRetroMenuEntry("Каталог макросов") { catalogRoute = .catalog }]
        if layoutSize == nil {
            entries.append(.init(previewSize == .mini ? "Широкая плитка" : "Плитка Mini") {
                previewSize = previewSize == .mini ? .wide : .mini
                editing = false
            })
        }
        entries.append(.init(editing ? "Готово" : "Настроить закрепления") {
            editing.toggle(); selected = nil; editPage = 0
        })
        if let run = model.state.run, !run.phase.active {
            entries.append(.init("Результат запуска") { openRun = true })
        }
        return entries
    }

    @ViewBuilder private func currentAction(_ run: MacroPreviewModel.Run) -> some View {
        Button { openRun = true } label: {
            Text(run.actionTitle).lineLimit(1)
                .mimicFont(.caption, weight: .semibold)
                .mimicForeground(run.phase == .working ? .accent : .warning)
        }
        .buttonStyle(.plain).mimicActionHelp(run.stageHelp, describing: true)
        .accessibilityLabel(run.actionTitle)
        .accessibilityIdentifier("macro.preview.current-action")
        Text("\(run.completedStages)/\(run.nodes.count)").mimicFont(.caption)
            .mimicForeground(.muted).fixedSize().accessibilityHidden(true)
    }

    @ViewBuilder private func square(_ slot: MacroLauncherTile.Slot, edge: CGFloat) -> some View {
        switch slot {
        case .add:
          if !model.state.recoveryOnly {
            Button { catalogRoute = .catalog } label: {
                Image(systemName: "plus").frame(width: edge, height: edge)
                    .background(theme.color(.paper), in: RoundedRectangle(cornerRadius: theme.retro ? 0 : 9))
                    .overlay(RoundedRectangle(cornerRadius: theme.retro ? 0 : 9).strokeBorder(theme.color(.line)))
            }.buttonStyle(.plain).accessibilityLabel("Добавить макрос").mimicActionHelp("Открыть каталог макросов", describing: true)
          }
        case let .macro(id, available, runID):
            let entry = model.entry(id)
            let title = entry?.title ?? (visibleRun?.macroID == id ? visibleRun?.title : nil) ?? "Закреплённый макрос недоступен"
            let tooltip = runID == nil ? title : [title, active?.stageHelp].compactMap { $0 }.joined(separator: " · ")
            let pin = Button {
                if editing { selected = id }
                else if runID != nil || model.state.recoveryOnly { openRun = true }
                else if available, let entry { activate(entry) }
            } label: {
                MacroPreviewSquare(appearance: entry?.appearance ?? .standard, edge: edge, active: runID != nil)
                    .opacity(available || runID != nil ? 1 : 0.45)
                    .overlay(RoundedRectangle(cornerRadius: theme.retro ? 0 : 9).strokeBorder(theme.color(.accent).opacity(selected == id && focus != id ? 1 : 0), lineWidth: 2))
                    .mimicFocusOutline(focus == id, cornerRadius: 9)
            }
            .buttonStyle(MacroSquareButtonStyle(edge: edge))
            .focusable(available || runID != nil || editing)
            .focused($focus, equals: id)
            .focusEffectDisabled()
            .mimicActionHelp(tooltip, describing: runID != nil, focused: focus == id, tracksLocalPointer: true)
            .accessibilityLabel((runID != nil ? "Управлять: " : editing ? "Выбрать: " : "") + title)
            .accessibilityIdentifier("macro.preview.pin." + id)
            .contextMenu {
                if !model.state.recoveryOnly, available, let entry {
                    Button(entry.canEditInPlace ? "Изменить" : "Создать копию") { editPinned(entry) }
                }
                if !model.state.recoveryOnly, model.setAlwaysOnWindow != nil, available || runID != nil {
                    Toggle("Всегда сверху", isOn: macroAlwaysOnBinding(model, macroID: id, source: source))
                }
            }
            .mimicPopover(isPresented: Binding(get: { reviewID == id }, set: { shown in
                if !shown && reviewID == id { reviewID = nil; focus = id }
            }), width: 340, keepsPresentationOnThemeChange: true) {
                if let entry { review(entry) }
            }
            // Drag and drop should participate in hit testing only when rearranging pins.
            if editing {
                pin.onDrag {
                    selected = id
                    return NSItemProvider(object: id as NSString)
                }
                .dropDestination(for: String.self) { items, _ in
                    guard let source = items.first else { return false }
                    return move(source, before: id)
                }
            } else {
                pin
            }
        }
    }

    private func activate(_ entry: MacroPreviewModel.Entry) {
        if model.activatePin(entry, source: source) == .review { reviewID = entry.id }
    }

    private func editPinned(_ entry: MacroPreviewModel.Entry) {
        editorPinID = entry.id
        reviewID = nil
        catalogRoute = .edit(entry.canEditInPlace ? entry : entry.editingCopy())
    }

    private func restoreEditorPinFocus() {
        if let editorPinID { focus = editorPinID }
        editorPinID = nil
    }

    private func review(_ entry: MacroPreviewModel.Entry) -> some View {
        MacroPreviewReview(model: model, entry: entry, source: source, close: {
            reviewID = nil; focus = entry.id
        }) {
            reviewID = nil
            focus = entry.id
            if model.state.run != nil { openRun = true }
        }
    }

    private func moveSelected(_ amount: Int, capacity: Int) {
        guard let id = selected, let index = model.state.pins.ids.firstIndex(of: id),
              model.state.pins.ids.indices.contains(index + amount) else { return }
        var ids = model.state.pins.ids
        ids.swapAt(index, index + amount)
        model.apply(.init(operation: .reorder, pins: ids, revision: model.state.pins.revision))
        editPage = (index + amount) / capacity
    }

    private func move(_ source: String, before target: String) -> Bool {
        var ids = model.state.pins.ids
        guard source != target, let from = ids.firstIndex(of: source), let to = ids.firstIndex(of: target) else { return false }
        ids.remove(at: from)
        ids.insert(source, at: to)
        model.apply(.init(operation: .reorder, pins: ids, revision: model.state.pins.revision))
        selected = source
        return true
    }
}

// MARK: - Macro stages

/// Each segment represents a confirmed step or its current state, regardless of elapsed time.
private struct MacroStageStrip: View {
    let run: MacroPreviewModel.Run
    let open: () -> Void
    @Environment(\.mimicTextScale) private var scale
    @FocusState private var focused: Bool
    private var theme = MimicTheme()

    private var progressDescription: String { "Завершено \(run.completedStages) из \(run.nodes.count)" }

    var body: some View {
        Button(action: open) {
            segments
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .overlay {
                    if focused { RoundedRectangle(cornerRadius: 3).strokeBorder(theme.color(.accent), lineWidth: 2) }
                }
        }
        .buttonStyle(.plain)
        .focused($focused)
        .mimicActionHelp("Открыть ход запуска · " + run.stageHelp, describing: true, focused: focused)
        .accessibilityLabel(run.actionTitle + ". " + progressDescription)
        .accessibilityIdentifier("macro.preview.progress")
    }

    private var segments: some View {
        HStack(spacing: 4) {
            ForEach(run.nodes.indices, id: \.self) { index in
                let role = color(for: index)
                let shape = RoundedRectangle(cornerRadius: theme.retro ? 0 : 3)
                shape.fill(theme.color(role))
                    .overlay(shape.strokeBorder(theme.color(.line).opacity(role == .paper ? 1 : 0)))
            }
        }
        .frame(height: 6 * max(1, scale))
    }

    private func color(for index: Int) -> PanelColorRole {
        if index < run.completedStages { return .success }
        guard index == run.step else { return run.stopsAfterReconciliation == true ? .muted : .paper }
        switch run.phase {
        case .working: return .accent
        case .conflict, .push, .interrupted: return .warning
        case .failed: return .error
        case .cancelled: return .muted
        case .accepted, .completed: return .paper
        }
    }
}

struct MacroSquareButtonStyle: ButtonStyle {
    let edge: CGFloat
    private var theme = MimicTheme()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.retro ? 0 : 9)
        return configuration.label
            .frame(width: edge, height: edge)
            .contentShape(Rectangle())
            .modifier(MacroPinHoverFeedback(shape: shape))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion && !theme.retro ? 0.99 : 1)
    }
}

struct MacroPreviewSquare: View {
    let appearance: MacroLauncherAppearance
    let edge: CGFloat
    var active = false
    /// A non-nil value selects the opaque enamel finish used on the black notch carousel.
    var enamelHighlight: Bool?
    var cornerRadius: CGFloat?
    private var theme = MimicTheme()
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius ?? (theme.retro ? 0 : 9))
        Text(appearance.emoji).font(.system(size: edge * 0.53)).frame(width: edge, height: edge)
            .background {
                if let enamelHighlight {
                    let enamel = MacroIslandEnamel(appearance.tone)
                    shape.fill(LinearGradient(colors: [Color(nsColor: NativeRetro.rgb(enamelHighlight ? enamel.hover : enamel.top)),
                                                       Color(nsColor: NativeRetro.rgb(enamel.bottom))],
                                              startPoint: .top, endPoint: .bottom))
                        .overlay {
                            shape.strokeBorder(Color(nsColor: NativeRetro.rgb(enamel.rim)).opacity(enamelHighlight ? 0.70 : 0.48),
                                               lineWidth: 1)
                        }
                } else {
                    shape.fill(fill)
                }
            }
            .overlay(alignment: .topTrailing) {
                if active {
                    Image(systemName: "play.fill").font(.system(size: 8)).frame(width: 16, height: 16)
                        .foregroundStyle(theme.color(.onAccent)).background(theme.color(.ink), in: Circle())
                }
            }.accessibilityHidden(true)
    }

    private var fill: Color {
        let hex = appearance.tone.previewRGB
        let base = Color(red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
        return scheme == .dark && !theme.retro ? base.opacity(0.70) : base
    }
}

/// Maps the saved launcher tones to the enamel palette for a pure-black background.
private struct MacroIslandEnamel {
    let top: Int
    let bottom: Int
    let hover: Int
    let rim: Int

    init(_ tone: MacroLauncherAppearance.Tone) {
        (top, bottom, hover, rim) = switch tone {
        case .lavender: (0x9372ff, 0x6d4cf1, 0xae95ff, 0xddd4ff)
        case .teal: (0x57ddcd, 0x20bcaf, 0x76f0de, 0xbdfff2)
        case .amber: (0xffd76b, 0xffb942, 0xffe797, 0xfff4c3)
        case .blue: (0x83bbff, 0x4b8ff2, 0xa4ceff, 0xd6e8ff)
        case .rose: (0xff8faf, 0xe85988, 0xffabc3, 0xffd0df)
        case .olive: (0xc4dc65, 0x93b83d, 0xd5eb8d, 0xeef8bf)
        case .peach: (0xffab82, 0xf68054, 0xffc1a2, 0xffdfca)
        case .green: (0x89dc7a, 0x52b84e, 0xa9ee9b, 0xd6ffc9)
        case .indigo: (0x8c9aff, 0x5b6fe9, 0xa9b5ff, 0xd9e0ff)
        case .pink: (0xf78bda, 0xde53b6, 0xffa8e6, 0xffcff1)
        }
    }
}

// MARK: - Catalog and editor

struct MacroPreviewCatalog: View {
    @ObservedObject var model: MacroPreviewModel
    var source: ProjectContext? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var weekly = false
    @State private var query = ""
    @State private var selected: String?
    @State private var draft: MacroPreviewModel.Entry?
    @State private var reviewed: MacroPreviewModel.Entry?
    @State private var historyEntry: MacroPreviewModel.Entry?
    private var theme = MimicTheme()

    private var entries: [MacroPreviewModel.Entry] {
        let all = model.state.entries.filter { (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)) && (!weekly || $0.weekly > 0) }
        if !weekly { return all.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending } }
        return Array(all.sorted {
            if $0.weekly != $1.weekly { return $0.weekly > $1.weekly }
            if $0.stars != $1.stars { return $0.stars > $1.stars }
            return $0.id < $1.id
        }.prefix(10))
    }

    @ViewBuilder var body: some View {
        if let draft {
            // The status-item panel keeps a single AppKit sheet throughout the catalog flow.
            MacroPreviewEditor(model: model, draft: draft) { saved in
                if saved {
                    selected = draft.id
                    weekly = false
                    query = ""
                }
                self.draft = nil
            }
        } else if let reviewed {
            MacroPreviewReview(model: model, entry: reviewed, source: source) { dismiss() }
        } else if let historyEntry {
            VStack(alignment: .leading, spacing: 8) {
                Text(historyEntry.title).mimicFont(.heading)
                MacroRunHistory(model: model, macroID: historyEntry.id)
                Button("Назад") { self.historyEntry = nil }.keyboardShortcut(.cancelAction)
            }
            .padding(12).frame(width: 340, alignment: .leading)
            .background(theme.color(.surface))
        } else {
            catalog
        }
    }

    private var catalog: some View {
        let visible = entries
        let current = visible.first(where: { $0.id == selected }) ?? visible.first
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Макросы").mimicFont(.heading)
                    Text(model.state.live ? "Локальный каталог профиля" : "DemoApp · имитация каталога профиля")
                        .mimicFont(.caption).mimicForeground(.muted)
                }
                Spacer()
                Button("Создать макрос") {
                    draft = .init(id: UUID().uuidString, revision: 0, title: "", author: MacroPreviewModel.user,
                                  editable: true, appearance: .standard, nodes: [], stars: 0, weekly: 0)
                }.buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
                Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 8) {
                Button("Все макросы") { weekly = false }.disabled(!weekly)
                Button("Топ недели") { weekly = true }.disabled(weekly)
                Spacer()
                TextField("Найти макрос", text: $query).mimicInput().frame(width: 220)
            }
            HStack(alignment: .top, spacing: 12) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(visible) { item in row(item, current: current?.id) }
                        if visible.isEmpty { Text("Макросы не найдены").mimicForeground(.muted) }
                    }
                }.frame(maxWidth: .infinity)
                if let current { detail(current) }
            }
            if let message = model.state.message { Text(message).mimicForeground(.warning) }
        }
        .padding(12).frame(minWidth: 840, minHeight: 407, alignment: .topLeading)
        .background(theme.color(.paper))
        .onAppear { model.refreshCatalog() }
    }

    private func row(_ item: MacroPreviewModel.Entry, current: String?) -> some View {
        let isSelected = current == item.id
        return HStack {
            HStack {
                MacroPreviewSquare(appearance: item.appearance, edge: 24)
                VStack(alignment: .leading) {
                    Text(item.title).mimicFont(.body, weight: .semibold).lineLimit(2)
                    Text(item.author).mimicFont(.caption).mimicForeground(.muted)
                }
                Spacer(minLength: 0)
                if weekly { Text("+\(item.weekly)").mimicFont(.caption).mimicForeground(.accent) }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            star(item, current: current)
        }
        .padding(8)
        // The selection button covers the full row. The foreground star remains independently interactive.
        .background {
            Button { selected = item.id } label: {
                RoundedRectangle(cornerRadius: 10)
                    .fill(theme.color(isSelected ? .accentSoft : .surface))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.title + ", " + item.author)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilitySortPriority(1)
        }
    }

    private func star(_ item: MacroPreviewModel.Entry, current: String?) -> some View {
        let label = (item.starred ? "Снять звезду: " : "Поставить звезду: ") + item.title
        // Size the count using the larger of its two values, including transitions such as 9 → 10.
        let fullCount = item.starred ? item.stars : min(item.stars, Int.max - 1) + 1
        return Button {
            selected = current
            model.apply(.init(operation: .star, macroID: item.id, starred: !item.starred))
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "star").hidden()
                    .overlay { Image(systemName: item.starred ? "star.fill" : "star") }
                Text(String(fullCount)).hidden()
                    .overlay { Text(String(item.stars)) }
                    .monospacedDigit()
            }
        }
        .accessibilityLabel(label)
        .accessibilityValue(String(item.stars))
        .mimicIconHelp(label)
    }

    private func detail(_ item: MacroPreviewModel.Entry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.title).mimicFont(.heading)
            Text(item.author + " · " + String(item.weekly) + " за 7 дней").mimicForeground(.muted)
            Text(model.state.catalogueDescription(for: item) ?? item.nodes.map(\.title).joined(separator: " → "))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("К запуску") { reviewed = item }.disabled(model.state.run?.phase.active == true)
                    .buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
                    .mimicActionHelp(model.state.run?.phase.active == true ? "Сначала завершите текущий макрос" : "Проверить этапы перед запуском", describing: true)
                if item.canEditInPlace {
                    Button("Изменить") { draft = item }
                        .accessibilityIdentifier("macro.catalog.edit")
                }
                actionsMenu(item)
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .topLeading)
        .background(theme.color(.surface), in: RoundedRectangle(cornerRadius: theme.retro ? 0 : 12))
    }

    private func actionsMenu(_ item: MacroPreviewModel.Entry) -> some View {
        let pinned = model.state.pins.ids.contains(item.id)
        var actions: [NativeRetroMenuEntry] = [
            .init("История запусков") { historyEntry = item },
            .init(pinned ? "Открепить" : "Закрепить") {
                let pins = model.state.pins
                model.apply(.pin(pins.ids.contains(item.id) ? .unpin : .pin, item.id, revision: pins.revision))
            },
            .init("Создать копию") { draft = item.editingCopy() }
        ]
        if model.isTemplateCustomized(item.id) {
            actions.append(.init("Восстановить шаблон профиля") { model.resetTemplate(item) })
        }
        if item.editable { actions.append(.init("В архив") { model.archive(item) }) }
        return Menu {
            ForEach(actions, id: \.id) { action in Button(action.title, action: action.action) }
        } label: {
            Image(systemName: "ellipsis").frame(width: 20, height: 28).contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .mimicMenu("…", items: actions)
        .frame(width: theme.retro ? 30 : nil)
        .mimicIconHelp("Действия макроса")
        .accessibilityLabel("Действия макроса")
        .accessibilityIdentifier("macro.catalog.actions")
    }
}

struct MacroPreviewEditor: View {
    @ObservedObject var model: MacroPreviewModel
    @State private var draft: MacroPreviewModel.Entry
    let close: (Bool) -> Void
    @State private var selected: UUID?
    @State private var drag: Drag?
    @State private var canvasExtent: CGSize = .zero
    @StateObject private var viewport = MacroEditorViewport()
    @State private var appearanceOpen = false
    @State private var emojiRequest: UUID?
    @FocusState private var appearanceFocused: Bool
    @State private var saveError: String?
    @State private var testSearch = ""
    @State private var testTexts: [UUID: String] = [:]
    private var theme = MimicTheme()

    private struct Drag {
        let id: UUID
        let center: CGPoint
    }

    init(model: MacroPreviewModel, draft: MacroPreviewModel.Entry, close: @escaping (Bool) -> Void) {
        self.model = model
        self.close = close
        var draft = draft
        if draft.canvasLayoutVersion == nil {
            for index in draft.nodes.indices {
                let center = MacroEditorGraphLayout.center(of: draft.nodes[index], at: index, legacy: true)
                MacroEditorGraphLayout.setCenter(center, of: &draft.nodes[index], at: index)
            }
            draft.canvasLayoutVersion = MacroEditorGraphLayout.layoutVersion
        }
        _draft = State(initialValue: draft)
        _selected = State(initialValue: draft.nodes.first(where: { $0.step == .bootstrap })?.id ?? draft.nodes.first?.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MimicTheme.metric(.spaceMedium)) {
            HStack(spacing: 8) {
                TextField("Название макроса", text: $draft.title).mimicInput().mimicFont(.heading)
                appearanceButton
                Button("Отмена") { close(false) }.keyboardShortcut(.cancelAction)
                Button(draft.revision == 0 ? "Опубликовать" : "Сохранить", action: save)
                    .buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
                    .accessibilityIdentifier("macro.editor.save")
            }
            if !model.state.live { Text("Редактор macOS · DemoApp").mimicFont(.caption).mimicForeground(.muted) }
            if draft.isProfileTemplate { Text("Изменения шаблона сохраняются на этом Mac.").mimicFont(.caption).mimicForeground(.muted) }
            HStack(spacing: 8) {
                insert(at: draft.nodes.count, label: "Добавить шаг")
                Text("Шагов: \(draft.nodes.count)").mimicFont(.caption).mimicForeground(.muted)
            }
            graphViewport

            if let index = draft.nodes.firstIndex(where: { $0.id == selected }) {
                parameters(at: index)
            }
            if let saveError {
                Text(saveError).mimicFont(.caption).mimicForeground(.warning)
            }
        }
        .padding(12).frame(minWidth: 520, idealWidth: 860, maxWidth: 860, alignment: .leading)
        .background(theme.color(.paper))
        .background(MacroEditorEscape(close: escape))
        .background {
            MacroEditorEmojiInput(request: emojiRequest, insert: receiveSystemEmoji, cancel: finishSystemEmoji)
                .frame(width: 1, height: 1)
                .accessibilityHidden(true)
        }
    }

    // MARK: - Appearance

    private var appearanceButton: some View {
        Button { setAppearanceOpen(!appearanceOpen) } label: {
            MacroPreviewSquare(appearance: draft.appearance, edge: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable()
        .focused($appearanceFocused)
        .focusEffectDisabled()
        .mimicFocusOutline(appearanceFocused, cornerRadius: 9)
        .accessibilityLabel("Оформление макроса")
        .accessibilityValue(draft.appearance.emoji + ", " + draft.appearance.tone.previewTitle)
        .accessibilityIdentifier("macro.editor.appearance")
        .mimicPopover(isPresented: Binding(get: { appearanceOpen }, set: setAppearanceOpen),
                      width: MacroEditorAppearancePicker.width, contentOwnsScrolling: true) {
            MacroEditorAppearancePicker(appearance: $draft.appearance) {
                appearanceFocused = false
                emojiRequest = UUID()
                setAppearanceOpen(false)
            }
        }
    }

    private func setAppearanceOpen(_ shown: Bool) {
        appearanceOpen = shown
        if shown { appearanceFocused = false }
        else { restoreAppearanceFocus() }
    }

    private func restoreAppearanceFocus() {
        DispatchQueue.main.async {
            if !appearanceOpen && emojiRequest == nil { appearanceFocused = true }
        }
    }

    private func receiveSystemEmoji(_ emoji: String) {
        guard emojiRequest != nil,
              let appearance = try? MacroLauncherAppearance(emoji: emoji, tone: draft.appearance.tone) else { return }
        draft.appearance = appearance
        finishSystemEmoji()
    }

    private func finishSystemEmoji() {
        guard emojiRequest != nil else { return }
        emojiRequest = nil
        restoreAppearanceFocus()
    }

    private func escape() {
        if appearanceOpen { setAppearanceOpen(false) }
        else if emojiRequest != nil { finishSystemEmoji() }
        else { close(false) }
    }

    // MARK: - Canvas

    private var graphViewport: some View {
        let graph = MacroEditorGraphLayout(centers: draft.nodes.indices.map(point))
        let height: CGFloat = 360
        let margin = MacroEditorGraphLayout.workspaceMargin
        let initialOrigin = graph.bounds.map { CGPoint(x: $0.minX - 39, y: $0.minY - 24) } ?? .zero
        return GeometryReader { geometry in
            ScrollView([.horizontal, .vertical]) {
                canvas(graph)
                    .frame(width: max(geometry.size.width, graph.size.width, canvasExtent.width) + 2 * margin,
                           height: max(height, graph.size.height, canvasExtent.height) + 2 * margin)
                    .background {
                        MacroEditorScrollAttachment(viewport: viewport, initialOrigin: boardPoint(initialOrigin))
                            .accessibilityHidden(true)
                    }
            }
            .scrollIndicators(.hidden)
            .accessibilityIdentifier("macro.editor.canvas")
        }
        .frame(height: height)
        .background {
            MacroEditorGrid(viewport: viewport).allowsHitTesting(false).accessibilityHidden(true)
        }
        .onChange(of: graph.size, initial: true) { _, size in
            // Keep the viewport stable when its rightmost or bottommost step moves inward.
            canvasExtent = CGSize(width: max(canvasExtent.width, size.width), height: max(canvasExtent.height, size.height))
        }
        .clipShape(RoundedRectangle(cornerRadius: theme.retro ? 0 : 10))
        .overlay(alignment: .topLeading) {
            if draft.nodes.isEmpty {
                Text("Добавьте первый шаг макроса.").mimicFont(.caption).mimicForeground(.muted)
                    .padding(12).allowsHitTesting(false)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: theme.retro ? 0 : 10).strokeBorder(theme.color(.line)).allowsHitTesting(false)
        }
        .overlay(alignment: .bottomTrailing) {
            canvasControls(for: graph)
                .padding(8)
        }
    }

    private func canvasControls(for graph: MacroEditorGraphLayout) -> some View {
        let center = graph.bounds.map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero
        let shape = RoundedRectangle(cornerRadius: theme.retro ? 0 : 10)
        return HStack(spacing: 2) {
            MimicChromeIconButton(symbol: "viewfinder", label: "Центрировать граф", identifier: "macro.editor.canvas.center") {
                viewport.center(on: boardPoint(center))
            }
            MimicChromeIconButton(symbol: "minus.magnifyingglass", label: "Уменьшить масштаб",
                                  identifier: "macro.editor.canvas.zoom-out", action: viewport.zoomOut)
                .disabled(!viewport.canZoomOut)
            MimicChromeIconButton(symbol: "plus.magnifyingglass", label: "Увеличить масштаб",
                                  identifier: "macro.editor.canvas.zoom-in", action: viewport.zoomIn)
                .disabled(!viewport.canZoomIn)
        }
        .padding(3)
        .background(theme.color(.surface), in: shape)
        .overlay { shape.strokeBorder(theme.color(.line)).allowsHitTesting(false) }
    }

    private func boardPoint(_ point: CGPoint) -> CGPoint {
        let margin = MacroEditorGraphLayout.workspaceMargin
        return CGPoint(x: point.x + margin, y: point.y + margin)
    }

    private func canvas(_ graph: MacroEditorGraphLayout) -> some View {
        ZStack(alignment: .topLeading) {
            Path { path in
                for connection in graph.connections {
                    for segment in connection.segments + connection.arrow {
                        path.move(to: boardPoint(segment.start))
                        path.addLine(to: boardPoint(segment.end))
                    }
                }
            }
            .stroke(theme.color(.accent), style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
            .accessibilityHidden(true).allowsHitTesting(false)

            ForEach(Array(draft.nodes.enumerated()), id: \.element.id) { index, node in
                Button { selected = node.id } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(index + 1). \(node.title)").mimicFont(.body, weight: .semibold).lineLimit(2)
                        Text(node.askAtLaunch ? "При запуске" : node.detail)
                            .mimicFont(.caption).mimicForeground(.muted).lineLimit(1)
                    }
                    .padding(8)
                    .frame(width: MacroEditorGraphLayout.cardSize.width, height: MacroEditorGraphLayout.cardSize.height,
                           alignment: .leading)
                    .background(theme.color(selected == node.id ? .accentSoft : .surface), in: RoundedRectangle(cornerRadius: theme.retro ? 0 : 10))
                    .overlay(RoundedRectangle(cornerRadius: theme.retro ? 0 : 10).strokeBorder(theme.color(.line)).allowsHitTesting(false))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected == node.id ? .isSelected : [])
                .accessibilityIdentifier("macro.editor.step." + node.id.uuidString)
                .overlay {
                    MacroEditorCardPointer(click: { selected = node.id }, move: { delta, finished in
                        moveNode(node.id, by: delta, finished: finished)
                    })
                    .accessibilityHidden(true)
                }
                .position(boardPoint(point(index)))
                .zIndex(drag?.id == node.id ? 1 : 0)
            }

            ForEach(graph.connections.indices, id: \.self) { index in
                let frame = graph.connections[index].insertFrame
                insert(at: index + 1, label: "Вставить шаг после \(draft.nodes[index].title)", compact: true)
                    .position(boardPoint(CGPoint(x: frame.midX, y: frame.midY)))
            }
        }
    }

    private func point(_ index: Int) -> CGPoint {
        let node = draft.nodes[index]
        if let drag, drag.id == node.id { return drag.center }
        return MacroEditorGraphLayout.center(of: node, at: index)
    }

    private func moveNode(_ id: UUID, by delta: CGSize, finished: Bool) {
        guard let index = draft.nodes.firstIndex(where: { $0.id == id }) else { return }
        let start = MacroEditorGraphLayout.center(of: draft.nodes[index], at: index)
        let center = MacroEditorGraphLayout.bounded(CGPoint(x: start.x + delta.width, y: start.y + delta.height))
        selected = id
        if finished {
            MacroEditorGraphLayout.setCenter(center, of: &draft.nodes[index], at: index)
            drag = nil
        } else {
            drag = Drag(id: id, center: center)
        }
    }

    private var savedCenters: [UUID: CGPoint] {
        Dictionary(uniqueKeysWithValues: draft.nodes.enumerated().map {
            ($0.element.id, MacroEditorGraphLayout.center(of: $0.element, at: $0.offset))
        })
    }

    private func insertNode(_ node: MacroPreviewModel.Node, at index: Int) {
        let center = MacroEditorGraphLayout.insertionCenter(at: index, among: draft.nodes.indices.map(point))
        var centers = savedCenters
        centers[node.id] = center
        draft.nodes.insert(node, at: index)
        MacroEditorGraphLayout.rebaseCenters(in: &draft.nodes, from: centers)
        selected = node.id
    }

    // MARK: - Step parameters

    private func parameters(at index: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(draft.nodes[index].title + " · параметры").mimicFont(.body, weight: .semibold)
                Spacer()
                Button("Удалить шаг", role: .destructive) {
                    let centers = savedCenters
                    draft.nodes.remove(at: index)
                    MacroEditorGraphLayout.rebaseCenters(in: &draft.nodes, from: centers)
                    selected = draft.nodes.isEmpty ? nil : draft.nodes[min(index, draft.nodes.count - 1)].id
                }
            }
            if draft.nodes[index].step == .buildIOS, let preset = model.state.iosBuildPreset {
                Text("\(preset.scheme) · \(preset.configuration) · iOS Simulator").mimicForeground(.muted)
            } else if draft.nodes[index].step == .rebase && model.state.live {
                TextField("База Rebase", text: .init(get: { draft.nodes[index].base },
                                                     set: { draft.nodes[index].rebaseBase = $0 }))
                    .mimicInput()
            } else if draft.nodes[index].step == .profileAction {
                actionParameters(at: index)
            } else if draft.nodes[index].step.usesSavedSettings {
                savedParameters(at: index)
            } else if !model.state.live || draft.nodes[index].step == .jenkins {
                TextField("Значение", text: $draft.nodes[index].value).mimicInput()
                Toggle("Спросить при запуске", isOn: $draft.nodes[index].askAtLaunch)
            } else {
                Text(draft.nodes[index].step.detail).mimicForeground(.muted)
            }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.color(.surface), in: RoundedRectangle(cornerRadius: theme.retro ? 0 : 10))
    }

    private func savedField(_ index: Int, _ key: WritableKeyPath<MacroStepSettings, String?>) -> Binding<String> {
        Binding(get: { draft.nodes[index].settings?[keyPath: key] ?? "" }, set: { value in
            var settings = draft.nodes[index].settings ?? .init()
            settings[keyPath: key] = value.isEmpty ? nil : value
            draft.nodes[index].settings = settings
        })
    }

    @ViewBuilder private func savedParameters(at index: Int) -> some View {
        let kind = draft.nodes[index].step
        if kind == .buildForTesting || kind == .selectedTests || kind == .openSimulator {
            if let preset = model.state.iosBuildPreset {
                Text("\(preset.scheme) · \(preset.configuration)").mimicForeground(.muted)
            }
            HStack {
                TextField(text("macro.editor.device"), text: savedField(index, \.simulatorName)).mimicInput()
                TextField(text("macro.editor.runtime"), text: savedField(index, \.simulatorRuntime)).mimicInput()
            }
        }
        if kind == .buildForTesting || kind == .selectedTests {
            TextField(text("macro.editor.testPlan"), text: savedField(index, \.testPlan)).mimicInput()
        }
        if kind == .selectedTests {
            let id = draft.nodes[index].id
            let identifiers = Binding(get: {
                testTexts[id] ?? (draft.nodes[index].settings?.testIdentifiers ?? []).joined(separator: "\n")
            }, set: { value in
                testTexts[id] = value
                var settings = draft.nodes[index].settings ?? .init()
                settings.testIdentifiers = value.split(whereSeparator: \.isNewline).map(String.init)
                draft.nodes[index].settings = settings
            })
            TextField(text("macro.editor.methods"), text: identifiers, axis: .vertical).lineLimit(2...4).mimicInput()
            let options = model.cachedTestOptions?(draft.nodes[index].settings?.testPlan ?? "") ?? []
            if !options.isEmpty {
                HStack {
                    TextField(text("macro.editor.testSearch"), text: $testSearch).mimicInput()
                    Menu(text("macro.editor.addTests")) {
                        ForEach(Array(options.lazy.filter { testSearch.isEmpty || $0.id.localizedCaseInsensitiveContains(testSearch) }.prefix(30))) { method in
                            Button(method.id) {
                                var values = draft.nodes[index].settings?.testIdentifiers ?? []
                                if !values.contains(method.id) { values.append(method.id) }
                                identifiers.wrappedValue = values.joined(separator: "\n")
                            }
                        }
                    }
                }
            }
        }
        if kind == .openSimulator {
            TextField(text("macro.editor.bundle"), text: savedField(index, \.bundleIdentifier)).mimicInput()
            TextField(text("macro.editor.deeplink"), text: savedField(index, \.deeplink)).mimicInput()
        }
        if kind.usesReviewBase {
            TextField(text("macro.saved.reviewBase"), text: savedField(index, \.reviewBase),
                      prompt: Text(ProfileMacroTemplate.defaultRebaseBase)).mimicInput()
        }
    }

    @ViewBuilder private func actionParameters(at index: Int) -> some View {
        if let action = model.profileActions.first(where: { $0.id == draft.nodes[index].actionID }) {
            let overrides = draft.nodes[index].actionParameters ?? [:]
            ForEach(action.parameters) { parameter in
                if parameter.visibleWhen?.allSatisfy({ key, expected in
                    (overrides[key] ?? action.parameters.first { $0.id == key }?.defaultValue) == expected
                }) != false {
                    let value = Binding(get: { draft.nodes[index].actionParameters?[parameter.id] ?? parameter.defaultValue },
                                        set: { draft.nodes[index].actionParameters = (draft.nodes[index].actionParameters ?? [:])
                                            .merging([parameter.id: $0], uniquingKeysWith: { _, latest in latest }) })
                    if parameter.kind == .boolean {
                        Toggle(parameter.title, isOn: .init(get: { value.wrappedValue == "true" },
                                                            set: { value.wrappedValue = String($0) }))
                    } else if let choices = parameter.choices, !choices.isEmpty {
                        Picker(parameter.title, selection: value) {
                            if parameter.defaultValue.isEmpty { Text("Выберите значение").tag("") }
                            ForEach(choices, id: \.self) { Text($0).tag($0) }
                        }
                    } else {
                        TextField(parameter.title, text: value).mimicInput()
                    }
                }
            }
        } else {
            Text("Действие недоступно в текущем профиле.").mimicForeground(.warning)
        }
    }

    private func insert(at index: Int, label: String, compact: Bool = false) -> some View {
        Menu {
            ForEach(MacroPreviewModel.Step.allCases.filter {
                !$0.usesSavedSettings && $0 != .profileAction && ($0 != .buildIOS || model.state.iosBuildPreset != nil)
            }) { step in
                Button(step.title) {
                    let value = model.state.live && step == .jenkins ? UITestPlan.smoke.rawValue : step.detail
                    let node = MacroPreviewModel.Node(step: step, value: value, askAtLaunch: step == .jenkins && !model.state.live)
                    insertNode(node, at: index)
                }
            }
            savedStepMenu(text("macro.editor.buildGroup"), kinds: [.buildForTesting, .selectedTests, .openSimulator, .buildWarnings], at: index)
            savedStepMenu(text("macro.editor.reviewGroup"), kinds: [.swiftFormat, .localizationCheck, .agentReview, .mergeRequestSummary], at: index)
            savedStepMenu("CI", kinds: [.waitJenkins, .gitLabPipeline], at: index)
            if !model.profileActions.isEmpty {
                Menu("Действия профиля") {
                    ForEach(model.profileActions) { action in
                        Button(action.title) {
                            let node = MacroPreviewModel.Node(step: .profileAction, actionID: action.id, actionTitle: action.title)
                            insertNode(node, at: index)
                        }
                    }
                }
            }
        } label: {
            if compact {
                Image(systemName: "plus")
                    .foregroundStyle(.clear)
            } else {
                Label(label, systemImage: "plus")
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(compact ? .hidden : .visible)
        .fixedSize()
        .overlay {
            if compact {
                let plus = Path { path in
                    path.move(to: CGPoint(x: 2, y: 8))
                    path.addLine(to: CGPoint(x: 14, y: 8))
                    path.move(to: CGPoint(x: 8, y: 2))
                    path.addLine(to: CGPoint(x: 8, y: 14))
                }
                plus.stroke(.white, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .overlay { plus.stroke(theme.color(.accent), style: StrokeStyle(lineWidth: 2.5, lineCap: .round)) }
                    .frame(width: 16, height: 16)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier("macro.editor.insert." + String(index))
    }

    @ViewBuilder private func savedStepMenu(_ title: String, kinds: [MacroPreviewModel.Step], at index: Int) -> some View {
        let available = kinds.filter { model.offersSavedStep($0) }
        if !available.isEmpty {
            Menu(title) {
                ForEach(available) { kind in
                    Button(kind.title) { insertNode(.init(step: kind, settings: .init()), at: index) }
                }
            }
        }
    }

    private func save() {
        if model.publish(draft) { close(true) }
        else { saveError = model.state.message }
    }
}

/// Handle Escape in the editor's sheet before its AppKit field editor can dismiss the catalogue.
private struct MacroEditorEscape: NSViewRepresentable {
    let close: () -> Void

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.close = close }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.stop() }

    final class Anchor: NSView {
        var close: (() -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.keyCode == 53,
                      (event.window ?? NSApp.keyWindow) === window, let close = self.close else { return event }
                close()
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        }
    }
}

// MARK: - Review and run controls

@MainActor private func macroAlwaysOnBinding(_ model: MacroPreviewModel, macroID: String, source: ProjectContext?) -> Binding<Bool> {
    Binding(get: { model.state.alwaysOnMacroIDs.contains(macroID) }, set: { enabled in
        model.apply(.init(operation: .alwaysOn, macroID: macroID, alwaysOn: enabled), source: source)
    })
}

struct MacroPreviewReview: View {
    @ObservedObject var model: MacroPreviewModel
    let entry: MacroPreviewModel.Entry
    var source: ProjectContext? = nil
    var allowsAlwaysOn = true
    var close: (() -> Void)? = nil
    var agentLaunch: MacroAgentLaunchReview?
    let launched: () -> Void
    @State private var answers: [String: String] = [:]
    @State private var conflict = false
    @State private var diagnosticsConfirmationID: UUID?
    @State private var reviewBase = ProfileMacroTemplate.defaultRebaseBase
    @State private var agentReviewExpired = false
    @Environment(\.dismiss) private var dismiss
    private var theme = MimicTheme()
    private var realCheckout: Bool { model.state.live || model.state.profileBootstrap && entry.id == MacroPreviewModel.profileMacroID }
    private var diagnosticsReview: MacroPreviewModel.DiagnosticsReview? {
        guard let diagnosticsConfirmationID, model.state.diagnosticsReview?.id == diagnosticsConfirmationID else { return nil }
        return model.state.diagnosticsReview
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Обзор запуска").mimicFont(.heading)
            Text(entry.title).mimicFont(.body, weight: .semibold)
            Text(realCheckout
                 ? source.map { $0.path + " · " + $0.branch } ?? "Изолированная копия выбранного checkout"
                 : model.state.checkout + " · " + model.state.branch).mimicForeground(.muted)
            Text(entry.nodes.map(\.title).joined(separator: " → "))
            if model.hasReviewedCheck(entry) { checkReview }
            ForEach(entry.nodes) { node in
                if node.step == .buildIOS {
                    if let preset = model.state.iosBuildPreset {
                        Text("\(preset.scheme) · \(preset.configuration) · iOS Simulator").mimicFont(.caption)
                    } else {
                        Text("Доверенный профиль не задаёт сборку iOS.").mimicForeground(.warning)
                    }
                } else if node.step == .rebase && model.state.live {
                    Text("Rebase · " + node.base).mimicFont(.caption)
                } else if node.askAtLaunch {
                    TextField(node.step.title, text: .init(get: { answers[node.id.uuidString] ?? node.value },
                                                         set: { answers[node.id.uuidString] = $0 }))
                        .mimicInput()
                } else if !node.value.isEmpty {
                    Text(node.step.title + " · " + node.value).mimicFont(.caption)
                }
            }
            if entry.nodes.contains(where: { $0.step == .jenkins }) {
                Text("Jenkins · " + (model.state.live ? model.state.jenkinsJob ?? "задание не настроено" : "ios-ui-tests (имитация)")).mimicFont(.caption)
                if model.state.live { Text("Jenkins получает имя ветки и может взять более новый SHA, если она сдвинется после сверки.").mimicFont(.caption) }
            }
            if !realCheckout, entry.nodes.contains(where: { $0.step == .rebase }) {
                Toggle("Создать конфликт rebase", isOn: $conflict)
                    .toggleStyle(MimicCheckboxStyle())
            }
            if realCheckout {
                Text("Локальные шаги выполняются в копии checkout.").mimicForeground(.muted)
                if entry.nodes.contains(where: { $0.step == .bootstrap }) { Text("Bootstrap из профиля может закрыть Xcode.").mimicForeground(.muted) }
                if entry.nodes.contains(where: { $0.step == .push }) { Text(model.state.live ? "Push в origin потребует подтверждения SHA." : "Push выполняется в тестовый origin.").mimicForeground(.muted) }
            } else { Text("Git работает во временных репозиториях. Bootstrap и Jenkins имитируются.").mimicForeground(.muted) }
            if let blocker = model.state.checkoutBlocker {
                Text(blocker).mimicFont(.caption).mimicForeground(.warning)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { reviewActions }
                VStack(alignment: .leading, spacing: 4) { reviewActions }
            }
            Button("Отмена") {
                if let close { close() } else { dismiss() }
            }.buttonStyle(MimicAuxiliaryButtonStyle()).keyboardShortcut(.cancelAction)
            if let message = model.state.message, message != model.state.checkoutBlocker { Text(message).mimicForeground(.warning) }
            if agentReviewExpired { Text(text("macro.agent.reviewExpired")).mimicForeground(.warning) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12).frame(width: 340, alignment: .leading)
        .background(theme.color(.surface))
        .onAppear {
            answers = Dictionary(uniqueKeysWithValues: entry.nodes.filter(\.askAtLaunch).map { ($0.id.uuidString, $0.value) })
            reviewDiagnostics()
        }
        .onChange(of: source) { reviewDiagnostics() }
    }

    private func reviewDiagnostics() {
        guard model.hasReviewedCheck(entry), let source else { return }
        let id = UUID()
        diagnosticsConfirmationID = id
        model.apply(.init(operation: .reviewDiagnostics, macroID: entry.id, diagnosticsConfirmationID: id,
                          reviewBase: model.hasReviewChecks(entry) ? reviewBase : nil), source: source)
    }

    @ViewBuilder private var checkReview: some View {
        let branchCheck = model.hasReviewChecks(entry)
        if branchCheck {
            HStack {
                TextField("База сравнения", text: $reviewBase)
                    .mimicInput()
                    .accessibilityIdentifier("macro.review.base")
                    .onChange(of: reviewBase) { diagnosticsConfirmationID = nil }
                    .onSubmit { reviewDiagnostics() }
                Button("Сверить базу") { reviewDiagnostics() }
            }
            if model.hasAgentReview(entry) {
                Text("После локальных проверок Codex получит Swift diff, связанный код и правила из Git. Отчёт появится в истории.")
                    .mimicFont(.caption)
            }
        } else {
            Text("Платформы · iOS и tvOS").mimicFont(.caption)
        }
        if let review = diagnosticsReview, let sha = review.sha, review.ready {
            if let tag = review.tag { Text("Предыдущий релиз · \(tag)").mimicFont(.caption) }
            if let baseSHA = review.baseSHA, let ancestor = review.ancestor {
                Text("SHA базы · \(baseSHA)\nОбщий предок · \(ancestor)").mimicFont(.caption).textSelection(.enabled)
            }
            Text("SHA \(sha)").mimicFont(.caption).textSelection(.enabled)
        } else if let error = diagnosticsReview?.error {
            Text(error).mimicForeground(.warning)
        } else {
            Text(branchCheck
                 ? (diagnosticsConfirmationID == nil ? "Сверьте новую базу перед запуском." : "Сверяем ветку и базу…")
                 : "Проверяем ветку и предыдущий релиз…").mimicForeground(.muted)
        }
    }

    @ViewBuilder private var reviewActions: some View {
        Button("Запустить макрос") {
            guard agentLaunch?.authorize() != false else { agentReviewExpired = true; return }
            let id = agentLaunch?.id ?? UUID()
            model.apply(.init(operation: .launch, macroID: entry.id, revision: UInt64(entry.revision), runID: id,
                              conflict: conflict, answers: answers, diagnosticsConfirmationID: diagnosticsConfirmationID), source: source)
            if model.state.run?.id == id { launched() }
        }
        .buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
        .disabled(agentReviewExpired || model.state.run?.phase.active == true || model.state.iosBuildPreset == nil && entry.nodes.contains { $0.step == .buildIOS }
                  || model.hasReviewedCheck(entry) && diagnosticsReview?.ready != true)
        if allowsAlwaysOn, model.setAlwaysOnWindow != nil {
            Toggle("Всегда сверху", isOn: macroAlwaysOnBinding(model, macroID: entry.id, source: source))
                .toggleStyle(MimicCheckboxStyle(originalSwitch: true))
        }
    }
}

struct MacroPreviewRunView: View {
    @ObservedObject var model: MacroPreviewModel
    var macroID: String? = nil
    var lastResult: MacroPreviewModel.Run? = nil
    var close: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var copiedHandoff = false
    @State private var showsHistory = false
    private var theme = MimicTheme()

    private var selectedRun: MacroPreviewModel.Run? {
        model.state.run.flatMap { macroID == nil || $0.macroID == macroID ? $0 : nil } ?? lastResult
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Text(selectedRun?.title ?? "Ход запуска")
                    .mimicFont(.heading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, minHeight: MimicTheme.metric(.compactControlHeight), alignment: .leading)
                MimicChromeIconButton(symbol: "xmark", label: "Закрыть", identifier: "macro.run.close") {
                    if let close { close() } else { dismiss() }
                }.keyboardShortcut(.cancelAction)
            }
            if let run = selectedRun, showsHistory {
                MacroRunHistory(model: model, macroID: run.macroID)
                stateMessage
                Button("Назад") { showsHistory = false }
                    .buttonStyle(MimicAuxiliaryButtonStyle())
            } else if let run = selectedRun {
                Text(run.message).mimicFont(.body)
                    .mimicForeground(run.phase == .working ? .accent : .ink)
                    .fixedSize(horizontal: false, vertical: true)
                if run.phase == .working, let id = run.diagnosticsTaskID {
                    if let started = run.startedAt {
                        Text(Date(timeIntervalSince1970: started), style: .timer).mimicFont(.caption)
                    }
                    MacroDiagnosticsOutputButtons(model: model, runID: run.id, attemptID: id, artifacts: [])
                } else if let result = run.stepResults?[run.step]?.profileActions?.last,
                          let artifacts = result.diagnosticsArtifacts {
                    if result.reviewOutcome != nil { Text(result.message).mimicFont(.caption) }
                    MacroDiagnosticsOutputButtons(model: model, runID: run.id, attemptID: result.id, artifacts: artifacts)
                }
                switch run.phase {
                case .conflict:
                    if let handoff = run.conflictHandoff, let agent = handoff.agent {
                        Text("Передайте инструкцию в \(agent.displayName). Mimic продолжит после проверки Git.").mimicFont(.caption)
                        Text(handoff.checkoutPath).mimicFont(.caption).textSelection(.enabled)
                        if let failure = run.failure { Text(failure).mimicForeground(.warning) }
                        Button(copiedHandoff ? "Скопировано" : "Копировать инструкцию") {
                            NSPasteboard.general.clearContents()
                            copiedHandoff = NSPasteboard.general.setString(handoff.instructions, forType: .string)
                        }.buttonStyle(MimicAuxiliaryButtonStyle())
                    } else {
                        Text(run.conflictHandoff != nil
                             ? "Выберите помощника для разрешения конфликта в копии ветки."
                             : "Выберите помощника. В демо Mimic сам применит тестовое исправление.").mimicFont(.caption)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) { agents(for: run) }
                            VStack(alignment: .leading, spacing: 4) { agents(for: run) }
                        }
                    }
                case .push:
                    macroPushSummary(model, run: run)
                case .interrupted:
                    if let issue = run.buildIssue {
                        Text(issue.nextStep).mimicFont(.caption).mimicForeground(.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        if let build = run.stepResults?[run.step]?.builds?.last, build.canOpenBuild {
                            Button("Открыть сборку в Mimic") {
                                model.apply(.init(operation: .openBuild, runID: run.id, buildID: build.id))
                            }.buttonStyle(MimicAuxiliaryButtonStyle())
                        }
                    }
                default: EmptyView()
                }
                if let link = model.state.history.first(where: { $0.id == run.id })?.jenkinsURL ?? run.jenkinsURL {
                    Link("Открыть запуск Jenkins", destination: link).mimicFont(.caption)
                }
                stateMessage
                runFooter(run).padding(.top, 4)
            } else {
                stateMessage
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12).frame(idealWidth: 340, maxWidth: 340, alignment: .leading)
        .background(theme.color(.surface))
    }

    @ViewBuilder private var stateMessage: some View {
        if let message = model.state.message { Text(message).mimicForeground(.warning) }
    }

    // Navigation and cancellation stay together when a long recovery action needs its own row.
    private func runFooter(_ run: MacroPreviewModel.Run) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                primaryAction(run).fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                secondaryActions(run).fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                primaryAction(run)
                secondaryActions(run).frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    @ViewBuilder private func primaryAction(_ run: MacroPreviewModel.Run) -> some View {
        if run.phase == .push {
            macroPushConfirmation(model, run: run)
        } else if run.phase == .conflict, run.conflictHandoff?.agent != nil {
            Button("Проверить rebase") { model.apply(.init(operation: .checkRebase, runID: run.id)) }
                .buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
        } else if run.phase == .interrupted, model.state.run?.id == run.id, let recovery = model.state.recoveryAction {
            let attempt = model.state.profileActionAttemptID
            Button(recovery.title(for: run)) {
                model.apply(.init(operation: .resume, runID: run.id, profileActionAttemptID: attempt))
            }.buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
        }
    }

    private func secondaryActions(_ run: MacroPreviewModel.Run) -> some View {
        HStack(spacing: 8) {
            Button("История") { showsHistory = true }
                .accessibilityLabel("История запусков")
                .buttonStyle(MimicAuxiliaryButtonStyle())
            if run.canCancel {
                Button("Отменить") { model.apply(.init(operation: .cancel, runID: run.id)) }
                    .accessibilityLabel("Отменить макрос")
                    .buttonStyle(MimicAuxiliaryButtonStyle())
            }
        }
    }

    private func agents(for run: MacroPreviewModel.Run) -> some View {
        ForEach(AIProvider.allCases, id: \.self) { agent in
            Button(agent == .glm ? "GLM · OpenCode" : agent.displayName) {
                copiedHandoff = false
                model.apply(.init(operation: .resolve, runID: run.id, agent: agent.displayName))
            }
        }
    }
}

@MainActor @ViewBuilder
private func macroPushReview(_ model: MacroPreviewModel, run: MacroPreviewModel.Run) -> some View {
    macroPushSummary(model, run: run)
    macroPushConfirmation(model, run: run)
}

@MainActor @ViewBuilder
private func macroPushSummary(_ model: MacroPreviewModel, run: MacroPreviewModel.Run) -> some View {
    if let confirmation = run.pushConfirmation {
        Text((confirmation.remote ?? "Тестовый origin") + " · " + (run.branch ?? model.state.branch))
        Text(confirmation.oldSHA.isEmpty ? "Новая удалённая ветка" : "Удалённый SHA\n" + confirmation.oldSHA).mimicHelp(confirmation.oldSHA)
        Text("Локальный SHA\n" + confirmation.newSHA).mimicHelp(confirmation.newSHA)
    }
}

@MainActor @ViewBuilder
private func macroPushConfirmation(_ model: MacroPreviewModel, run: MacroPreviewModel.Run) -> some View {
    if let confirmation = run.pushConfirmation {
        Button("Подтвердить push") {
            model.apply(.init(operation: .confirmPush, runID: run.id, confirmationID: confirmation.id,
                              oldSHA: confirmation.oldSHA, newSHA: confirmation.newSHA))
        }.buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
    }
}

/// Keeps the launch and recovery controls above the recent results in both launcher sizes.
struct MacroRunHistory: View {
    @ObservedObject var model: MacroPreviewModel
    let macroID: String
    @State private var selected: UUID?

    var body: some View {
        let items = model.state.history.filter { $0.macroID == macroID }
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            Text("Недавние запуски").mimicFont(.body, weight: .semibold).accessibilityAddTraits(.isHeader)
            if let notice = model.state.historyNotice { Text(notice).mimicFont(.caption).mimicForeground(.warning) }
            if items.isEmpty {
                if model.state.historyNotice == nil { Text("Пока нет записей").mimicFont(.caption).mimicForeground(.muted) }
            } else {
                ViewThatFits(in: .vertical) {
                    rows(items)
                    ScrollView { rows(items) }
                }
                .frame(maxHeight: selected == nil ? 156 : 256)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func rows(_ items: [MacroPreviewModel.HistoryItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(items) { item in
                DisclosureGroup(isExpanded: Binding(get: { selected == item.id }, set: { expanded in
                    selected = expanded ? item.id : nil
                })) {
                    details(item).padding(.top, 4)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.summary(item)).mimicFont(.body)
                        if let time = item.startedAt {
                            Text(Date(timeIntervalSince1970: time).formatted(date: .numeric, time: .shortened))
                                .mimicFont(.caption).mimicForeground(.muted)
                        }
                        if let branch = item.branch {
                            Text(branch).mimicFont(.caption).mimicForeground(.muted).lineLimit(2).mimicHelp(branch)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func details(_ item: MacroPreviewModel.HistoryItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let revision = item.revision {
                Text("Ревизия макроса \(revision)").mimicFont(.caption).mimicForeground(.muted)
            }
            if let steps = item.steps {
                ForEach(steps) { step in
                    VStack(alignment: .leading, spacing: 2) {
                        let issue = step.result?.buildIssue
                        Text((step.actionTitle ?? step.step.title) + " · " + (issue?.outcome.title ?? (step.step == .jenkins && step.status == .completed ? "Jenkins принял запуск" : step.status.title)))
                            .mimicFont(.body)
                        if let sha = step.result?.sha {
                            Text("SHA \(sha.prefix(12))").mimicFont(.caption).mimicHelp(sha)
                        }
                        if let previous = step.result?.previousSHA {
                            Text(previous.isEmpty ? "Новая удалённая ветка" : "Предыдущий SHA \(previous.prefix(12))")
                                .mimicFont(.caption).mimicHelp(previous)
                        }
                        if let message = issue?.cause ?? step.result?.message { Text(message).mimicFont(.caption).mimicForeground(.muted) }
                        ForEach(step.result?.profileActions ?? []) { attempt in
                            Text(attempt.message).mimicFont(.caption).mimicForeground(.muted)
                            if let artifacts = attempt.diagnosticsArtifacts {
                                MacroDiagnosticsOutputButtons(model: model, runID: item.id, attemptID: attempt.id,
                                                              artifacts: artifacts, showsLog: !step.step.usesSavedSettings)
                                if step.step == .mergeRequestSummary, artifacts.contains(.report) {
                                    Button(text("macro.saved.copy")) {
                                        model.apply(.init(operation: .copyMacroReport, runID: item.id, profileActionAttemptID: attempt.id))
                                    }.buttonStyle(MimicAuxiliaryButtonStyle())
                                }
                            }
                        }
                        ForEach(step.result?.builds ?? []) { build in
                            VStack(alignment: .leading, spacing: 2) {
                                let exit = build.exitCode.map { " · код \($0)" } ?? ""
                                Text(build.title + exit).mimicFont(.caption)
                                if let message = build.issue?.cause ?? build.message { Text(message).mimicFont(.caption).mimicForeground(.muted) }
                                if build.canOpenBuild {
                                    Button("Открыть сборку в Mimic") {
                                        model.apply(.init(operation: .openBuild, runID: item.id, buildID: build.id))
                                    }.buttonStyle(MimicAuxiliaryButtonStyle())
                                }
                            }
                        }
                        ForEach(step.result?.resourceRecoveries ?? []) { recovery in
                            Text("Восстановление \(recovery.name)").mimicFont(.caption)
                            Text(recovery.message).mimicFont(.caption).mimicForeground(.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        ciLink(step.result?.jenkinsURL)
                        ForEach(step.result?.extended ?? [], id: \.id) { attempt in
                            if let url = attempt.url, url.scheme == "https", url.user == nil, url.password == nil {
                                Link(text("macro.saved.openCI"), destination: url).mimicFont(.caption)
                            }
                        }
                    }
                }
            } else {
                Text("Для этого запуска сохранены общий статус и последний шаг.").mimicFont(.caption).mimicForeground(.muted)
            }
            if item.steps?.contains(where: { $0.result?.jenkinsURL == item.jenkinsURL && item.jenkinsURL != nil }) != true {
                ciLink(item.jenkinsURL)
            }
            if let run = model.state.run, run.id == item.id {
                if run.phase == .push {
                    if run.pushConfirmation?.remoteChanged == true { Text(run.message).mimicFont(.caption).mimicForeground(.warning) }
                    macroPushReview(model, run: run)
                } else if let recovery = model.state.recoveryAction {
                    let attempt = model.state.profileActionAttemptID
                    Button(recovery.title(for: run)) { model.apply(.init(operation: .resume, runID: run.id, profileActionAttemptID: attempt)) }
                        .buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
                }
            }
        }
    }

    @ViewBuilder private func ciLink(_ url: URL?) -> some View {
        if let url, url.scheme == "https", url.host != nil, url.user == nil, url.password == nil {
            Link("Открыть запуск Jenkins", destination: url).mimicFont(.caption)
        }
    }

    private static func summary(_ item: MacroPreviewModel.HistoryItem) -> String {
        let status: String
        switch item.phase {
        case .working: status = "В работе"
        case .conflict: status = "Конфликт"
        case .push: status = "Ожидает подтверждения"
        case .interrupted: status = "Прервано"
        case .accepted: status = "Jenkins принял запуск"
        case .completed: status = "Выполнено"
        case .failed: status = "Ошибка"
        case .cancelled: status = "Отменено"
        }
        let progress = "\(item.completedStages) из \(item.totalStages)"
        let currentIndex = min(item.completedStages, item.totalStages - 1)
        let detail = item.steps.flatMap { $0.indices.contains(currentIndex) ? $0[currentIndex] : nil }
        if item.phase != .working, item.phase != .cancelled,
           let outcome = detail?.result?.profileActions?.last?.reviewTitle {
            return outcome + " · " + progress
        }
        let stepTitle = detail?.actionTitle ?? item.step?.title
        return stepTitle.map { "\(status) · \($0) · \(progress)" } ?? "\(status) · \(progress)"
    }
}

/// Shared by the active launch and its durable history entry.
private struct MacroDiagnosticsOutputButtons: View {
    @ObservedObject var model: MacroPreviewModel
    let runID: UUID
    let attemptID: UUID
    let artifacts: [MacroReleaseDiagnostics.Artifact]
    var showsLog = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(artifacts, id: \.self) { artifact in
                Button(artifact.title) {
                    model.apply(.init(operation: .openDiagnosticsArtifact, runID: runID,
                                      profileActionAttemptID: attemptID, diagnosticsArtifact: artifact))
                }.buttonStyle(MimicAuxiliaryButtonStyle(primary: artifact == .report))
            }
            if showsLog {
                Button("Лог") {
                    model.apply(.init(operation: .openDiagnosticsLog, runID: runID, profileActionAttemptID: attemptID))
                }.buttonStyle(MimicAuxiliaryButtonStyle())
            }
        }
    }
}

// MARK: - Always-on presentation

/// One floating card follows the selected macro ID, including subsequent runs of that macro.
struct MacroAlwaysOnCard: View {
    @ObservedObject var model: MacroPreviewModel
    let macroID: String
    let source: ProjectContext?
    let width: CGFloat
    let close: () -> Void
    let measured: (CGFloat) -> Void
    var agentLaunch: MacroAgentLaunchReview?
    @Environment(\.colorScheme) private var scheme
    @FocusState private var closeFocused: Bool
    @State private var showRun = false
    @State private var showReview = false
    @State private var agentReviewPending = false
    @State private var lastResult: MacroPreviewModel.Run?
    private var theme = MimicTheme()

    private var current: MacroPreviewModel.Run? { model.state.run.flatMap { $0.macroID == macroID ? $0 : nil } }
    private var run: MacroPreviewModel.Run? { current ?? lastResult }

    var body: some View {
        let entry = model.entry(macroID)
        let appearance = entry?.appearance ?? .standard
        let title = entry?.title ?? run?.title ?? "Макрос недоступен"
        let shell = RoundedRectangle(cornerRadius: theme.cardRadius)
        let inset = RoundedRectangle(cornerRadius: theme.retro ? 0 : MimicTheme.metric(.controlRadius))
        let xp = theme.appearance == .windowsXP
        VStack(spacing: 0) {
            if theme.retro { retroTitleBar }
            clientArea(title: title, hasEntry: entry != nil, inset: inset)
                .padding(.horizontal, xp ? 3 : 0)
                .padding(.bottom, xp ? 3 : 0)
        }
        .padding(theme.appearance == .windows95 ? 3 : 0)
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            if theme.retro {
                NativeRetroArtwork(appearance: theme.appearance, kind: .windowFrame)
            } else {
                shell.fill(tintedSurface(appearance.tone))
                    .overlay(alignment: .topTrailing) {
                        // Keep the illustration behind the controls and outside the layout calculation.
                        Text(appearance.emoji).font(.system(size: 94))
                            .fixedSize()
                            .frame(width: 106, height: 86)
                            .offset(x: 6, y: -14)
                            .opacity(0.22)
                    }
                    .clipShape(shell)
                    .overlay(shell.strokeBorder(theme.color(.line)))
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityIdentifier("macro.activity.card")
        .background(GeometryReader { proxy in Color.clear.preference(key: MacroActivityHeight.self, value: proxy.size.height) })
        .onPreferenceChange(MacroActivityHeight.self) { measured($0) }
        .onChange(of: current, initial: true) { _, next in
            if let next, !next.phase.active { lastResult = next }
        }
        .onAppear {
            if agentLaunch != nil { agentReviewPending = true; showReview = true }
        }
        .onChange(of: showReview) { _, visible in
            if !visible, agentReviewPending {
                agentReviewPending = false
                agentLaunch?.onDismiss()
            }
        }
        .onDisappear { agentLaunch?.onDismiss() }
        .mimicPopover(isPresented: $showRun, width: 340, keepsPresentationOnThemeChange: true) {
            MacroPreviewRunView(model: model, macroID: macroID, lastResult: lastResult, close: { showRun = false })
        }
        .mimicPopover(isPresented: $showReview, width: 340, keepsPresentationOnThemeChange: true) {
            if let entry = agentReviewPending ? agentLaunch?.entry : entry {
                MacroPreviewReview(model: model, entry: entry, source: source, allowsAlwaysOn: false, close: { showReview = false },
                                   agentLaunch: agentReviewPending ? agentLaunch : nil) {
                    showReview = false
                }
            }
        }
    }

    // MARK: - Window chrome

    private var retroTitleBar: some View {
        HStack(spacing: 6) {
            Text(MacroActivityPanel.windowTitle)
                .font(Font(NativeRetro.font(theme.appearance, role: .heading, bold: true)))
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)
            Button(action: close) { Image(systemName: "xmark") }
                .buttonStyle(MimicCaptionButtonStyle(caption: "close"))
                .accessibilityLabel("Скрыть окно макроса")
                .accessibilityIdentifier("macro.activity.close")
        }
        .padding(.leading, theme.appearance == .windowsXP ? 8 : 5)
        .padding(.trailing, 3)
        .frame(height: NativeRetro.titleHeight(theme.appearance))
        .background(NativeRetroArtwork(appearance: theme.appearance, kind: .title))
    }

    private func clientArea(title: String, hasEntry: Bool, inset: RoundedRectangle) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Text(title).mimicFont(.heading, weight: .semibold)
                    .mimicForeground(.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, theme.retro ? 0 : 3)
                    .accessibilityAddTraits(.isHeader)
                if !theme.retro { closeButton }
            }
            .frame(minHeight: theme.retro ? 0 : 33, alignment: .top)
            if run != nil || hasEntry {
                VStack(alignment: .leading, spacing: 8) {
                    if let run {
                        Text(run.message).mimicFont(.caption)
                            .mimicForeground(stageColor(run.phase))
                            .fixedSize(horizontal: false, vertical: true)
                        MacroStageStrip(run: run) { showRun = true }
                        runFooter(run, canStart: hasEntry && !run.phase.active && model.state.run?.phase.active != true)
                    } else {
                        Button { showReview = true } label: {
                            Text("К запуску").frame(minWidth: 108)
                        }
                        .buttonStyle(MimicAuxiliaryButtonStyle(primary: true, height: 30))
                        .disabled(model.state.run?.phase.active == true)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.color(theme.retro ? .raised : .surface), in: inset)
                .overlay(inset.strokeBorder(theme.color(.line)).allowsHitTesting(false))
            }
        }
        .padding(MimicMetrics.cardInsets)
    }

    private var closeButton: some View {
        let size = MimicTheme.metric(.compactControlHeight)
        return Button(action: close) {
            Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                .frame(width: size, height: size).contentShape(Rectangle())
        }
        .buttonStyle(MimicAuxiliaryButtonStyle(height: size, horizontalPadding: 0))
        .focused($closeFocused)
        .accessibilityLabel("Скрыть окно макроса")
        .mimicIconHelp("Скрыть окно макроса", focused: closeFocused)
        .accessibilityIdentifier("macro.activity.close")
    }

    private func stageColor(_ phase: MacroPreviewModel.Phase) -> PanelColorRole {
        switch phase {
        case .push, .conflict, .interrupted: .warning
        case .failed: .error
        case .accepted, .completed: .success
        default: .ink
        }
    }

    /// Tint only the window surface; the inset keeps the semantic progress colors on a neutral base.
    private func tintedSurface(_ tone: MacroLauncherAppearance.Tone) -> Color {
        let dark = scheme == .dark && !theme.retro
        let surface = MimicTheme.resolved(.surface, appearance: theme.appearance, dark: dark)
        let tint = NativeRetro.rgb(tone.previewRGB)
        let fraction: CGFloat = dark ? 0.24 : 0.50
        return Color(
            .sRGB,
            red: surface.redComponent * (1 - fraction) + tint.redComponent * fraction,
            green: surface.greenComponent * (1 - fraction) + tint.greenComponent * fraction,
            blue: surface.blueComponent * (1 - fraction) + tint.blueComponent * fraction
        )
    }

    private func runFooter(_ run: MacroPreviewModel.Run, canStart: Bool) -> some View {
        let count = Text("\(run.completedStages) из \(run.nodes.count)").mimicFont(.caption).mimicForeground(.muted)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                count.fixedSize()
                Spacer(minLength: 0)
                runActions(run, canStart: canStart).fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .trailing, spacing: 6) {
                count.frame(maxWidth: .infinity, alignment: .leading)
                runActions(run, canStart: canStart)
            }
        }
    }

    private func runActions(_ run: MacroPreviewModel.Run, canStart: Bool) -> some View {
        HStack(spacing: 6) {
            Button(run.actionTitle) { showRun = true }
                .buttonStyle(MimicAuxiliaryButtonStyle(primary: run.phase.active, height: 30))
            if canStart {
                Button("К запуску") { showReview = true }
                    .buttonStyle(MimicAuxiliaryButtonStyle(height: 30))
            }
        }
    }
}

private struct MacroActivityHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
