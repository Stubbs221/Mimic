//
//  TaskViews.swift
//  Mimic
//
//  Created by Василий Маслов on 01.10.2026.
import AppKit
import SwiftUI
import MimicCore

func duration(_ record: TaskRecord) -> String {
    let seconds = Int(record.duration ?? 0)
    return String(format: "%02d:%02d", seconds / 60, seconds % 60)
}

/// Local tasks and builds share chronological ordering and a single display limit.
enum TaskHistoryEntry: Identifiable {
    case local(TaskRecord)
    case build(BuildActivity)
    var id: UUID {
        switch self { case .local(let record): record.id; case .build(let record): record.id }
    }
    var date: Date {
        switch self { case .local(let record): record.createdAt; case .build(let record): record.createdAt }
    }
    var task: TaskRecord? { if case .local(let record) = self { record } else { nil } }
}

/// History and one selected result participate in the panel's document scrolling.
struct TaskHistoryContent: View {
    @ObservedObject
    var model: TaskCoordinator
    private var theme = MimicTheme()
    @FocusState private var focusedFilter: TaskHistoryFilter?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(text("tasks.history.title")).mimicFont(.heading, weight: .semibold).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { model.toggleHistory() } label: {
                    Text(text("panel.chrome.close")).frame(minWidth: 76)
                }.buttonStyle(MimicAuxiliaryButtonStyle()).accessibilityIdentifier("tasks.close")
            }
            Text(summary).mimicFont(.caption).mimicForeground(.muted)
            search
            filters
            let entries = model.visibleTaskHistory
            if entries.isEmpty {
                let emptyHistory = model.records.isEmpty && model.builds.records.isEmpty
                SettingsCard(cornerRadius: .rowRadius) {
                    Text(text(emptyHistory ? "tasks.empty.title" : "search.empty")).mimicFont(.heading, weight: .semibold)
                    Text(text(emptyHistory ? "tasks.empty.description" : "tasks.search.empty"))
                        .mimicFont(.body).mimicForeground(.muted).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(entries) { item in
                        switch item {
                        case .local(let record): LegacyHistoryRow(model: model, record: record)
                        case .build(let record): BuildHistoryRow(model: model, builds: model.builds, record: record)
                        }
                    }
                }
            }
            if self.model.hasMoreTaskHistory {
                Button { model.showMoreTaskHistory() } label: {
                    Text(text("tasks.more")).frame(maxWidth: .infinity)
                }.buttonStyle(HistoryFilterStyle(selected: false)).accessibilityIdentifier("tasks.more")
            }
        }.accessibilityIdentifier("tasks.history")
    }

    private var summary: String {
        // The list can include tasks from other checkouts, so its totals have the same scope.
        let succeeded = model.records.count { $0.status == .succeeded } + model.builds.records.count { $0.status == .succeeded }
        let failed = model.records.count { [.failed, .interrupted].contains($0.status) }
            + model.builds.records.count { [.failed, .interrupted, .unknown].contains($0.status) }
        return "\(succeeded) \(text("summary.success")) · \(failed) \(text("summary.failed"))"
    }

    private var search: some View {
        let shape = RoundedRectangle(cornerRadius: theme.retro ? 0 : MimicTheme.metric(.controlRadius))
        return TextField(text("tasks.search"), text: $model.taskSearch)
            .textFieldStyle(.plain).mimicFont(.body)
            .padding(.horizontal, theme.retro ? 0 : 10)
            .frame(minHeight: theme.retro ? nil : 32)
            .background(theme.retro ? Color.clear : theme.color(.raised), in: shape)
            .overlay(shape.strokeBorder(theme.retro ? .clear : theme.color(.line)).allowsHitTesting(false))
            .mimicInput(cornerRadius: MimicTheme.metric(.controlRadius)).accessibilityIdentifier("tasks.search")
    }

    private var filters: some View {
        HStack(spacing: 6) {
            ForEach(TaskHistoryFilter.allCases, id: \.self) { filter in
                let selected = model.taskFilter == filter
                Button { model.taskFilter = filter } label: {
                    Text(text("filter." + filter.rawValue)).frame(maxWidth: .infinity)
                }.buttonStyle(HistoryFilterStyle(selected: selected))
                    .focused($focusedFilter, equals: filter)
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.onMoveCommand { direction in
            guard direction == .left || direction == .right else { return }
            let cases = TaskHistoryFilter.allCases
            let index = cases.firstIndex(of: model.taskFilter) ?? 0
            let next = cases[(index + (direction == .right ? 1 : cases.count - 1)) % cases.count]
            model.taskFilter = next
            focusedFilter = next
        }.accessibilityElement(children: .contain).accessibilityLabel(text("tasks.filter")).accessibilityIdentifier("tasks.filter")
    }
}

private struct HistoryFilterStyle: PrimitiveButtonStyle {
    let selected: Bool
    private var theme = MimicTheme()

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if theme.retro {
            Button(configuration).buttonStyle(NativeRetroPrimitiveButtonStyle(height: 32, selected: selected))
        } else if selected {
            Button(configuration).buttonStyle(MimicAuxiliaryButtonStyle(primary: true))
        } else {
            Button(configuration).buttonStyle(RowButtonStyle())
                .mimicFont(.body, weight: .semibold)
        }
    }
}

/// The enclosing history row owns the header for every task.
struct TaskDetails: View {
    @ObservedObject
    var model: TaskCoordinator
    let record: TaskRecord
    private var failed: Bool { self.record.status == .failed || self.record.status == .interrupted }
    private var live: Bool { self.record.status == .running || self.record.status == .queued }
    private var expanded: Binding<Bool> {
        Binding(get: { self.model.expandedAnalysisIDs.contains(self.record.id) }, set: { value in
            if value { self.model.expandedAnalysisIDs.insert(self.record.id) }
            else { self.model.expandedAnalysisIDs.remove(self.record.id) }
        })
    }

    var body: some View {
        if self.record.action == .bootstrap { BootstrapHistoryDetails(model: self.model, record: self.record) }
        else { self.generalBody }
    }

    private var generalBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let progress = self.model.profileProgress[self.record.id], self.record.status == .running { Text(progress).mimicFont(.caption) }
            if self.failed { DiagnosticOutputView(snapshot: self.model.diagnosticSnapshot(for: self.record), sensitive: self.record.metadataOnly) }
            else if let error = self.record.error { Text(DiagnosticText.clean(error)).font(.system(size: 12)).mimicForeground(.warning).textSelection(.enabled) }
            if self.record.requiresXcodeQuit, self.record.status == .queued {
                BootstrapPreparationView(model: self.model, record: self.record, showCancel: false)
            } else if !self.failed {
                if model.terminalAvailable(for: record), !record.metadataOnly || record.status == .running {
                    TerminalContainer(model: self.model, id: self.record.id).id("terminal." + self.record.id.uuidString).frame(height: 240).clipShape(RoundedRectangle(cornerRadius: 8)).mimicImmediate()
                    if self.record.status == .running { Label(text("terminal.hint"), systemImage: "info.circle").mimicFont(.caption).mimicForeground(.muted) }
                } else if !record.metadataOnly {
                    Text(text("task.output.unavailable")).mimicFont(.caption).mimicForeground(.muted)
                }
            }
            BootstrapDetailsFooter(model: self.model, record: self.record) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { self.actions }
                    VStack(alignment: .leading, spacing: 8) { self.actions }
                }
            }
            if self.model.analysis.sessions[self.record.id] != nil {
                MimicDisclosure(isExpanded: self.expanded, help: text("ai.analysis")) {
                    AnalysisView(model: self.model, id: self.record.id)
                } label: {
                    Text(text("ai.analysis")).font(.system(size: 14, weight: .semibold)).accessibilityAddTraits(.isHeader)
                }.id("analysis." + self.record.id.uuidString).accessibilityIdentifier("task.analysis.disclosure")
            }
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("task.details")
    }

    @ViewBuilder
    private var actions: some View {
        if self.live {
            BootstrapIconButton(symbol: "stop.fill", label: text("stop")) { self.model.cancel(id: self.record.id) }
        } else {
            if self.failed, self.model.analysis.sessions[self.record.id] == nil {
                Button(text("ai.analyze")) { self.model.prepareAnalysis(self.record) }.buttonStyle(BootstrapControlStyle(primary: true)).accessibilityIdentifier("task.analyze")
            }
            Button(text("repeat")) { self.model.repeatTask(self.record) }.buttonStyle(BootstrapControlStyle(primary: !self.failed))
                .disabled(self.model.switchingBranch || (self.record.action == .bootstrap && self.model.bootstrapLocked)).accessibilityIdentifier("task.repeat")
        }
        if let path = self.record.logPath {
            Button(text("log.open")) { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }.buttonStyle(BootstrapControlStyle())
        }
    }
}

// MARK: - History row

/// Local tasks and builds keep their identity and timing visible while the result expands below.
struct TaskHistoryRowLabel<StatusIcon: View>: View {
    let title: String
    var name: String? = nil
    let project: ProjectContext
    var context: String? = nil
    let status: String
    var statusRole: PanelColorRole = .muted
    let createdAt: Date
    let running: Bool
    let elapsed: (() -> String)?
    let expanded: Bool
    @ViewBuilder var statusIcon: () -> StatusIcon

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 8) {
                self.statusIcon().mimicFont(.caption, weight: .semibold).mimicForeground(statusRole)
                    .frame(width: 11).padding(.top, 2).accessibilityHidden(true)
                Text(self.title).mimicFont(.heading, weight: .semibold)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: self.expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8)).padding(.top, 4).mimicForeground(.muted).accessibilityHidden(true)
            }
            if let name = self.name { Text(name).lineLimit(2).mimicHelp(name).mimicForeground(.muted) }
            Text(context ?? URL(fileURLWithPath: project.path).lastPathComponent + " · " + project.branch)
                .mimicForeground(.muted).lineLimit(2).mimicHelp(project.path + " · " + project.branch)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { self.timing }
                VStack(alignment: .leading, spacing: 3) { self.timing }
            }.mimicForeground(.muted)
        }.mimicFont(.caption).frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private var timing: some View {
        Text(self.status).mimicForeground(statusRole).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 4) {
            if let elapsed = self.elapsed {
                MimicActivityClock(running: self.running) { _ in Text(elapsed() + " ·").monospacedDigit() }.mimicImmediate()
            }
            Text(self.createdAt, style: .time)
        }.fixedSize()
    }
}

extension View {
    func taskHistoryCard(selected: Bool = false) -> some View {
        modifier(TaskHistoryCard(selected: selected))
    }
}

private struct TaskHistoryCard: ViewModifier {
    let selected: Bool
    private var theme = MimicTheme()
    func body(content: Content) -> some View {
        let border = RoundedRectangle(cornerRadius: theme.retro ? 0 : MimicTheme.metric(.rowRadius))
        content.background(theme.color(selected ? .accentSoft : .surface), in: border)
            .overlay(border.strokeBorder(theme.color(.line)).allowsHitTesting(false))
    }
}

extension ActionPresentation {
    static func historyRole(_ status: TaskStatus) -> PanelColorRole {
        switch status {
        case .failed, .interrupted: .error
        default: statusRole(status)
        }
    }
}

struct LegacyHistoryRow: View {
    @ObservedObject var model: TaskCoordinator
    let record: TaskRecord
    private var expanded: Bool { self.model.selectedTaskID == self.record.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { self.model.toggleTask(self.record.id) } label: {
                TaskHistoryRowLabel(
                    title: taskResultTitle(self.record), name: self.record.generation?.name ?? self.record.simulator?.name,
                    project: self.record.project, status: taskResultStatus(self.record), statusRole: ActionPresentation.historyRole(record.status), createdAt: self.record.createdAt,
                    running: self.record.status == .running, elapsed: self.record.startedAt.map { _ in { duration(self.record) } },
                    expanded: self.expanded
                ) {
                    Image(systemName: ActionPresentation.statusSymbol(self.record.status))
                }
            }.buttonStyle(RowButtonStyle(contentInsets: .taskHistoryRow))
                .taskHistoryCard(selected: expanded)
                .accessibilityValue(disclosureValue(self.expanded)).accessibilityIdentifier("task.toggle." + self.record.id.uuidString)
            MimicCollapse(expanded: self.expanded, source: self.model.navigationSource) {
                TaskDetails(model: self.model, record: self.record).taskHistoryCard().id("details." + self.record.id.uuidString)
            }
        }.id("task." + self.record.id.uuidString)
    }
}

extension EdgeInsets {
    static let taskHistoryRow = Self(top: 9, leading: 10, bottom: 9, trailing: 10)
}
