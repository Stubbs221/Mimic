// Created by Василий Маслов on 16.10.2026.
import AppKit
import SwiftUI
import MimicCore

/// Draft ownership matches the desktop surface; network results never become a serialized task.
@MainActor final class ServiceToolForm: ObservableObject {
    @Published var uid = ""
    @Published var actionID: String
    @Published var variantID: String
    @Published var drafts: [String: [String: String]] = [:]
    @Published var recent: [BridgeValue] = []
    @Published var context: ServiceToolContext
    @Published var result: BridgeValue = .null
    @Published var pending = false
    @Published var resultWasEdited = false
    private var hasConfirmedEnvironment = false
    private var unconfirmedUIDEdited = false
    private var unconfirmedFields: [String: [String: String]] = [:]
    @Published var message = "" {
        didSet { model.panelCondition("service." + tool.id, "panel.notice.tool", message, project: project) }
    }
    let tool: ServiceTool
    unowned let model: TaskCoordinator
    private let project: ProjectContext
    private let snapshot: ProfileSnapshot
    private var scope: String { ServiceToolCoordinator.scope(owner: "desktop", tool: tool.id, context: context) }
    var action: ServiceTool.Action { tool.actions.first { $0.id == actionID } ?? tool.actions[0] }
    var variant: ServiceTool.Variant { action.variants.first { $0.id == variantID } ?? action.variants[0] }
    var key: String { action.id + ":" + variant.id }
    var hasAction: Bool { !actionID.isEmpty }
    var normalizedUID: String { uid.trimmingCharacters(in: .whitespacesAndNewlines) }
    var returnedUID: String {
        result["secretPayload"] == .bool(true) ? "" : ServiceToolCoordinator.string(result["data"]["uid"])
    }
    var resultUID: String {
        let requested = ServiceToolCoordinator.string(result["uid"])
        return requested.isEmpty ? returnedUID : requested
    }
    var resultIsCurrent: Bool {
        guard result != .null, hasAction, !resultWasEdited, result["actionID"].string == actionID,
              result["variantID"].string == variantID else { return false }
        return resultUID.isEmpty || resultUID == normalizedUID
    }
    init(model: TaskCoordinator, tool: ServiceTool, project: ProjectContext, snapshot: ProfileSnapshot) {
        self.model = model; self.tool = tool; self.project = project; self.snapshot = snapshot
        actionID = ""; variantID = ""
        context = model.serviceContext(tool: tool, project: project, snapshot: snapshot, selection: model.serviceSettingsSelection(checkout: project.path, panelID: tool.source.panelID))
        hasConfirmedEnvironment = !context.namespace.isEmpty
        if hasConfirmedEnvironment { load() }
    }
    // MARK: - Drafts and confirmed routing

    private func load(updateUID: Bool = true) {
        let value = model.serviceTools.state(scope: scope)
        if updateUID { uid = value["uid"].string ?? "" }
        recent = value["recent"].array ?? []
        result = value["result"]
        drafts = value["drafts"].object?.mapValues { $0.object?.compactMapValues(\.string) ?? [:] } ?? [:]
    }
    func refresh() {
        guard model.project == project, model.activeProfile == snapshot else { return }
        let next = model.serviceContext(tool: tool, project: project, snapshot: snapshot, selection: model.serviceSettingsSelection(checkout: project.path, panelID: tool.source.panelID))
        guard next != context else { return }
        let initialConfirmation = !hasConfirmedEnvironment && !next.namespace.isEmpty
        let preparedUID = initialConfirmation && unconfirmedUIDEdited ? uid : nil
        let preparedFields = initialConfirmation ? unconfirmedFields : [:]
        context = next
        message = ""
        if !hasConfirmedEnvironment && next.namespace.isEmpty { return }
        resultWasEdited = false
        load()
        if initialConfirmation {
            hasConfirmedEnvironment = true
            unconfirmedUIDEdited = false
            unconfirmedFields = [:]
            if let preparedUID { uid = preparedUID }
            for (key, fields) in preparedFields { drafts[key, default: [:]].merge(fields) { _, value in value } }
            if preparedUID != nil || !preparedFields.isEmpty { save() }
        }
    }
    func save(clearRecent: Bool = false) {
        guard !context.namespace.isEmpty, normalizedUID.isEmpty || ServiceToolCoordinator.validUID(normalizedUID) else { return }
        do { try model.serviceTools.save(scope: scope, tool: tool, uid: normalizedUID, drafts: drafts, clearRecent: clearRecent); if clearRecent { recent = [] } }
        catch { message = text("service.invalid") }
    }
    func select(_ id: String) {
        actionID = id
        variantID = hasAction ? action.variants[0].id : ""
        message = ""
    }

    func updateUID(_ value: String) {
        uid = value
        message = ""
        if !hasConfirmedEnvironment { unconfirmedUIDEdited = true }
        save()
    }

    func value(_ field: ServiceTool.Field) -> String { drafts[key]?[field.id] ?? field.resolvedValue(nil, appVersion: context.appVersion) }

    func binding(_ field: ServiceTool.Field) -> Binding<String> {
        Binding(get: { self.value(field) }, set: { value in
            self.drafts[self.key, default: [:]][field.id] = value
            if !self.hasConfirmedEnvironment { self.unconfirmedFields[self.key, default: [:]][field.id] = value }
            self.resultWasEdited = true
            self.message = ""
            self.save()
        })
    }

    var invalidField: ServiceTool.Field? {
        hasAction ? variant.fields.first { !$0.accepts($0.resolvedValue(value($0), appVersion: context.appVersion)) } : nil
    }

    var validationMessage: String? {
        if context.namespace.isEmpty { return text("service.noEnvironment") }
        if !hasAction { return text("service.chooseAction") }
        if action.usesUID && !ServiceToolCoordinator.validUID(normalizedUID) { return text("service.enterUID") }
        if let invalidField { return String(format: text("service.checkField"), serviceFieldTitle(invalidField)) }
        return nil
    }

    var valid: Bool { validationMessage == nil }
    func chooseRecent(_ value: BridgeValue) {
        updateUID(value["uid"].string ?? "")
        let contact = value["contact"].string ?? ""
        if !contact.contains("@"), !contact.isEmpty {
            for action in tool.actions { for variant in action.variants where variant.fields.contains(where: { $0.id == "phone" }) { drafts[action.id + ":" + variant.id, default: [:]]["phone"] = contact } }
        }
        save()
    }
    // MARK: - Request and result

    func run() async {
        guard !pending, !model.admissionsClosed, valid else { return }
        pending = true; message = ""; defer { pending = false }
        let captured = context, capturedScope = scope, id = UUID()
        do {
            try model.verifyServiceProfile(snapshot)
            var next = try model.serviceTools.start(owner: "desktop", tool: tool, context: captured, actionID: action.id, variantID: variant.id, uid: normalizedUID, values: drafts[key] ?? [:], requestID: id) { [weak self] in
                guard let self, self.model.project == self.project, self.model.activeProfile == self.snapshot else { return false }
                return self.model.serviceContext(tool: self.tool, project: self.project, snapshot: self.snapshot, selection: self.model.serviceSettingsSelection(checkout: self.project.path, panelID: self.tool.source.panelID)) == captured
            }
            while next["phase"].string == "pending" {
                try await Task.sleep(for: .milliseconds(200))
                next = model.serviceTools.result(scope: capturedScope, requestID: id)
            }
            refresh(); guard context == captured else { return }
            if action.returnsUID, next["phase"].string == "success" {
                let value = ServiceToolCoordinator.string(next["data"]["uid"])
                if !value.isEmpty { uid = value }
            }
            recent = model.serviceTools.state(scope: scope)["recent"].array ?? []
            result = next
            resultWasEdited = false
            if ["failed", "error", "unknown"].contains(next["phase"].string ?? "") {
                model.panelNotices.insert(.init("service.run", project: project, messageKey: "panel.notice.tool"))
            }
            if let selected = recent.first(where: { $0["uid"].string == uid }) { chooseRecent(selected) }
        } catch ServiceToolError.persistence { message = text("service.persistence") }
        catch { message = text("service.invalid") }
    }
}

/// The profile supplies the choices and default. The visible input always shows the identifier sent.
private func serviceFieldTitle(_ field: ServiceTool.Field) -> String {
    switch field.id {
    case "subscription_id": text("service.subscriptionID")
    case "finish_time" where field.kind == .datetime: text("service.endDate")
    default: field.title
    }
}

struct ServiceToolView: View {
    @Environment(\.mimicTextScale) private var scale
    @StateObject private var form: ServiceToolForm
    @State private var showingRecent = false
    @State private var extras = false
    @State private var copyMessage = ""
    @State private var showingResult = false
    @State private var reveal = false
    private let live: Bool
    private let titleVisible: Bool
    private let full: Bool
    private let environment: (present: Bool, open: () -> Void)?
    private let toggle: (() -> Void)?

    init(model: TaskCoordinator, tool: ServiceTool, project: ProjectContext, snapshot: ProfileSnapshot, titleVisible: Bool, full: Bool, environment: (present: Bool, open: () -> Void)?, toggle: @escaping () -> Void) {
        _form = StateObject(wrappedValue: ServiceToolForm(model: model, tool: tool, project: project, snapshot: snapshot))
        live = true
        self.titleVisible = titleVisible
        self.full = full
        self.environment = environment
        self.toggle = toggle
    }

    init(form: ServiceToolForm, full: Bool = false) {
        _form = StateObject(wrappedValue: form)
        live = false
        titleVisible = true
        self.full = full
        environment = nil
        toggle = nil
    }

    private var theme = MimicTheme()
    private var compactFields: [ServiceTool.Field] { form.hasAction ? form.tool.compactFields(for: form.variant) : [] }
    private var extraFields: [ServiceTool.Field] { form.variant.fields.filter { field in !compactFields.contains(where: { $0.id == field.id }) } }
    private var phase: String { form.result["phase"].string ?? "unavailable" }
    private var status: String { text("service." + phase) }
    private var statusTone: PanelColorRole {
        switch phase {
        case "success": .success
        case "unknown", "stale", "persistence": .warning
        default: .error
        }
    }
    private var controlHeight: CGFloat { (theme.retro ? 23 : MimicTheme.metric(.compactControlHeight)) * scale }
    private var popupContext: String {
        [form.action.title, form.normalizedUID.isEmpty ? "" : "UID " + form.normalizedUID]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
    private var detailsLabel: String { text(form.resultIsCurrent ? "service.details" : "service.pastResult") }
    private var contextLabel: String {
        let action = form.tool.actions.first { $0.id == form.result["actionID"].string }?.title ?? ""
        return [action, form.resultUID.isEmpty ? "" : "UID " + form.resultUID].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4 * scale) {
            header
            let selectorLayout = scale > 1.3
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3 * scale))
                : AnyLayout(HStackLayout(spacing: 6 * scale))
            selectorLayout {
                if !form.hasAction || form.action.usesUID { uidField }
                actionMenu
            }.frame(minHeight: controlHeight)
            if form.context.namespace.isEmpty { environmentRecovery }
            else if form.hasAction {
                VStack(alignment: .leading, spacing: 3 * scale) {
                    HStack(alignment: .top, spacing: 6 * scale) {
                        if form.action.variants.count > 1 { variantPicker }
                        ForEach(compactFields) { field in editor(field) }
                    }
                }.disabled(form.pending)
            }
            footer.padding(.top, 2)
        }.controlSize(.small).mimicFont(.caption).background(PanelControlRegion())
            .onChange(of: form.actionID) { _, _ in extras = false }
            .onChange(of: form.context) { _, _ in
                extras = false; showingRecent = false; showingResult = false; reveal = false; copyMessage = ""
            }
            .onReceive(form.model.serviceSettingsChanges) { _ in if live { form.refresh() } }
    }

    // MARK: - Compact form

    private var header: some View {
        HStack(spacing: 4 * scale) {
            if titleVisible {
                Button { toggle?() } label: {
                    Text(form.tool.title).lineLimit(1).mimicFont(.heading)
                }.buttonStyle(.plain).background(PanelDragHeaderRegion()).layoutPriority(1)
            }
            Spacer(minLength: 0)
            if !form.context.namespace.isEmpty {
                Text(form.context.namespace).lineLimit(1).foregroundStyle(.secondary)
                    .mimicHelp(form.context.namespace).accessibilityLabel(text("service.environment") + ": " + form.context.namespace)
            }
            Button { showingRecent = true } label: {
                Image(systemName: "clock").frame(width: 20 * scale, height: 20 * scale)
            }
            .buttonStyle(MimicAuxiliaryButtonStyle(height: 20, horizontalPadding: 0))
            .accessibilityLabel(text("service.recent")).mimicIconHelp(text("service.recent"))
            .disabled(form.pending || form.context.namespace.isEmpty)
            .mimicPopover(isPresented: $showingRecent, width: 288, keepsPresentationOnThemeChange: true) { recentUsers }
        }.frame(minHeight: 19 * scale)
    }

    private var uidField: some View {
        HStack(spacing: 4 * scale) {
            Text("UID").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("", text: Binding(get: { form.uid }, set: form.updateUID))
                .textFieldStyle(.plain).accessibilityLabel("UID").mimicHelp(form.uid)
        }.padding(.horizontal, theme.retro ? 0 : 6 * scale)
            .frame(width: (full ? 152 : 88) * scale, height: controlHeight)
            .serviceFieldSurface(theme: theme)
            .mimicInput(cornerRadius: MimicTheme.metric(.controlRadius))
            .disabled(form.pending)
    }

    private var actionMenu: some View {
        Menu {
            let groups = form.tool.actions.compactMap(\.group).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            ForEach(groups, id: \.self) { group in
                Section(group) { ForEach(form.tool.actions.filter { $0.group == group }) { actionRow($0) } }
            }
            ForEach(form.tool.actions.filter { $0.group == nil }) { actionRow($0) }
        } label: {
            HStack(spacing: 4) {
                Text(form.hasAction ? form.action.title : text("service.chooseAction"))
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .mimicMenu(form.hasAction ? form.action.title : text("service.chooseAction"),
                   items: form.tool.actions.map { action in
            .init(action.title, id: action.id, checked: form.actionID == action.id) { form.select(action.id) }
        })
        .padding(.horizontal, theme.retro ? 0 : 6)
        .frame(height: controlHeight)
        .serviceFieldSurface(theme: theme)
        .accessibilityLabel(text("service.action"))
        .disabled(form.pending)
    }

    private func actionRow(_ action: ServiceTool.Action) -> some View {
        Button { form.select(action.id) } label: {
            if form.actionID == action.id { Label(action.title, systemImage: "checkmark") }
            else { Text(action.title) }
        }
    }

    private var variantPicker: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(text("service.mode")).foregroundStyle(.secondary)
            Picker(text("service.mode"), selection: $form.variantID) {
                ForEach(form.action.variants) { Text($0.title).tag($0.id) }
            }.labelsHidden()
                .mimicSelection(text("service.mode"), selection: $form.variantID,
                                options: form.action.variants.map { .init($0.title, $0.id) }, labelsHidden: true)
        }
    }

    private var environmentRecovery: some View {
        VStack(alignment: .leading, spacing: 2 * scale) {
            Text(text("service.noEnvironment")).lineLimit(1)
            if let environment { Button(text(environment.present ? "service.openEnvironment" : "service.addEnvironment"), action: environment.open).buttonStyle(.link) }
        }.padding(.horizontal, 7 * scale).padding(.vertical, 3 * scale)
            .frame(maxWidth: .infinity, alignment: .leading).background(theme.color(.accentSoft), in: RoundedRectangle(cornerRadius: 7))
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 2 * scale) {
            HStack(spacing: 4 * scale) {
                if form.resultIsCurrent && !form.pending {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(text(phase == "unknown" ? "service.unknown.short" : "service." + phase))
                            .lineLimit(1).mimicForeground(statusTone).mimicHelp(status)
                        let detail = phase == "unknown" ? text("service.unknown.secondary") : contextLabel
                        if !detail.isEmpty { Text(detail).lineLimit(1).mimicForeground(.muted).mimicHelp(detail) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Button { Task { await form.run() } } label: {
                        Text(form.pending ? text("service.pending") : form.hasAction ? form.action.title : text("service.run"))
                            .lineLimit(scale > 1.3 ? 2 : 1)
                            .fixedSize(horizontal: false, vertical: true)
                    }.buttonStyle(TileGridButtonStyle(primary: true, height: theme.retro ? 23 : 28, horizontalPadding: 8))
                        .disabled(!form.valid || form.pending || form.model.admissionsClosed)
                    Spacer(minLength: 0)
                    if form.hasAction && (!extraFields.isEmpty || form.context.namespace.isEmpty) {
                        Button { extras = true } label: {
                            if full || theme.retro { Text(text("service.extra")).lineLimit(1) }
                            else { Image(systemName: "ellipsis").frame(width: 20) }
                        }
                        .buttonStyle(MimicAuxiliaryButtonStyle(height: theme.retro ? 23 : 28, horizontalPadding: 6))
                        .accessibilityLabel(text("service.extra"))
                        .mimicIconHelp(full || theme.retro ? "" : text("service.extra"))
                        .disabled(form.pending)
                        .mimicPopover(isPresented: $extras, width: 288, keepsPresentationOnThemeChange: true) { additionalFields }
                    }
                }
                if form.result != .null && !form.pending {
                    Button { reveal = false; copyMessage = ""; showingResult = true } label: {
                        if form.resultIsCurrent || full { Text(detailsLabel).lineLimit(1) }
                        else { Image(systemName: "clock.arrow.circlepath") }
                    }.buttonStyle(MimicAuxiliaryButtonStyle(height: theme.retro ? 23 : 28, horizontalPadding: 8))
                        .accessibilityLabel(detailsLabel)
                        .mimicPopover(isPresented: $showingResult, width: 400, keepsPresentationOnThemeChange: true) { resultDetails }
                }
            }
            if !form.pending && !form.resultIsCurrent,
               let message = form.message.isEmpty ? (form.context.namespace.isEmpty ? nil : form.validationMessage) : form.message {
                Text(message).lineLimit(1)
                    .mimicForeground(form.hasAction ? .warning : .muted)
                    .mimicHelp(message)
            }
        }
    }

    // MARK: - Retained auxiliary windows

    private func popupHeading(_ key: String, close: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(text(key)).mimicFont(.heading).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            Button(text("service.close"), action: close)
                .buttonStyle(MimicAuxiliaryButtonStyle(height: 26, horizontalPadding: 8))
                .keyboardShortcut(.cancelAction)
        }
    }

    private var recentUsers: some View {
        VStack(alignment: .leading, spacing: 8) {
            popupHeading("service.recent") { showingRecent = false }
            if form.recent.isEmpty { Text(text("service.recent.empty")).mimicForeground(.muted) }
            else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(form.recent.enumerated()), id: \.offset) { _, item in
                            Button(ServiceToolCoordinator.string(item["uid"]) + " · " + ServiceToolCoordinator.string(item["contact"])) {
                                form.chooseRecent(item)
                                showingRecent = false
                            }
                            .buttonStyle(RowButtonStyle(foreground: theme.color(.ink)))
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }.frame(maxHeight: 150).mimicRetroScrollbars()
            }
            Button(text("service.clearRecent")) { form.save(clearRecent: true) }
                .buttonStyle(MimicAuxiliaryButtonStyle()).disabled(form.recent.isEmpty)
        }.padding(12).frame(width: 288, alignment: .leading).background(theme.color(.surface))
    }

    private var additionalFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            popupHeading("service.extra") { extras = false }
            Text(popupContext).mimicFont(.caption).mimicForeground(.muted)
            let fields = form.context.namespace.isEmpty ? form.variant.fields : extraFields
            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: 8) { ForEach(fields) { editor($0) } }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) { ForEach(fields) { editor($0) } }
                }.mimicRetroScrollbars()
            }.frame(maxHeight: 228)
        }.padding(12).frame(width: 288, alignment: .leading).background(theme.color(.surface))
    }

    @ViewBuilder private func editor(_ field: ServiceTool.Field) -> some View {
        let title = serviceFieldTitle(field)
        VStack(alignment: .leading, spacing: 1) {
            if field.kind == .boolean {
                Toggle(title, isOn: Binding(get: { form.value(field) == "true" }, set: { form.binding(field).wrappedValue = String($0) }))
                    .lineLimit(1)
            } else {
                Text(title).lineLimit(scale > 1.3 ? 2 : 1).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.secondary).mimicHelp(title).accessibilityHidden(true)
                if let choices = field.choices, field.customChoice != true {
                    Picker(title, selection: form.binding(field)) {
                        if !field.required && !choices.contains(where: { $0.value.isEmpty }) { Text("—").tag("") }
                        ForEach(choices, id: \.value) { Text($0.title).tag($0.value) }
                    }.labelsHidden().mimicSelection(title, selection: form.binding(field), options: choices.map { .init($0.title, $0.value) }, labelsHidden: true)
                } else {
                    HStack(spacing: 1) {
                        if field.secret { SecureField("", text: form.binding(field)).textFieldStyle(.plain).accessibilityLabel(title) }
                        else {
                            TextField(field.kind == .datetime ? text("service.date.empty") : "", text: form.binding(field))
                                .textFieldStyle(.plain).accessibilityLabel(title)
                        }
                        if let choices = field.choices, !choices.isEmpty {
                            Menu {
                                ForEach(choices, id: \.value) { item in
                                    Button("\(item.title) · \(item.value)") { form.binding(field).wrappedValue = item.value }
                                }
                            } label: { Image(systemName: "chevron.down") }
                                .menuIndicator(.hidden).fixedSize().accessibilityLabel(title + " · " + text("service.presets")).mimicIconHelp(title + " · " + text("service.presets"))
                        }
                    }.padding(.horizontal, theme.retro ? 0 : 8)
                        .frame(minHeight: controlHeight)
                        .serviceFieldSurface(theme: theme)
                        .mimicInput(cornerRadius: MimicTheme.metric(.controlRadius))
                        .mimicHelp(field.kind == .datetime ? text("service.dateHelp") : "")
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Result details and explicit secret reveal

    private var resultDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            popupHeading(secretPayload || containsSecret ? "service.result.secret" : "service.result") { showingResult = false }
            if !contextLabel.isEmpty { Text(contextLabel).mimicFont(.heading) }
            Text(status + (form.result["namespace"].string.map { " · " + $0 } ?? ""))
            if let id = form.result["subscriptionID"].string { Text(text("service.subscriptionID") + ": " + id).textSelection(.enabled) }
            ForEach(["uid", "email", "phone", "password", "session", "token", "code", "auth_code"], id: \.self) { key in
                let value = ServiceToolCoordinator.string(form.result["data"][key])
                if !value.isEmpty {
                    let hidden = (secretPayload || isSecret(key)) && !reveal
                    HStack {
                        Text(key)
                        Text(hidden ? "••••••" : value).textSelection(.enabled)
                            .lineLimit(2).layoutPriority(1)
                        Spacer(minLength: 4)
                        Button(text("service.copy")) { copy(value) }
                            .buttonStyle(MimicAuxiliaryButtonStyle(height: 28))
                            .fixedSize().disabled(hidden)
                    }
                }
            }
            if secretPayload || containsSecret {
                Toggle(text("service.reveal"), isOn: $reveal).toggleStyle(MimicCheckboxStyle())
            }
            ScrollView {
                Text(jsonResult).mimicRetrofittedFont(.system(size: 11, design: .monospaced), role: .caption)
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }.frame(minHeight: 62, maxHeight: 128).mimicRetroScrollbars().serviceFieldSurface(theme: theme)
            HStack(spacing: 8) {
                Button(text("service.copyJSON")) { copy(jsonResult) }.buttonStyle(MimicAuxiliaryButtonStyle())
                if !copyMessage.isEmpty { Text(copyMessage).mimicFont(.caption).mimicForeground(.muted) }
            }
        }.padding(12).frame(width: 400, alignment: .leading).background(theme.color(.surface))
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        copyMessage = text(NSPasteboard.general.setString(value, forType: .string) ? "service.copied" : "service.copy.failed")
    }

    private func isSecret(_ key: String) -> Bool {
        ["password", "session", "token", "auth_code", "code"].contains { key.lowercased().contains($0) }
    }

    private var secretPayload: Bool { form.result["secretPayload"] == .bool(true) }

    private var containsSecret: Bool {
        func inspect(_ value: BridgeValue) -> Bool {
            switch value {
            case .object(let fields): fields.contains { isSecret($0.key) || inspect($0.value) }
            case .array(let values): values.contains(where: inspect)
            default: false
            }
        }
        return inspect(form.result["data"])
    }

    private var jsonResult: String {
        func redact(_ value: BridgeValue) -> BridgeValue {
            switch value {
            case .object(let fields):
                return .object(fields.reduce(into: [:]) { result, pair in result[pair.key] = isSecret(pair.key) ? .string("••••••") : redact(pair.value) })
            case .array(let values): return .array(values.map(redact))
            default: return value
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = form.result["data"]
        let presentation = reveal ? data : secretPayload ? .string("••••••") : redact(data)
        return String(decoding: (try? encoder.encode(presentation)) ?? Data(), as: UTF8.self)
    }
}

private extension View {
    /// B and R1 retain the same editor and bindings across appearance changes.
    func serviceFieldSurface(theme: MimicTheme) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.retro ? 0 : MimicTheme.metric(.controlRadius))
        return background(theme.retro ? Color.clear : theme.color(.raised), in: shape)
            .overlay(shape.strokeBorder(theme.retro ? Color.clear : theme.color(.inputLine)).allowsHitTesting(false))
    }
}
