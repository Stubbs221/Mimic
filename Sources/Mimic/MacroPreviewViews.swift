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

private extension MacroLauncherAppearance.Tone {
    var previewTitle: String {
        switch self {
        case .lavender: "Лаванда"
        case .teal: "Бирюза"
        case .amber: "Янтарь"
        case .blue: "Голубой"
        case .rose: "Розовый"
        case .olive: "Оливковый"
        case .peach: "Персик"
        case .green: "Зелёный"
        case .indigo: "Индиго"
        case .pink: "Пудровый"
        }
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
    @State private var catalog = false
    @State private var openRun = false
    @State private var reviewID: String?
    @State private var selected: String?
    @FocusState private var focus: String?

    private var active: MacroPreviewModel.Run? { model.state.run.flatMap { $0.phase.active ? $0 : nil } }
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
                    if !editing, !wrapsAction, let run = active { currentAction(run) }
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
                        Button("Каталог макросов") { catalog = true }
                        if layoutSize == nil {
                            Button(previewSize == .mini ? "Широкая плитка" : "Плитка Mini") {
                                previewSize = previewSize == .mini ? .wide : .mini
                                editing = false
                            }
                        }
                        Button(editing ? "Готово" : "Настроить закрепления") {
                            editing.toggle(); selected = nil; editPage = 0
                        }
                        if let run = model.state.run, !run.phase.active {
                            Button("Результат запуска") { openRun = true }
                        }
                    } label: { Image(systemName: "ellipsis").accessibilityLabel("Меню макросов") }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .mimicActionHelp("Открыть меню макросов", describing: true)
                }
                .frame(height: 18 * max(1, scale))
                .accessibilityIdentifier("macro.preview.header")
                if !editing, wrapsAction, let run = active {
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
                if !editing, let run = active {
                    MacroStageStrip(run: run) { openRun = true }
                }
            }
            .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 4)
        }
        .frame(maxWidth: layoutSize == nil && size == .mini ? 258 : .infinity)
        .frame(height: MimicMetrics.collapsedCardHeight * max(1, scale))
        .background(theme.color(.surface), in: RoundedRectangle(cornerRadius: theme.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).strokeBorder(theme.color(.line)).allowsHitTesting(false))
        .popover(isPresented: $openRun, arrowEdge: .bottom) { MacroPreviewRunView(model: model, source: source) }
        .sheet(isPresented: $catalog) {
            MacroPreviewCatalog(model: model, source: source)
        }
    }

    @ViewBuilder private func currentAction(_ run: MacroPreviewModel.Run) -> some View {
        Button { openRun = true } label: {
            Text(run.actionTitle + " ›").lineLimit(1)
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
            Button { catalog = true } label: {
                Image(systemName: "plus").frame(width: edge, height: edge)
                    .background(theme.color(.paper), in: RoundedRectangle(cornerRadius: theme.retro ? 0 : 9))
                    .overlay(RoundedRectangle(cornerRadius: theme.retro ? 0 : 9).strokeBorder(theme.color(.line)))
            }.buttonStyle(.plain).accessibilityLabel("Добавить макрос").mimicActionHelp("Открыть каталог макросов", describing: true)
        case let .macro(id, available, runID):
            let entry = model.entry(id)
            let title = entry?.title ?? "Закреплённый макрос недоступен"
            let tooltip = runID == nil ? title : [title, active?.stageHelp].compactMap { $0 }.joined(separator: " · ")
            let pin = Button {
                if editing { selected = id }
                else if runID != nil { openRun = true }
                else if available { reviewID = id }
            } label: {
                MacroPreviewSquare(appearance: entry?.appearance ?? .standard, edge: edge, active: runID != nil)
                    .opacity(available || runID != nil ? 1 : 0.45)
                    .overlay(RoundedRectangle(cornerRadius: theme.retro ? 0 : 9).strokeBorder(theme.color(.accent).opacity(focus == id || selected == id ? 1 : 0), lineWidth: 2))
            }
            .buttonStyle(MacroSquareButtonStyle(edge: edge))
            .focused($focus, equals: id)
            .mimicActionHelp(tooltip, describing: runID != nil, focused: focus == id, tracksLocalPointer: true)
            .accessibilityLabel((runID != nil ? "Управлять: " : editing ? "Выбрать: " : "") + title)
            .accessibilityIdentifier("macro.preview.pin." + id)
            .contextMenu {
                if model.showAlwaysOn != nil, available || runID != nil {
                    Button("Всегда сверху") { model.apply(.init(operation: .alwaysOn, macroID: id), source: source) }
                }
            }
            .popover(isPresented: Binding(get: { reviewID == id }, set: { shown in
                if !shown && reviewID == id { reviewID = nil; focus = id }
            }), arrowEdge: .bottom) {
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

    private func review(_ entry: MacroPreviewModel.Entry) -> some View {
        MacroPreviewReview(model: model, entry: entry, source: source) {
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
    var open: (() -> Void)? = nil
    @Environment(\.mimicTextScale) private var scale
    @FocusState private var focused: Bool
    private var theme = MimicTheme()

    private var progressDescription: String { "Завершено \(run.completedStages) из \(run.nodes.count)" }

    var body: some View {
        if let open {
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
        } else {
            segments
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(progressDescription)
                .accessibilityIdentifier("macro.run.progress")
        }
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
        guard index == run.step else { return .paper }
        switch run.phase {
        case .working: return .accent
        case .conflict, .push, .interrupted: return .warning
        case .failed: return .error
        case .cancelled: return .muted
        case .accepted, .completed: return .paper
        }
    }
}

private struct MacroSquareButtonStyle: ButtonStyle {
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

private struct MacroPreviewSquare: View {
    let appearance: MacroLauncherAppearance
    let edge: CGFloat
    var active = false
    private var theme = MimicTheme()
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(appearance.emoji).font(.system(size: edge * 0.53)).frame(width: edge, height: edge)
            .background(fill, in: RoundedRectangle(cornerRadius: theme.retro ? 0 : 9))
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

// MARK: - Catalog and editor

private struct MacroPreviewCatalog: View {
    @ObservedObject var model: MacroPreviewModel
    var source: ProjectContext? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var weekly = false
    @State private var query = ""
    @State private var selected: String?
    @State private var draft: MacroPreviewModel.Entry?
    @State private var reviewed: MacroPreviewModel.Entry?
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
            MacroPreviewEditor(model: model, draft: draft) {
                if model.entry(draft.id) != nil { self.selected = draft.id; self.weekly = false }
                self.draft = nil
            }
        } else if let reviewed {
            MacroPreviewReview(model: model, entry: reviewed, source: source) { dismiss() }
        } else {
            catalog
        }
    }

    private var catalog: some View {
        VStack(alignment: .leading, spacing: 8) {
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
                TextField("Найти макрос", text: $query).frame(width: 220)
            }
            HStack(alignment: .top, spacing: 12) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(entries) { item in
                            HStack {
                                Button { selected = item.id } label: {
                                    HStack {
                                        MacroPreviewSquare(appearance: item.appearance, edge: 24)
                                        VStack(alignment: .leading) {
                                            Text(item.title).mimicFont(.body, weight: .semibold).lineLimit(2)
                                            Text(item.author).mimicFont(.caption).mimicForeground(.muted)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                }.buttonStyle(.plain)
                                if weekly { Text("+\(item.weekly)").mimicFont(.caption).mimicForeground(.accent) }
                                star(item)
                            }
                            .padding(8)
                            .background(theme.color(selected == item.id ? .accentSoft : .surface), in: RoundedRectangle(cornerRadius: 10))
                        }
                        if entries.isEmpty { Text("Макросы не найдены").mimicForeground(.muted) }
                    }
                }.frame(maxWidth: .infinity)
                if let item = entries.first(where: { $0.id == selected }) ?? entries.first { detail(item) }
            }
            if let message = model.state.message { Text(message).mimicForeground(.warning) }
        }
        .padding(12).frame(minWidth: 840, minHeight: 407, alignment: .topLeading)
        .background(theme.color(.paper))
        .onAppear { model.refreshCatalog() }
    }

    private func star(_ item: MacroPreviewModel.Entry) -> some View {
        Button((item.starred ? "★ " : "☆ ") + String(item.stars)) { model.apply(.init(operation: .star, macroID: item.id, starred: !item.starred)) }
            .accessibilityLabel((item.starred ? "Снять звезду: " : "Поставить звезду: ") + item.title)
            .mimicIconHelp((item.starred ? "Снять звезду: " : "Поставить звезду: ") + item.title)
    }

    private func detail(_ item: MacroPreviewModel.Entry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.title).mimicFont(.heading)
            Text(item.author + " · " + String(item.weekly) + " за 7 дней").mimicForeground(.muted)
            Text(item.nodes.map { $0.step.title }.joined(separator: " → "))
            HStack(spacing: 8) {
                Button("К запуску") { reviewed = item }.disabled(model.state.run?.phase.active == true)
                    .buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
                    .mimicActionHelp(model.state.run?.phase.active == true ? "Сначала завершите текущий макрос" : "Проверить этапы перед запуском", describing: true)
                if model.state.pins.ids.contains(item.id) {
                    Label("Закреплён", systemImage: "pin.fill")
                } else {
                    Button("Закрепить") { model.apply(.pin(.pin, item.id, revision: model.state.pins.revision)) }
                        .mimicActionHelp("Добавить макрос в сетку", describing: true)
                }
            }
            HStack(spacing: 8) {
                star(item)
                Button("Взять за основу") {
                    var copy = item; copy.id = UUID().uuidString; copy.revision = 0; draft = copy
                }
                .mimicActionHelp("Создать черновик из этого макроса", describing: true)
                if item.editable {
                    Button("Изменить") { draft = item }
                    Button("В архив") { model.archive(item) }
                }
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .topLeading)
        .background(theme.color(.surface), in: RoundedRectangle(cornerRadius: theme.retro ? 0 : 12))
    }
}

private struct MacroPreviewEditor: View {
    @ObservedObject var model: MacroPreviewModel
    @State var draft: MacroPreviewModel.Entry
    let close: () -> Void
    @State private var emoji = ""
    @State private var tone: MacroLauncherAppearance.Tone = .lavender
    @State private var selected: UUID?
    @GestureState private var moved: CGSize = .zero
    @State private var moving: UUID?
    @State private var error: String?
    private var theme = MimicTheme()

    var body: some View {
        let graph = MacroEditorGraphLayout(centers: draft.nodes.indices.map(point))
        VStack(alignment: .leading, spacing: MimicTheme.metric(.spaceMedium)) {
            HStack(spacing: 8) {
                TextField("Название макроса", text: $draft.title).mimicFont(.heading)
                Button("Отмена", action: close).keyboardShortcut(.cancelAction)
                Button("Опубликовать") { publish() }.buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
            }
            if !model.state.live { Text("Редактор macOS · DemoApp").mimicFont(.caption).mimicForeground(.muted) }
            VStack(alignment: .leading, spacing: 4) {
                insert(at: draft.nodes.count, label: "Добавить шаг")
                if draft.nodes.isEmpty {
                    Text("Добавьте первый шаг макроса.").mimicFont(.caption).mimicForeground(.muted)
                } else {
                    ScrollView([.horizontal, .vertical]) {
                        canvas(graph).frame(width: graph.size.width, height: graph.size.height)
                    }
                    .frame(height: min(graph.size.height, 240))
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.color(.softSurface), in: RoundedRectangle(cornerRadius: theme.retro ? 0 : 12))

            if let index = draft.nodes.firstIndex(where: { $0.id == selected }) {
                parameters(at: index)
            }
            HStack(spacing: 8) {
                Text("Шагов: \(draft.nodes.count)").mimicFont(.caption).mimicForeground(.muted)
                if let error { Text(error).mimicFont(.caption).mimicForeground(.warning) }
                Spacer()
                MacroPreviewSquare(appearance: (try? .init(emoji: emoji, tone: tone)) ?? .standard, edge: 28)
                TextField("Эмодзи", text: $emoji).frame(width: 84)
                Picker("Цвет", selection: $tone) {
                    ForEach(MacroLauncherAppearance.Tone.allCases, id: \.self) { value in
                        Text(value.previewTitle).tag(value)
                    }
                }.frame(width: 168)
            }
        }
        .padding(12).frame(minWidth: 520, idealWidth: 860, maxWidth: 860, alignment: .leading)
        .background(theme.color(.paper))
        .background(MacroEditorEscape(close: close))
        .onAppear {
            emoji = draft.appearance.emoji; tone = draft.appearance.tone
            selected = draft.nodes.first(where: { $0.step == .bootstrap })?.id ?? draft.nodes.first?.id
        }
    }

    private func canvas(_ graph: MacroEditorGraphLayout) -> some View {
        ZStack(alignment: .topLeading) {
            Path { path in
                for connection in graph.connections {
                    for segment in connection.segments + connection.arrow {
                        path.move(to: segment.start)
                        path.addLine(to: segment.end)
                    }
                }
            }.stroke(theme.color(.accent), lineWidth: 1).accessibilityHidden(true).allowsHitTesting(false)

            ForEach(Array(draft.nodes.enumerated()), id: \.element.id) { index, node in
                Button { selected = node.id } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(index + 1). \(node.step.title)").mimicFont(.body, weight: .semibold)
                        Text(node.askAtLaunch ? "При запуске" : node.step.detail)
                            .mimicFont(.caption).mimicForeground(.muted)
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
                .position(point(index))
                .gesture(DragGesture().updating($moved) { value, state, _ in state = value.translation }
                    .onChanged { _ in moving = node.id }
                    .onEnded { value in
                        guard let index = draft.nodes.firstIndex(where: { $0.id == node.id }) else {
                            moving = nil
                            return
                        }
                        draft.nodes[index].x += Double(value.translation.width)
                        draft.nodes[index].y += Double(value.translation.height)
                        moving = nil
                    })
            }

            ForEach(graph.connections.indices, id: \.self) { index in
                let frame = graph.connections[index].insertFrame
                insert(at: index + 1, label: "Вставить шаг после \(draft.nodes[index].step.title)", compact: true)
                    .position(x: frame.midX, y: frame.midY)
            }
        }
    }

    private func parameters(at index: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(draft.nodes[index].step.title + " · параметры").mimicFont(.body, weight: .semibold)
                Spacer()
                Button("Удалить шаг", role: .destructive) {
                    draft.nodes.remove(at: index)
                    selected = draft.nodes.isEmpty ? nil : draft.nodes[min(index, draft.nodes.count - 1)].id
                }
            }
            if !model.state.live || draft.nodes[index].step == .jenkins {
                TextField("Значение", text: $draft.nodes[index].value)
                Toggle("Спросить при запуске", isOn: $draft.nodes[index].askAtLaunch)
            } else {
                Text(draft.nodes[index].step.detail).mimicForeground(.muted)
            }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.color(.surface), in: RoundedRectangle(cornerRadius: theme.retro ? 0 : 10))
    }

    private func point(_ index: Int) -> CGPoint {
        let node = draft.nodes[index]
        let delta = moving == node.id ? moved : .zero
        return .init(x: max(78, 105 + CGFloat(index) * MacroEditorGraphLayout.columnSpacing + CGFloat(node.x) + delta.width),
                     y: min(260, max(46, 58 + CGFloat(node.y) + delta.height)))
    }

    private func insert(at index: Int, label: String, compact: Bool = false) -> some View {
        Menu {
            ForEach(MacroPreviewModel.Step.allCases) { step in
                Button(step.title) {
                    let value = model.state.live && step == .jenkins ? UITestPlan.smoke.rawValue : step.detail
                    let node = MacroPreviewModel.Node(step: step, value: value, askAtLaunch: step == .jenkins)
                    draft.nodes.insert(node, at: index)
                    selected = node.id
                }
            }
        } label: {
            if compact {
                Image(systemName: "plus")
                    .frame(width: MacroEditorGraphLayout.insertSize.width, height: MacroEditorGraphLayout.insertSize.height)
                    .background(theme.color(.surface), in: RoundedRectangle(cornerRadius: theme.retro ? 0 : 7))
                    .overlay(RoundedRectangle(cornerRadius: theme.retro ? 0 : 7)
                        .strokeBorder(theme.color(.line)).allowsHitTesting(false))
                    .contentShape(Rectangle())
            } else {
                Label(label, systemImage: "plus")
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(compact ? .hidden : .visible)
        .fixedSize()
        .accessibilityLabel(label)
        .accessibilityIdentifier("macro.editor.insert." + String(index))
    }

    private func publish() {
        do {
            draft.appearance = try MacroLauncherAppearance(emoji: emoji, tone: tone)
            model.publish(draft)
            if let message = model.state.message { error = message }
            else { close() }
        } catch { self.error = "Выберите один эмодзи." }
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

private struct MacroPreviewReview: View {
    @ObservedObject var model: MacroPreviewModel
    let entry: MacroPreviewModel.Entry
    var source: ProjectContext? = nil
    var allowsAlwaysOn = true
    let launched: () -> Void
    @State private var answers: [String: String] = [:]
    @State private var conflict = false
    @Environment(\.dismiss) private var dismiss
    private var theme = MimicTheme()
    private var realCheckout: Bool { model.state.live || model.state.profileBootstrap && entry.id == MacroPreviewModel.profileMacroID }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Обзор запуска").mimicFont(.heading)
            Text(entry.title).mimicFont(.body, weight: .semibold)
            Text(realCheckout
                 ? source.map { $0.path + " · " + $0.branch } ?? "Изолированная копия выбранного checkout"
                 : model.state.checkout + " · " + model.state.branch).mimicForeground(.muted)
            Text(entry.nodes.map { $0.step.title }.joined(separator: " → "))
            ForEach(entry.nodes) { node in
                if node.askAtLaunch {
                    TextField(node.step.title, text: .init(get: { answers[node.id.uuidString] ?? node.value },
                                                         set: { answers[node.id.uuidString] = $0 }))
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
            }
            if realCheckout {
                Text("Локальные шаги выполняются в копии checkout.").mimicForeground(.muted)
                if entry.nodes.contains(where: { $0.step == .bootstrap }) { Text("Bootstrap из профиля может закрыть Xcode.").mimicForeground(.muted) }
                if entry.nodes.contains(where: { $0.step == .push }) { Text(model.state.live ? "Push в origin потребует подтверждения SHA." : "Push выполняется в тестовый origin.").mimicForeground(.muted) }
            } else { Text("Git работает во временных репозиториях. Bootstrap и Jenkins имитируются.").mimicForeground(.muted) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { reviewActions }
                VStack(alignment: .leading, spacing: 4) { reviewActions }
            }
            Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
            if let message = model.state.message { Text(message).mimicForeground(.warning) }
            MacroRunHistory(model: model, macroID: entry.id)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12).frame(width: 340, alignment: .leading)
        .background(theme.color(.surface))
        .onAppear { answers = Dictionary(uniqueKeysWithValues: entry.nodes.filter(\.askAtLaunch).map { ($0.id.uuidString, $0.value) }) }
    }

    @ViewBuilder private var reviewActions: some View {
        Button("Запустить макрос") {
            let id = UUID()
            model.apply(.init(operation: .launch, macroID: entry.id, revision: UInt64(entry.revision), runID: id,
                              conflict: conflict, answers: answers), source: source)
            if model.state.run?.id == id { launched() }
        }
        .buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
        .disabled(model.state.run?.phase.active == true)
        if allowsAlwaysOn, model.showAlwaysOn != nil {
            Button("Всегда сверху") { model.apply(.init(operation: .alwaysOn, macroID: entry.id), source: source) }
                .buttonStyle(MimicAuxiliaryButtonStyle())
        }
    }
}

private struct MacroPreviewRunView: View {
    @ObservedObject var model: MacroPreviewModel
    var macroID: String? = nil
    var allowsAlwaysOn = true
    var lastResult: MacroPreviewModel.Run? = nil
    var source: ProjectContext? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var copiedHandoff = false
    private var theme = MimicTheme()

    private var selectedRun: MacroPreviewModel.Run? {
        model.state.run.flatMap { macroID == nil || $0.macroID == macroID ? $0 : nil } ?? lastResult
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let run = selectedRun {
                Text(run.title).mimicFont(.heading).accessibilityAddTraits(.isHeader)
                Text(run.message).mimicFont(.body)
                    .mimicForeground(run.phase == .working ? .accent : .ink)
                    .fixedSize(horizontal: false, vertical: true)
                if !run.nodes.isEmpty { MacroStageStrip(run: run) }
                switch run.phase {
                case .conflict:
                    if let handoff = run.conflictHandoff, let agent = handoff.agent {
                        Text("Передайте инструкцию в \(agent.displayName). Mimic продолжит после проверки Git.").mimicFont(.caption)
                        Text(handoff.checkoutPath).mimicFont(.caption).textSelection(.enabled)
                        if let failure = run.failure { Text(failure).mimicForeground(.warning) }
                        HStack {
                            Button(copiedHandoff ? "Скопировано" : "Копировать инструкцию") {
                                NSPasteboard.general.clearContents()
                                copiedHandoff = NSPasteboard.general.setString(handoff.instructions, forType: .string)
                            }
                            Button("Проверить rebase") { model.apply(.init(operation: .checkRebase, runID: run.id)) }
                        }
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
                    if let confirmation = run.pushConfirmation {
                        Text((confirmation.remote ?? "Тестовый origin") + " · " + (run.branch ?? model.state.branch))
                        Text(confirmation.oldSHA.isEmpty ? "Новая удалённая ветка" : "Удалённый SHA\n" + confirmation.oldSHA).mimicHelp(confirmation.oldSHA)
                        Text("Локальный SHA\n" + confirmation.newSHA).mimicHelp(confirmation.newSHA)
                        Button("Подтвердить push") {
                            model.apply(.init(operation: .confirmPush, runID: run.id, confirmationID: confirmation.id,
                                              oldSHA: confirmation.oldSHA, newSHA: confirmation.newSHA))
                        }.buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
                    }
                case .interrupted:
                    Button("Продолжить") {
                        model.apply(.init(operation: .resume, runID: run.id))
                    }.buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
                default: EmptyView()
                }
                if let link = model.state.history.first(where: { $0.id == run.id })?.jenkinsURL ?? run.jenkinsURL {
                    Link("Открыть запуск Jenkins", destination: link).mimicFont(.caption)
                }
                if run.phase.active || allowsAlwaysOn && model.showAlwaysOn != nil {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { runActions(for: run) }
                        VStack(alignment: .leading, spacing: 4) { runActions(for: run) }
                    }
                }
                MacroRunHistory(model: model, macroID: run.macroID, excluding: run.id)
            }
            if let message = model.state.message { Text(message).mimicForeground(.warning) }
            Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12).frame(width: 340, alignment: .leading)
        .background(theme.color(.surface))
    }

    @ViewBuilder private func runActions(for run: MacroPreviewModel.Run) -> some View {
        if run.phase.active {
            Button("Отменить макрос") { model.apply(.init(operation: .cancel, runID: run.id)) }
                .buttonStyle(MimicAuxiliaryButtonStyle())
        }
        if allowsAlwaysOn, model.showAlwaysOn != nil {
            Button("Всегда сверху") { model.apply(.init(operation: .alwaysOn, macroID: run.macroID), source: source) }
                .buttonStyle(MimicAuxiliaryButtonStyle())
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

/// Keeps the launch and recovery controls above the recent results in both launcher sizes.
private struct MacroRunHistory: View {
    @ObservedObject var model: MacroPreviewModel
    let macroID: String
    var excluding: UUID? = nil

    var body: some View {
        let items = model.state.history.filter { $0.macroID == macroID && $0.id != excluding }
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
                .frame(maxHeight: 156)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func rows(_ items: [MacroPreviewModel.HistoryItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.summary(item)).mimicFont(.body)
                    if let time = item.startedAt {
                        Text(Date(timeIntervalSince1970: time).formatted(date: .numeric, time: .shortened))
                            .mimicFont(.caption).mimicForeground(.muted)
                    }
                    if let branch = item.branch {
                        Text(branch).mimicFont(.caption).mimicForeground(.muted).lineLimit(2).mimicHelp(branch)
                    }
                    if let url = item.jenkinsURL, url.scheme == "https", url.host != nil, url.user == nil, url.password == nil {
                        Link("Открыть запуск Jenkins", destination: url).mimicFont(.caption)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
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
        return item.step.map { "\(status) · \($0.title) · \(progress)" } ?? "\(status) · \(progress)"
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
    @Environment(\.colorScheme) private var scheme
    @FocusState private var closeFocused: Bool
    @State private var showRun = false
    @State private var showReview = false
    @State private var lastResult: MacroPreviewModel.Run?
    private var theme = MimicTheme()

    private var current: MacroPreviewModel.Run? { model.state.run.flatMap { $0.macroID == macroID ? $0 : nil } }
    private var run: MacroPreviewModel.Run? { current ?? lastResult }

    var body: some View {
        let entry = model.entry(macroID)
        let appearance = entry?.appearance ?? .standard
        let title = entry?.title ?? run?.title ?? "Макрос недоступен"
        let shell = RoundedRectangle(cornerRadius: theme.cardRadius)
        let closeRadius: CGFloat = theme.retro ? 0 : 7
        let insetSurface = theme.color(.raised).opacity(theme.retro ? 1 : 0.88)
        let titleWidth = max(0, width - MimicMetrics.cardInsets.leading - MimicMetrics.cardInsets.trailing - 98)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Text(title).mimicFont(.heading, weight: .semibold).lineLimit(3)
                    .frame(maxWidth: titleWidth, alignment: .leading)
                    .padding(.top, theme.retro ? 3 : 8)
                    .mimicHelp(title).layoutPriority(1)
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .background(insetSurface, in: RoundedRectangle(cornerRadius: closeRadius))
                        .contentShape(Rectangle())
                }
                    .buttonStyle(MimicCaptionButtonStyle(caption: "close"))
                    .focused($closeFocused)
                    .overlay {
                        if closeFocused {
                            RoundedRectangle(cornerRadius: closeRadius)
                                .strokeBorder(theme.retro ? .white : theme.color(.accent), lineWidth: 2)
                                .allowsHitTesting(false)
                        }
                    }
                    .accessibilityLabel("Скрыть окно макроса")
                    .mimicIconHelp("Скрыть окно макроса", focused: closeFocused)
                    .accessibilityIdentifier("macro.activity.close")
            }
            .mimicRetroHeading()
            .frame(minHeight: 56, alignment: .top)
            if run != nil || entry != nil {
                VStack(alignment: .leading, spacing: 6) {
                    if let run {
                        Text(run.message).mimicFont(.body).lineLimit(3).mimicHelp(run.message)
                        MacroStageStrip(run: run) { showRun = true }
                        runFooter(run, canStart: entry != nil && !run.phase.active && model.state.run?.phase.active != true)
                    } else {
                        Button("К запуску") { showReview = true }
                            .disabled(model.state.run?.phase.active == true)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }.buttonStyle(MimicAuxiliaryButtonStyle())
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(insetSurface, in: RoundedRectangle(cornerRadius: theme.retro ? 0 : MimicTheme.metric(.controlRadius)))
            }
        }
        .padding(MimicMetrics.cardInsets)
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            shell.fill(tintedSurface(appearance.tone))
                .overlay(alignment: .topTrailing) {
                    // Keep the illustration behind the controls and outside the layout calculation.
                    Text(appearance.emoji).font(.system(size: 128))
                        .fixedSize()
                        .frame(width: 128, height: 145)
                        .offset(x: 12, y: -28)
                        .opacity(0.40)
                        .accessibilityHidden(true)
                }
                .clipShape(shell)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
        .overlay(shell.strokeBorder(theme.color(.line)).allowsHitTesting(false))
        .modifier(NativeRetroSurface())
        .accessibilityIdentifier("macro.activity.card")
        .background(GeometryReader { proxy in Color.clear.preference(key: MacroActivityHeight.self, value: proxy.size.height) })
        .onPreferenceChange(MacroActivityHeight.self) { measured($0) }
        .onChange(of: current, initial: true) { _, next in
            if let next, !next.phase.active { lastResult = next }
        }
        .popover(isPresented: $showRun, arrowEdge: .top) {
            MacroPreviewRunView(model: model, macroID: macroID, allowsAlwaysOn: false, lastResult: lastResult)
        }
        .popover(isPresented: $showReview, arrowEdge: .top) {
            if let entry {
                MacroPreviewReview(model: model, entry: entry, source: source, allowsAlwaysOn: false) {
                    showReview = false
                }
            }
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
            if canStart { Button("К запуску") { showReview = true } }
        }
    }
}

private struct MacroActivityHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
