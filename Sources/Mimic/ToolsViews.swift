// Created by Василий Маслов on 07.10.2026.
import SwiftUI
import MimicCore

// MARK: - Approved compact tools A

/// The compact surface presents existing forms without changing navigation or execution ownership.
struct ToolsCompactView: View {
    @ObservedObject var model: TaskCoordinator
    @ObservedObject var preferences: ToolsPreferencesModel
    let full: Bool
    private var theme = MimicTheme()
    @Environment(\.mimicTextScale) private var scale
    @State private var catalog = false

    var body: some View {
        VStack(alignment: .leading, spacing: metric(.toolHeaderGap)) {
            if !theme.retro {
                HStack {
                    Text(text("panel.block.utils")).mimicFont(.heading)
                        .background(PanelDragHeaderRegion())
                    Spacer(minLength: 0)
                    Button { catalog = true } label: { Image(systemName: "ellipsis").frame(width: metric(.compactControlHeight)) }
                        .buttonStyle(.plain).accessibilityLabel(text("tools.compact.catalog"))
                        .accessibilityIdentifier("tools.compact.catalog").background(PanelControlRegion())
                        .popover(isPresented: $catalog) { ToolsCompactPopover(model: model, tool: nil) }
                }.frame(height: metric(.toolHeaderHeight))
            }
            if model.project == nil {
                VStack(alignment: .leading, spacing: metric(.spaceMedium)) {
                    Text(text("tools.compact.noContext")).mimicFont(.body).fixedSize(horizontal: false, vertical: true)
                    Button(text("project.choose")) { model.chooseProject() }.buttonStyle(MimicButtonStyle())
                }.background(PanelControlRegion())
            } else if !ProjectTool.allCases.contains(where: { tool in
                model.activeProfile?.profile.interface?.bindings.contains(where: { tool.roles.contains($0.role) }) == true
            }) {
                VStack(alignment: .leading, spacing: metric(.spaceMedium)) {
                    Text(text("tools.unavailable")).mimicFont(.body).fixedSize(horizontal: false, vertical: true)
                    Button(text("tools.settings")) { model.openSettings(group: .environment) }.buttonStyle(MimicButtonStyle())
                }.background(PanelControlRegion())
            } else {
                VStack(spacing: metric(.toolRowGap)) {
                    ForEach(preferences.value.favorites, id: \.self) { tool in
                        ToolsCompactRow(model: model, tool: tool, full: full)
                    }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .foregroundStyle(theme.color(.ink)).accessibilityElement(children: .contain).transaction { $0.animation = nil }
    }
    private func metric(_ role: PanelMetric) -> CGFloat { MimicTheme.metric(role) * scale }
}

private struct ToolsCompactRow: View {
    @ObservedObject var model: TaskCoordinator
    let tool: ProjectTool
    let full: Bool
    private var theme = MimicTheme()
    @Environment(\.mimicTextScale) private var scale
    @State private var parameters = false
    private var record: TaskRecord? { model.compactToolRecord(tool) }
    private var active: Bool { model.toolActive(tool) }
    private var failed: Bool { record?.status == .failed || record?.status == .interrupted }
    private var label: String {
        text(active ? "stop" : failed ? "tools.compact.retry" : tool == .generation ? "tools.compact.preview" : tool == .localization ? "tools.compact.update" : tool.isCleanup ? "tools.compact.review" : "run")
    }
    private func metric(_ role: PanelMetric) -> CGFloat { MimicTheme.metric(role) * scale }

    var body: some View {
        GeometryReader { geometry in
            let iconOnly = geometry.size.width < metric(.toolActionWidth) + metric(.toolTitleWidth)
            let detailed = full && geometry.size.width >= metric(.toolTitleWidth) + 2 * metric(.toolActionWidth) + metric(.toolBadgeSize) + 3 * metric(.spaceMedium)
            HStack(spacing: metric(.spaceMedium)) {
                Button { parameters = true } label: {
                    HStack(spacing: metric(.spaceMedium)) {
                        ToolCompactIcon(tool: tool)
                        Text(model.toolTitle(tool)).mimicFont(.body).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).frame(width: detailed ? metric(.toolTitleWidth) + metric(.toolBadgeSize) + metric(.spaceMedium) : nil)
                    .accessibilityIdentifier("tools.favorite." + tool.rawValue)
                    .mimicActionHelp(model.toolTitle(tool) + "\n" + model.toolDescription(tool), describing: true)
                if detailed {
                    Group {
                        if let record { ToolStatusText(record: record, compact: true) }
                        else { Text(model.toolDescription(tool)).mimicFont(.caption).foregroundStyle(theme.color(.muted)) }
                    }.lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                }
                Button { activate() } label: {
                    HStack(spacing: metric(.spaceSmall)) {
                        if active || failed { ToolStatusIcon(status: record?.status ?? .queued, compact: true) }
                        if iconOnly { Image(systemName: active ? "stop.fill" : tool == .generation || tool.isCleanup ? "arrow.right" : "play.fill") }
                        else { Text(label) }
                    }.mimicFont(.body, weight: .semibold)
                        .frame(width: iconOnly ? metric(.compactControlHeight) : metric(tool == .localization ? .toolQuietActionWidth : .toolActionWidth), height: metric(.compactControlHeight))
                }.buttonStyle(ToolsCompactActionStyle(primary: tool == .generation && !active, radius: metric(.rowRadius) - metric(.toolActionInset)))
                    .disabled(model.project == nil || model.switchingBranch || model.admissionsClosed || active && record == nil)
                    .accessibilityLabel(label + " · " + model.toolTitle(tool))
                    .accessibilityValue(record.map { text("status." + $0.status.rawValue) } ?? "")
                    .accessibilityIdentifier("tools.compact.action." + tool.rawValue)
            }.padding(.leading, (metric(.toolRowHeight) - metric(.toolBadgeSize)) / 2)
                .padding(.trailing, metric(.toolActionInset))
                .frame(height: metric(.toolRowHeight))
                .background(theme.color(.paper), in: RoundedRectangle(cornerRadius: theme.retro ? 0 : metric(.rowRadius), style: .circular))
        }.frame(height: metric(.toolRowHeight)).background(PanelControlRegion())
            .popover(isPresented: $parameters, arrowEdge: .bottom) { ToolsCompactPopover(model: model, tool: tool) }
            .onChange(of: model.selectedProjectPath) { _, _ in parameters = false }
    }
    private func activate() {
        switch model.compactToolIntent(tool) {
        case .parameters: parameters = true
        case .launch: model.launchTool(tool)
        case let .cancel(id): model.cancel(id: id)
        }
    }
}

/// Shared geometry keeps icon artwork and its viewport in proportion.
private struct ToolCompactIcon: View {
    let tool: ProjectTool
    private var theme = MimicTheme()
    @Environment(\.mimicTextScale) private var scale
    private static let images: [ProjectTool: NSImage] = Dictionary(uniqueKeysWithValues:
        [ProjectTool.generation, .localization, .format].map { tool in
            (tool, NSImage(contentsOf: MimicResources.bundle.url(forResource: "tool-" + tool.rawValue, withExtension: "svg")!)!)
        })
    var body: some View {
        Group {
            if let image = Self.images[tool] { Image(nsImage: image).renderingMode(.template).resizable().aspectRatio(contentMode: .fit) }
            else { Image(systemName: ActionPresentation.symbol(tool.action)).resizable().aspectRatio(contentMode: .fit) }
        }.frame(width: MimicTheme.metric(.toolGlyphSize) * scale, height: MimicTheme.metric(.toolGlyphSize) * scale)
            .foregroundStyle(theme.color(.muted))
            .frame(width: MimicTheme.metric(.toolBadgeSize) * scale, height: MimicTheme.metric(.toolBadgeSize) * scale)
            .background(theme.color(.accentSoft), in: RoundedRectangle(cornerRadius: theme.retro ? 0 : (MimicTheme.metric(.rowRadius) - (MimicTheme.metric(.toolRowHeight) - MimicTheme.metric(.toolBadgeSize)) / 2) * scale, style: .circular))
            .fixedSize().accessibilityHidden(true)
    }
}

private struct ToolsCompactActionStyle: PrimitiveButtonStyle {
    let primary: Bool
    let radius: CGFloat
    private var theme = MimicTheme()
    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if theme.retro { Button(configuration).buttonStyle(NativeRetroPrimitiveButtonStyle(height: MimicTheme.metric(.compactControlHeight))) }
        else { Button(configuration).buttonStyle(ToolsCompactActionArtwork(primary: primary, radius: radius)) }
    }
}

private struct ToolsCompactActionArtwork: ButtonStyle {
    let primary: Bool
    let radius: CGFloat
    private var theme = MimicTheme()
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(theme.color(primary ? .paper : .ink))
            .background(theme.color(primary ? .ink : hover ? .accentSoft : .paper).opacity(primary || hover ? 1 : 0), in: RoundedRectangle(cornerRadius: radius, style: .circular))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .circular).strokeBorder(theme.color(.accent), lineWidth: focused ? MimicTheme.metric(.focusWidth) : 0))
            .opacity(!enabled ? PanelDesignTokens.shared.states["disabledOpacity"] ?? 0.45 : configuration.isPressed ? 0.8 : 1)
            .onHover { hover = $0 }
    }
}

/// Forms retain their coordinator-owned drafts and generation digest when this surface closes.
struct ToolsCompactPopover: View {
    @ObservedObject var model: TaskCoordinator
    let tool: ProjectTool?
    @State private var selection: ProjectTool?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: MimicMetrics.large) {
            HStack {
                if tool == nil && selection != nil { Button(text("tools.back")) { selection = nil }.buttonStyle(.plain) }
                Text((tool ?? selection).map { model.toolTitle($0) } ?? text("tools.compact.catalog")).mimicFont(.heading)
                Spacer()
                Button(text("tools.compact.close")) { dismiss() }.buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityIdentifier("tools.compact.close")
            }
            ScrollView {
                if let selected = tool ?? selection { ToolContent(model: model, action: selected.action) }
                else { ToolsCatalogView(model: model, preferences: model.toolsPreferences, select: { selection = $0 }) }
            }.frame(maxHeight: 560)
        }.padding(MimicMetrics.documentInset).frame(width: 420).accessibilityIdentifier("tools.compact.popover")
    }
}

struct ToolsDetailView: View {
    @ObservedObject var model: TaskCoordinator
    var body: some View {
        if let tool = model.selectedProjectTool {
            VStack(alignment: .leading, spacing: 12) {
                Button { model.selectedProjectTool = nil } label: { Label(text("tools.back"), systemImage: "chevron.left") }
                    .buttonStyle(BootstrapControlStyle()).accessibilityIdentifier("tools.back")
                Label(model.toolTitle(tool), systemImage: ActionPresentation.symbol(tool.action)).mimicFont(.heading)
                ToolContent(model: model, action: tool.action)
            }
        } else { ToolsCatalogView(model: model, preferences: model.toolsPreferences) }
    }
}

struct ToolsCatalogView: View {
    @ObservedObject var model: TaskCoordinator
    @ObservedObject var preferences: ToolsPreferencesModel
    var select: ((ProjectTool) -> Void)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(ProjectTool.allCases.filter { !$0.isCleanup }, id: \.self) { row($0) }
            Divider().padding(.vertical, 4)
            ForEach(ProjectTool.allCases.filter(\.isCleanup), id: \.self) { row($0) }
            if !preferences.message.isEmpty { Text(preferences.message).mimicFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }.accessibilityIdentifier("tools.catalog")
    }
    private func row(_ tool: ProjectTool) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Button { if let select { select(tool) } else { model.openProjectTool(tool) } } label: {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: ActionPresentation.symbol(tool.action)).foregroundStyle(.secondary).frame(width: 20)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.toolTitle(tool)).mimicFont(.body, weight: .medium)
                        Text(model.toolDescription(tool)).mimicFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(RowButtonStyle()).accessibilityIdentifier("tools.catalog." + tool.rawValue)
            if let index = preferences.value.favorites.firstIndex(of: tool) {
                control("arrow.up", text("tools.move.up"), disabled: index == 0) { preferences.move(tool, by: -1) }
                control("arrow.down", text("tools.move.down"), disabled: index == preferences.value.favorites.count - 1) { preferences.move(tool, by: 1) }
            }
            control(preferences.value.favorites.contains(tool) ? "star.fill" : "star", text(preferences.value.favorites.contains(tool) ? "tools.unpin" : "tools.pin"), disabled: !preferences.value.favorites.contains(tool) && preferences.value.favorites.count == 3) { preferences.toggle(tool) }
                .accessibilityIdentifier("tools.pin." + tool.rawValue)
        }
    }
    private func control(_ symbol: String, _ label: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 22, height: 26) }
            .buttonStyle(.plain).mimicIconHelp(label).accessibilityLabel(label).disabled(disabled)
    }
}

// MARK: - Exact task state

struct ToolStatusIcon: View {
    let status: TaskStatus
    var compact = false
    private var theme = MimicTheme()
    @Environment(\.mimicTextScale) private var scale
    var body: some View {
        Image(systemName: symbol).font(.system(size: MimicTheme.metric(.caption) * (compact ? scale : 1))).foregroundStyle(color)
            .mimicHelp(text("status." + status.rawValue)).accessibilityLabel(text("status." + status.rawValue))
    }
    private var symbol: String {
        switch status {
        case .queued: "clock"
        case .running: "arrow.triangle.2.circlepath"
        case .succeeded: "checkmark.circle"
        case .failed: "exclamationmark.circle"
        case .cancelled: "xmark.circle"
        case .interrupted: "pause.circle"
        }
    }
    private var color: Color {
        if compact {
            return theme.color(status == .failed || status == .interrupted ? .warning : status == .succeeded ? .success : status == .running ? .accent : .muted)
        }
        return status == .failed || status == .interrupted ? .orange : status == .succeeded ? .green : .secondary
    }
}

struct ToolStatusText: View {
    let record: TaskRecord
    var compact = false
    private var theme = MimicTheme()
    var body: some View {
        MimicActivityClock(running: record.status == .running && record.startedAt != nil) { now in
            HStack(spacing: 4) {
                Text(text("status." + record.status.rawValue)).lineLimit(1)
                if let start = record.startedAt {
                    if compact { Text("·").accessibilityHidden(true) }
                    Text(ciElapsed((record.finishedAt ?? now).timeIntervalSince(start))).monospacedDigit().fixedSize()
                }
            }.mimicFont(.caption).foregroundStyle(compact ? theme.color(.muted) : .secondary)
        }.mimicImmediate()
    }
}

struct ToolTaskView: View {
    @ObservedObject var model: TaskCoordinator
    let tool: ProjectTool
    var body: some View {
        if let record = model.toolRecord(tool) {
            VStack(alignment: .leading, spacing: 8) {
                HStack { ToolStatusIcon(status: record.status); ToolStatusText(record: record); Spacer(minLength: 0) }
                if [.queued, .running].contains(record.status) {
                    if record.status == .queued { Text(text("tools.queue.explanation")).mimicFont(.caption).foregroundStyle(.secondary) }
                    Button(text("cancel")) { model.cancel(id: record.id) }.buttonStyle(BootstrapControlStyle())
                }
                Button(text("tools.task.open")) { model.showHistory(id: record.id) }.buttonStyle(BootstrapControlStyle())
            }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityIdentifier("tools.task." + tool.rawValue)
        }
    }
}
