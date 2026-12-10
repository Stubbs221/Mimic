// Created by Василий Маслов on 13.10.2026.
import AppKit
import SwiftUI
import MimicCore

/// Approved B23/02 keeps the task bounded; documents and secondary commands open on demand.
struct WorkCardView: View {
    private var theme = MimicTheme()
    @Environment(\.mimicTextScale) private var textScale
    @ObservedObject var model: TaskCoordinator
    @ObservedObject var work: WorkCoordinator
    var full: Bool
    @State private var popup = ""
    @State private var query = ""
    @State private var service = "jira"
    @State private var result = WorkSearchResult()
    @State private var cursors: Set<String> = []
    @State private var document: WorkDocument?
    @State private var request: Task<Void, Never>?
    @State private var feedback = ""
    @State private var failed = false
    @State private var notice = ""
    @State private var selected: Set<String> = []
    @State private var draft = ""
    @State private var reportReady = false
    @FocusState private var searchFocused: Bool
    @FocusState private var focusedService: String?
    private var busy: Bool { request != nil }
    private let owner = "desktop"
    #if DEBUG
    private var fixtureSnapshot: WorkContextSnapshot?
    private var fixtureMode = false
    private var fixturePopupKind = ""
    /// A presentation fixture skips polling and never invokes an Atlassian client.
    init(model: TaskCoordinator, full: Bool, fixturePopup: String, snapshot: WorkContextSnapshot? = nil) {
        self.model = model
        self.work = model.work
        self.full = full
        fixtureSnapshot = snapshot
        fixtureMode = true
        fixturePopupKind = fixturePopup == "reportDraft" ? "report" : fixturePopup
        _query = State(initialValue: "Очень длинное русское название задачи")
        _reportReady = State(initialValue: fixturePopup == "reportDraft")
        _draft = State(initialValue: WorkReport.draft(issue: snapshot?.issue, evidence: []))
        if fixturePopup == "search", let issue = snapshot?.issue {
            _result = State(initialValue: WorkSearchResult(issues: [issue], nextCursor: "fixture"))
            _feedback = State(initialValue: text("work.search.moreFailed"))
            _failed = State(initialValue: true)
        }
        if fixturePopup == "article" {
            _document = State(initialValue: WorkDocument(id: "1", title: "Навигация и возврат", url: "https://example.invalid/page/1",
                content: String(repeating: "Проверка сохраняет выбранную вкладку, положение списка и фокус.\n\n", count: 35), nextOffset: 16000))
            _feedback = State(initialValue: text("work.reader.moreFailed"))
            _failed = State(initialValue: true)
        }
    }
    #endif
    private var snapshot: WorkContextSnapshot {
        #if DEBUG
        if let fixtureSnapshot { return fixtureSnapshot }
        #endif
        return work.contexts.snapshot(owner)
    }
    private var identity: String { [model.project?.path ?? "", model.project?.branch ?? "", model.activeProfile?.revision ?? "", work.preset(project: model.project, profile: model.activeProfile)?.id ?? ""].joined(separator: "\n") }
    init(model: TaskCoordinator, full: Bool) { self.model = model; self.work = model.work; self.full = full }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button((snapshot.issue?.key ?? text("work.choose")) + " ⌄") { show("actions") }
                    .buttonStyle(WorkCardButtonStyle(width: 114, leading: true))
                    .lineLimit(1).truncationMode(.middle).layoutPriority(1)
                Text(status).mimicFont(.caption).foregroundStyle(theme.color(.muted)).lineLimit(1)
                    .mimicHelp(statusDetail)
                Spacer(minLength: 0)
            }
            if let issue = snapshot.issue {
                Button { show("criteria") } label: {
                    Text(issue.title).mimicFont(full ? .workTitle : .body, weight: .semibold)
                        .lineLimit(2).truncationMode(.tail).lineSpacing(2 * textScale)
                        .frame(maxWidth: .infinity, minHeight: (full ? 23 : 34) * textScale, alignment: .topLeading)
                }.buttonStyle(.plain)
                HStack(spacing: 8) {
                    Button(text(full ? "work.context.copy" : "work.context")) { copy(issue.contextText) }
                        .buttonStyle(WorkCardButtonStyle(primary: true, width: full ? 164 : 96))
                    Button(text("work.documents") + (full ? " · \(issue.documents.count)" : "")) { show("documents") }
                        .buttonStyle(WorkCardButtonStyle(width: full ? 128 : nil, fillsWidth: !full))
                }.lineLimit(1)
            } else {
                Text(text("work.phase." + snapshot.phase)).mimicFont(.body).lineLimit(2)
                    .mimicHelp(text("work.phase." + snapshot.phase))
                if snapshot.phase != "loading" {
                    Button(text(snapshot.phase == "choose" || snapshot.phase == "empty" ? "work.choose" : "work.connect")) {
                        if snapshot.phase == "choose" || snapshot.phase == "empty" { openSearch() } else { show("connection") }
                    }.buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
                }
            }
        }.frame(maxWidth: .infinity, alignment: .topLeading)
            .background(PanelControlRegion())
            .mimicPopover(isPresented: Binding(get: { !popup.isEmpty }, set: { if !$0 { show("") } }), width: 426, keepsPresentationOnThemeChange: true, contentOwnsScrolling: true) { popover }
            .task(id: identity + String(model.panelVisible)) {
                #if DEBUG
                if fixtureMode {
                    try? await Task.sleep(for: .milliseconds(200))
                    if !Task.isCancelled { popup = fixturePopupKind }
                    return
                }
                #endif
                show(""); notice = ""; query = ""; document = nil; selected = []; draft = ""
                work.bind(owner: owner, project: model.project, profile: model.activeProfile)
            }
            .accessibilityIdentifier(full ? "work.full" : "work.mini")
    }
    // MARK: - Secondary actions

    private var status: String {
        if !notice.isEmpty { return notice }
        if snapshot.stale { return text("work.stale") }
        if snapshot.phase == "loading" { return text("work.phase.loading") }
        return snapshot.issue?.status ?? ""
    }
    private var statusDetail: String {
        if let error = snapshot.error { return text("work.error." + error.rawValue) }
        return [status, snapshot.fetchedAt?.formatted() ?? "", snapshot.issue?.incomplete == true ? text("work.incomplete") : ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    private var actions: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let issue = snapshot.issue {
                Button(text("work.openJira")) { open(issue.url) }.buttonStyle(RowButtonStyle())
                Button(text("work.criteria") + " · \(issue.requirements.count)") { show("criteria") }.buttonStyle(RowButtonStyle())
                Button(text("work.report")) { openReport() }.buttonStyle(RowButtonStyle())
            }
            Button(text("work.choose")) { openSearch() }.buttonStyle(RowButtonStyle())
            ForEach(snapshot.candidates, id: \.self) { key in Button(key) { select(key) }.buttonStyle(RowButtonStyle()) }
            Button(text("work.search.confluence")) { openSearch("confluence") }.buttonStyle(RowButtonStyle())
            Button(text("refresh")) { run(requiresClient: false) { current in
                await refresh(force: true)
                if current(), let error = snapshot.error { throw error }
            } }.buttonStyle(RowButtonStyle()).disabled(snapshot.phase == "loading" || busy)
            Button(text("work.connect")) { show("connection") }.buttonStyle(RowButtonStyle())
            if feedback.isEmpty, let error = snapshot.error {
                Text(text("work.error." + error.rawValue)).mimicFont(.caption).foregroundStyle(theme.color(.error))
            }
            feedbackView
        }
    }

    private var popupTitle: String {
        if popup == "article", let document { return document.title }
        if popup == "search", service == "confluence" { return text("work.search.confluence") }
        return text("work.popup." + popup)
    }

    private var popover: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(popupTitle).mimicFont(.heading).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                if theme.retro {
                    Button(text("work.close")) { show("") }.buttonStyle(MimicAuxiliaryButtonStyle())
                } else {
                    Button(text("work.close")) { show("") }.buttonStyle(RowButtonStyle())
                }
            }
            ViewThatFits(in: .vertical) {
                popupBody.fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    popupBody.padding(.trailing, theme.retro ? 17 : 0)
                }
                .scrollIndicators(theme.retro ? .hidden : .automatic)
                .mimicRetroScrollbars()
            }
            .id(popup)
            if popup == "article" { articleFooter }
            if popup == "report", reportReady { reportFooter }
        }
        .padding(16)
        .frame(width: 420)
        .frame(maxHeight: 440, alignment: .topLeading)
        .background(theme.color(.surface))
        .mimicFont(.body)
    }

    private var popupBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch popup {
            case "actions": actions
            case "search": search
            case "connection": connection
            case "documents", "reader": documents
            case "article":
                if let content = document?.content, !content.isEmpty {
                    Text(content).textSelection(.enabled).accessibilityIdentifier("work.article")
                }
            case "criteria":
                if let issue = snapshot.issue {
                    if !issue.description.isEmpty { Text(issue.description).textSelection(.enabled) }
                    ForEach(issue.requirements.keys.sorted(), id: \.self) { key in
                        Text(key).mimicFont(.heading)
                        Text(issue.requirements[key] ?? "").textSelection(.enabled)
                    }
                }
            case "report": report
            default: EmptyView()
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var feedbackView: some View {
        if !feedback.isEmpty {
            Text(feedback).mimicFont(.caption).foregroundStyle(theme.color(failed ? .error : .muted))
                .accessibilityIdentifier("work.feedback")
        }
    }

    private var connection: some View {
        VStack(alignment: .leading, spacing: 8) {
            let presets = model.activeProfile?.profile.services?.atlassian ?? []
            if presets.isEmpty { Text(text("work.unconfigured")) }
            ForEach(presets) { preset in
                Button(preset.title + (snapshot.presetID == preset.id ? " ✓" : "")) {
                    work.choose(preset.id, project: model.project, profile: model.activeProfile)
                    show("")
                    Task { await refresh(force: true) }
                }.buttonStyle(MimicAuxiliaryButtonStyle()).disabled(work.connecting)
            }
            if work.connecting {
                Text(text("work.loading")).mimicFont(.caption)
            } else if !work.message.isEmpty {
                Text(work.message).mimicFont(.caption)
            }
            HStack(spacing: 8) {
                Button(text("work.connect")) {
                    Task {
                        await work.connect(project: model.project, profile: model.activeProfile, appearance: model.appearance)
                        await refresh(force: true)
                    }
                }.buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
                Button(text("work.disconnect")) {
                    work.disconnect(project: model.project, profile: model.activeProfile)
                    Task { await refresh(force: true) }
                }.buttonStyle(MimicAuxiliaryButtonStyle())
            }.disabled(work.connecting || presets.isEmpty)
        }
    }

    private var search: some View {
        VStack(alignment: .leading, spacing: 8) {
            searchField
            HStack(spacing: 8) {
                serviceTab("Jira", value: "jira")
                serviceTab("Confluence", value: "confluence")
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(text("work.search.service"))
            .onChange(of: service) { _, _ in resetSearch() }
            .onMoveCommand { direction in
                guard focusedService != nil, direction == .left || direction == .right else { return }
                service = service == "jira" ? "confluence" : "jira"
                focusedService = service
            }
            Button { searchMore() } label: { Text(text("work.search")).frame(width: 76) }
                .buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
                .disabled(busy || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if service == "jira" {
                ForEach(result.issues) { issue in
                    searchResult(issue.key + " · " + issue.title) { select(issue.key) }
                }
            } else {
                ForEach(result.documents) { page in
                    searchResult(page.title) { openArticle(page) }
                }
            }
            feedbackView
            if let cursor = result.nextCursor {
                Button(text("work.more")) { searchMore(cursor: cursor) }.buttonStyle(MimicAuxiliaryButtonStyle()).disabled(busy)
            }
            Button(text("work.connect")) { show("connection") }.buttonStyle(MimicAuxiliaryButtonStyle())
        }
    }

    private var searchField: some View {
        let border = RoundedRectangle(cornerRadius: theme.retro ? 0 : MimicTheme.metric(.controlRadius))
        return TextField(text("work.search.placeholder"), text: $query)
            .textFieldStyle(.plain)
            .padding(.horizontal, theme.retro ? 0 : 12)
            .frame(minHeight: theme.retro ? 26 : 32)
            .background(theme.color(.paper), in: border)
            .overlay {
                if !theme.retro { border.strokeBorder(theme.color(.line)) }
            }
            .mimicInput(cornerRadius: MimicTheme.metric(.controlRadius))
            .focused($searchFocused)
            .onSubmit { searchMore() }
            .task { searchFocused = true }
            .onChange(of: query) { _, _ in resetSearch() }
    }

    private func serviceTab(_ title: String, value: String) -> some View {
        Button { service = value } label: { Text(title).frame(maxWidth: .infinity) }
            .buttonStyle(TileGridButtonStyle(primary: service == value, selected: service == value))
            .focused($focusedService, equals: value)
            .accessibilityAddTraits(service == value ? .isSelected : [])
    }

    @ViewBuilder private func searchResult(_ title: String, action: @escaping () -> Void) -> some View {
        let button = Button(action: action) {
            Text(title).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
        }
        if theme.retro {
            button.buttonStyle(NativeRetroPrimitiveButtonStyle(height: 32))
        } else {
            button.buttonStyle(RowButtonStyle(contentInsets: EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12)))
        }
    }

    private var documents: some View {
        VStack(alignment: .leading, spacing: 8) {
            let pages = snapshot.issue?.documents ?? []
            if pages.isEmpty { Text(text("work.documents.empty")).foregroundStyle(theme.color(.muted)) }
            ForEach(pages) { page in
                if popup == "reader" {
                    Button(page.title) { openArticle(page) }.buttonStyle(RowButtonStyle())
                } else {
                    HStack(spacing: 8) {
                        Button(page.title + " ↗") { open(page.url) }
                            .buttonStyle(RowButtonStyle()).frame(maxWidth: .infinity, alignment: .leading)
                        Button { copy(page.url, message: "work.link.copied") } label: { Image(systemName: "doc.on.doc") }
                            .buttonStyle(MimicAuxiliaryButtonStyle(height: 32, horizontalPadding: 8))
                            .accessibilityLabel(text("work.link.copy") + " · " + page.title)
                            .mimicActionHelp(text("work.link.copy"), describing: true)
                    }
                }
            }
            feedbackView
            if popup == "documents" {
                if !pages.isEmpty {
                    Button(text("work.readHere")) { show("reader") }.buttonStyle(MimicAuxiliaryButtonStyle())
                }
                Button(text("work.search.confluence")) { openSearch("confluence") }.buttonStyle(MimicAuxiliaryButtonStyle())
            }
        }
    }

    @ViewBuilder private var articleFooter: some View {
        if let document {
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                if document.incomplete {
                    Text(text("work.incomplete")).mimicFont(.caption).foregroundStyle(theme.color(.muted))
                }
                feedbackView
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { articleActions(document) }
                    VStack(alignment: .leading, spacing: 8) { articleActions(document) }
                }
            }
        }
    }

    @ViewBuilder private func articleActions(_ page: WorkDocument) -> some View {
        if let offset = page.nextOffset {
            Button(text(offset == 0 ? "work.retry" : "work.more")) { load(page, offset: offset) }.buttonStyle(MimicAuxiliaryButtonStyle()).disabled(busy)
        }
        Button(text("work.openOriginal")) { open(page.url) }.buttonStyle(MimicAuxiliaryButtonStyle())
    }

    private var report: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(reportEvidence) { evidence in
                Toggle(evidence.title + " · " + evidence.result, isOn: Binding(get: { selected.contains(evidence.id) }, set: {
                    if $0 { selected.insert(evidence.id) } else { selected.remove(evidence.id) }
                })).toggleStyle(MimicCheckboxStyle())
            }
            Button(text("work.report.prepare")) {
                let previous = draft, evidence = selected.sorted()
                run(requiresClient: false) { current in
                    let prepared = try await model.workReport(owner: owner, project: model.project, selected: evidence)
                    guard current() else { return }
                    if draft == previous { draft = prepared }
                    reportReady = true
                }
            }.buttonStyle(MimicAuxiliaryButtonStyle()).disabled(busy)
            if reportReady {
                TextEditor(text: $draft).frame(height: 180).mimicInput()
                    .accessibilityLabel(text("work.report")).accessibilityIdentifier("work.report.editor")
            } else {
                feedbackView
            }
        }
    }

    private var reportEvidence: [WorkReportEvidence] {
        #if DEBUG
        if fixtureMode {
            return [
                .init(id: "build", title: "Сборка · DemoApp", result: "завершена"),
                .init(id: "simulator", title: "Симулятор", result: "критерии не проверены")
            ]
        }
        #endif
        return model.workEvidence(project: model.project)
    }

    private var reportFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            feedbackView
            Button {
                copy(draft, message: "work.report.copied")
            } label: { Text(text("work.copy")).frame(width: 206) }
                .buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
            Button {
                copy(text("work.agent.prompt") + "\n\n" + draft, message: "work.report.copied")
            } label: { Text(text("work.agent.request")).frame(width: 206) }
                .buttonStyle(MimicAuxiliaryButtonStyle())
        }.disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    // MARK: - Presentation-owned requests

    private func show(_ kind: String) {
        request?.cancel()
        request = nil
        feedback = ""
        failed = false
        popup = kind
    }

    private func openSearch(_ initialService: String = "jira") {
        query = ""
        service = initialService
        resetSearch()
        show("search")
    }

    private func resetSearch() {
        request?.cancel()
        request = nil
        result = .init()
        cursors = []
        feedback = ""
    }

    private func openReport() {
        selected = []
        draft = ""
        reportReady = false
        show("report")
    }

    private func refresh(force: Bool = false) async {
        await work.refresh(owner: owner, project: model.project, profile: model.activeProfile, force: force)
    }

    private func open(_ value: String) {
        guard let url = URL(string: value), url.scheme == "https" else { return }
        NSWorkspace.shared.open(url)
    }

    private func copy(_ value: String, message: String = "work.copied") {
        NSPasteboard.general.clearContents()
        let copied = NSPasteboard.general.setString(value, forType: .string)
        let status = text(copied ? message : "work.copy.failed")
        if popup.isEmpty { notice = status }
        else { feedback = status; failed = !copied }
    }

    private func select(_ key: String) {
        run { current in
            try work.contexts.select(key, owner: owner)
            await work.contexts.refresh(owner, force: true)
            guard current() else { return }
            if let error = snapshot.error { throw error }
            show("")
        }
    }

    private func searchMore(cursor: String? = nil) {
        let requestedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines), requestedService = service
        guard !requestedQuery.isEmpty, !busy else { return }
        if cursor == nil { resetSearch() }
        run(failure: cursor == nil ? nil : "work.search.moreFailed") { current in
            let client = try work.contexts.client(owner)
            let page: WorkSearchResult
            if requestedService == "jira", cursor == nil, let preset = work.contexts.preset(owner),
               let key = try? WorkReference.issue(requestedQuery, preset: preset) {
                page = .init(issues: [try await client.issue(key)])
            } else {
                page = try await client.search(requestedQuery, service: requestedService, cursor: cursor)
            }
            guard current(), query.trimmingCharacters(in: .whitespacesAndNewlines) == requestedQuery, service == requestedService else { return }
            if let cursor { cursors.insert(cursor) }
            var issueKeys = Set(result.issues.map(\.id)), pageIDs = Set(result.documents.map(\.id))
            result.issues.append(contentsOf: page.issues.filter { issueKeys.insert($0.id).inserted })
            result.documents.append(contentsOf: page.documents.filter { pageIDs.insert($0.id).inserted })
            result.nextCursor = page.nextCursor.flatMap { $0.isEmpty || cursors.contains($0) ? nil : $0 }
            feedback = result.issues.isEmpty && result.documents.isEmpty && result.nextCursor == nil ? text("work.search.empty") : ""
        }
    }

    private func openArticle(_ page: WorkDocument) {
        document = page
        document?.content = nil
        document?.nextOffset = 0
        show("article")
        load(page, offset: 0)
    }

    private func load(_ page: WorkDocument, offset: Int) {
        run(failure: offset == 0 ? "work.reader.failed" : "work.reader.moreFailed") { current in
            var next = try await work.contexts.client(owner).page(page.id, offset: offset)
            guard current() else { return }
            if offset > 0 {
                guard page.version == nil || next.version == nil || page.version == next.version else { throw AtlassianError.staleContext }
                next.content = (document?.content ?? "") + (next.content ?? "")
            }
            if let following = next.nextOffset, following <= offset { next.nextOffset = nil }
            document = next
            feedback = ""
        }
    }

    private func run(requiresClient: Bool = true, failure: String? = nil,
                     _ body: @escaping @MainActor (@MainActor () -> Bool) async throws -> Void) {
        guard request == nil else { return }
        let project = model.project, profile = model.activeProfile, kind = popup, ownerIdentity = identity
        let current: @MainActor () -> Bool = { !Task.isCancelled && identity == ownerIdentity && popup == kind }
        failed = false
        feedback = text("work.loading")
        request = Task {
            defer {
                if current() {
                    request = nil
                    if feedback == text("work.loading") { feedback = "" }
                }
            }
            do {
                if requiresClient {
                    guard await work.prepareRead(owner: owner, project: project, profile: profile), current() else { return }
                }
                try await body(current)
            } catch {
                guard current() else { return }
                let label = text("work.error." + ((error as? AtlassianError)?.rawValue ?? "network"))
                feedback = [failure.map { text($0) }, label].compactMap { $0 }.joined(separator: " ")
                failed = true
            }
        }
    }
}
/// B23 uses fixed control slots and transparent secondary commands in both compact sizes.
private struct WorkCardButtonStyle: PrimitiveButtonStyle {
    var primary = false
    var width: CGFloat?
    var fillsWidth = false
    var leading = false
    private var theme = MimicTheme()
    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if theme.retro {
            Button(configuration).buttonStyle(NativeRetroPrimitiveButtonStyle(height: 28))
        } else {
            Button(configuration).buttonStyle(WorkCardButtonArtwork(primary: primary, width: width, fillsWidth: fillsWidth, leading: leading))
                .focusEffectDisabled()
        }
    }
}

private struct WorkCardButtonArtwork: ButtonStyle {
    var primary: Bool
    var width: CGFloat?
    var fillsWidth: Bool
    var leading: Bool
    private var theme = MimicTheme()
    @Environment(\.mimicTextScale) private var scale
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.mimicFont(.body, weight: .semibold).lineLimit(1)
            .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: leading ? .leading : .center)
            .padding(.horizontal, 8).frame(width: width, height: 32 * scale, alignment: leading ? .leading : .center)
            .foregroundStyle(theme.color(primary ? .surface : .ink))
            .background(primary ? theme.color(.ink) : hovered ? theme.color(.accentSoft) : .clear, in: RoundedRectangle(cornerRadius: 10))
            .mimicFocusOutline(enabled && focused, inverted: primary)
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.75 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 10)).onHover { hovered = $0 }
    }
}
