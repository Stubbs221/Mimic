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

    var body: some View {
        VStack(alignment: .leading, spacing: MimicMetrics.medium) {
            HStack {
                Label("\(self.model.summary.succeeded + self.model.builds.records.filter { $0.project.path == self.model.selectedProjectPath && $0.status == .succeeded }.count) " + text("summary.success"), systemImage: "checkmark.circle").foregroundStyle(.secondary)
                Spacer()
                Label("\(self.model.summary.failed + self.model.builds.records.filter { $0.project.path == self.model.selectedProjectPath && [.failed, .interrupted].contains($0.status) }.count) " + text("summary.failed"), systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
            }.mimicFont(.caption)
            TextField(text("tasks.search"), text: self.$model.taskSearch).textFieldStyle(.roundedBorder).mimicInput().accessibilityIdentifier("tasks.search")
            Picker(text("tasks.filter"), selection: self.$model.taskFilter) {
                ForEach(TaskHistoryFilter.allCases, id: \.self) { filter in Text(text("filter." + filter.rawValue)).tag(filter) }
            }.pickerStyle(.segmented).mimicSegments(selection: $model.taskFilter, options: TaskHistoryFilter.allCases.map { .init(text("filter." + $0.rawValue), $0) }).labelsHidden().accessibilityIdentifier("tasks.filter")
            if self.model.filteredTaskRecords.isEmpty && self.model.filteredBuildRecords.isEmpty {
                EmptyState(symbol: "terminal", title: text(self.model.records.isEmpty && self.model.builds.records.isEmpty ? "tasks.empty.title" : "search.empty"), message: text(self.model.records.isEmpty && self.model.builds.records.isEmpty ? "tasks.empty.description" : "search.suggest"))
            }
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(self.model.visibleTaskHistory) { item in
                    switch item {
                    case .local(let record): LegacyHistoryRow(model: model, record: record)
                    case .build(let record): BuildHistoryRow(model: model, builds: model.builds, record: record)
                    }
                }
            }
            if self.model.hasMoreTaskHistory {
                Button(text("tasks.more")) { self.model.showMoreTaskHistory() }
                    .accessibilityIdentifier("tasks.more")
            }
        }.accessibilityIdentifier("tasks.history")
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
            } else if !self.failed, !self.record.metadataOnly || self.record.status == .running {
                TerminalContainer(model: self.model, id: self.record.id).id("terminal." + self.record.id.uuidString).frame(height: 240).clipShape(RoundedRectangle(cornerRadius: 8)).mimicImmediate()
                if self.record.status == .running { Label(text("terminal.hint"), systemImage: "info.circle").font(.system(size: 11)).foregroundStyle(.secondary) }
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
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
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
    let status: String
    var failure: String? = nil
    let createdAt: Date
    let running: Bool
    let elapsed: (() -> String)?
    let expanded: Bool
    @ViewBuilder var statusIcon: () -> StatusIcon

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            self.statusIcon().padding(.top, 2).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(self.title).mimicFont(.body, weight: .semibold)
                if let name = self.name { Text(name).lineLimit(2).mimicHelp(name) }
                Text(URL(fileURLWithPath: self.project.path).lastPathComponent + " · " + self.project.branch)
                    .foregroundStyle(.secondary).lineLimit(2).mimicHelp(self.project.path + " · " + self.project.branch)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: MimicMetrics.medium) { self.timing; Spacer(minLength: 0); self.time }
                    VStack(alignment: .leading, spacing: 4) { self.timing; self.time }
                }.foregroundStyle(.secondary)
                if let failure = self.failure {
                    Text(failure).mimicForeground(.warning).fixedSize(horizontal: false, vertical: true)
                }
            }.mimicFont(.caption).frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: self.expanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 9)).foregroundStyle(.secondary).accessibilityHidden(true)
        }.contentShape(Rectangle())
    }

    private var time: some View { Text(self.createdAt, style: .time).fixedSize() }

    @ViewBuilder
    private var timing: some View {
        Text(self.status).fixedSize(horizontal: false, vertical: true)
        if let elapsed = self.elapsed {
            MimicActivityClock(running: self.running) { _ in Text(elapsed()).monospacedDigit().fixedSize() }.mimicImmediate()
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
                    project: self.record.project, status: taskResultStatus(self.record), createdAt: self.record.createdAt,
                    running: self.record.status == .running, elapsed: self.record.startedAt.map { _ in { duration(self.record) } },
                    expanded: self.expanded
                ) {
                    Image(systemName: ActionPresentation.statusSymbol(self.record.status))
                        .mimicForeground(ActionPresentation.statusRole(self.record.status))
                }
            }.buttonStyle(RowButtonStyle(contentInsets: EdgeInsets(top: 7, leading: MimicMetrics.medium, bottom: 7, trailing: MimicMetrics.medium)))
                .accessibilityValue(disclosureValue(self.expanded)).accessibilityIdentifier("task.toggle." + self.record.id.uuidString)
            MimicCollapse(expanded: self.expanded, source: self.model.navigationSource) {
                TaskDetails(model: self.model, record: self.record).id("details." + self.record.id.uuidString)
            }
            Divider()
        }.id("task." + self.record.id.uuidString)
    }
}
