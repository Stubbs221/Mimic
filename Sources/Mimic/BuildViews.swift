// Created by Василий Маслов on 04.10.2026.
import AppKit
import SwiftTerm
import SwiftUI
import MimicCore

func buildTitle(_ record: BuildActivity) -> String { text(record.actionKey) }
func buildInitiator(_ record: BuildActivity) -> String { ["Codex", "Claude Code", "MCP", OpenCodeMimic.clientName].contains(record.source) ? text("build.initiator.agent") + " · " + record.source : record.source }
func buildStopLabel(_ record: BuildActivity) -> String { record.parameters.backend == .xcodeMCP && record.xcodeRequestID != nil ? "build.stop.request" : "build.stop" }
func buildDuration(_ record: BuildActivity) -> String { let seconds = Int(record.duration); return String(format: "%02d:%02d", seconds / 60, seconds % 60) }
func buildColor(_ record: BuildActivity) -> SwiftUI.Color { record.status == .failed || record.status == .unknown || record.status == .interrupted ? .orange : record.status == .succeeded ? .green : .secondary }

struct BuildToolRow: View {
    @ObservedObject var model: TaskCoordinator
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { model.toggleSection(.builds) } label: {
                HStack { Image(systemName: "hammer").frame(width: 24); Text(text("build.title")).mimicFont(.heading).accessibilityAddTraits(.isHeader); Spacer(); Image(systemName: model.expandedSection == .builds ? "chevron.down" : "chevron.right").font(.system(size: 9)) }.contentShape(Rectangle())
            }.buttonStyle(RowButtonStyle(contentInsets: EdgeInsets(top: 10, leading: MimicMetrics.medium, bottom: 10, trailing: MimicMetrics.medium))).accessibilityIdentifier("build.toggle").accessibilityValue(disclosureValue(model.expandedSection == .builds))
            MimicCollapse(expanded: model.expandedSection == .builds, source: model.navigationSource) { BuildConfigurationView(model: model, builds: model.builds) }
        }.id(PanelSection.builds.scrollID)
    }
}

/// Explicit destinations and tests are edited in the same main panel as the existing tools.
struct BuildConfigurationView: View {
    @ObservedObject var model: TaskCoordinator
    @ObservedObject var builds: BuildCoordinator
    var body: some View { BuildCardView(model: model, builds: builds, full: true, extended: true) }
}

struct XcodeBuildConfiguration: View {
    @ObservedObject var builds: BuildCoordinator
    let project: ProjectContext?
    var body: some View { XcodeConnectionFields(connection: builds.xcode, builds: builds, project: project) }
}
struct XcodeConnectionFields: View {
    @ObservedObject var connection: XcodeBuildConnection
    @ObservedObject var builds: BuildCoordinator
    let project: ProjectContext?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(text("build.xcode.connect")) { Task { if let project { await connection.connect(project: project) } } }.disabled(connection.connecting || builds.hasPending || project == nil)
            if connection.connecting { ProgressView().controlSize(.small) }
            if !connection.message.isEmpty {
                Text(text("panel.notice.xcodeConnection")).mimicForeground(.warning).mimicHelp(connection.message)
            }
            Picker(text("build.workspace"), selection: $builds.draft.workspaceTab) { Text(text("build.choose")).tag(""); ForEach(connection.windows.keys.sorted(), id: \.self) { tab in Text(tab + " · " + (connection.windows[tab] ?? "")).tag(tab) } }
                .mimicSelection(text("build.workspace"), selection: $builds.draft.workspaceTab, options: [.init(text("build.choose"), "")] + connection.windows.keys.sorted().map { .init($0 + " · " + (connection.windows[$0] ?? ""), $0) })
            Text(text("build.xcode.settings")).font(.system(size: 11)).foregroundStyle(.secondary)
            Toggle(text("build.xcode.simulator.confirm"), isOn: $builds.xcodeSimulatorConfirmed).toggleStyle(MimicCheckboxStyle()).font(.system(size: 11)).accessibilityIdentifier("build.xcode.simulator.confirm")
            if !connection.version.isEmpty { Text("Xcode MCP · " + connection.version).font(.system(size: 11)).foregroundStyle(.secondary) }
        }
    }
}

struct BuildHistoryRow: View {
    @ObservedObject var model: TaskCoordinator
    @ObservedObject var builds: BuildCoordinator
    let record: BuildActivity
    private var expanded: Bool { self.builds.selectedID == self.record.id }
    private var statusRole: PanelColorRole {
        switch record.status {
        case .succeeded: .success
        case .failed, .interrupted, .unknown: .error
        case .running, .preparing: .accent
        default: .muted
        }
    }
    private var context: String {
        let p = record.parameters
        let components = p.backend == .cli ? [p.configuration, record.destinationName ?? ""] : [p.workspaceTab]
        return components.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { self.model.toggleBuild(self.record.id) } label: {
                TaskHistoryRowLabel(
                    title: [buildTitle(record), record.parameters.scheme].filter { !$0.isEmpty }.joined(separator: " · "),
                    project: record.project, context: context.isEmpty ? nil : context,
                    status: text("build.status." + record.status.rawValue), statusRole: statusRole,
                    createdAt: self.record.createdAt,
                    running: self.record.status.isPending, elapsed: self.record.startedAt.map { _ in { buildDuration(self.record) } },
                    expanded: self.expanded
                ) {
                    Image(systemName: record.status == .succeeded ? "checkmark" : statusRole == .error ? "exclamationmark" : "circle")
                }
            }.buttonStyle(RowButtonStyle(contentInsets: .taskHistoryRow)).taskHistoryCard(selected: expanded)
                .accessibilityValue(disclosureValue(self.expanded)).accessibilityIdentifier("build.history." + record.id.uuidString)
            MimicCollapse(expanded: self.expanded, source: self.model.navigationSource) {
                BuildResultView(model: model, builds: builds, record: record).taskHistoryCard()
            }
        }.id("build." + record.id.uuidString)
    }
}

struct BuildResultView: View {
    @ObservedObject var model: TaskCoordinator
    @ObservedObject var builds: BuildCoordinator
    let record: BuildActivity
    @State private var diagnostic = ""
    @State private var diagnosticRequested = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let code = record.errorCode {
                Text(text("build.error." + code)).mimicFont(.body).mimicForeground(.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let count = record.errorCount { Text(text("build.errors") + ": \(count)") }
            if let count = record.warningCount { Text(text("build.warnings") + ": \(count)") }
            if record.errorCode == "preparationRequired" { Button(text("build.bootstrap")) { model.openTool(.bootstrap) } }
            if record.tracking != .live { Text(text("build.tracking." + record.tracking.rawValue)).mimicForeground(.warning) }
            if record.truncated { Text(text("build.truncated")).font(.system(size: 11)).mimicForeground(.warning) }
            if record.status.isPending || builds.hasHistoryOutput(record.id) {
                BuildTerminalContainer(builds: builds, id: record.id).id(record.id).frame(height: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 8)).mimicImmediate()
            }
            if let log = builds.savedLogURL(record.id) { Button(text("log.open")) { NSWorkspace.shared.open(log) } }
            if let path = record.resultBundlePath { Button(text("build.testResult")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } }
            if let path = record.resultSummaryPath { Button(text("build.testResult")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } }
            ViewThatFits { HStack { actions }; VStack(alignment: .leading) { actions } }
            MimicDisclosure(text("task.technical")) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(record.project.path + "\n" + record.project.branch + " · " + record.project.commit).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    Text(record.parameters.backend == .cli ? record.parameters.scheme + " · " + record.parameters.configuration + "\n" + record.parameters.destinationID : record.parameters.workspaceTab + " · " + text("build.xcode.settings")).font(.system(size: 11)).textSelection(.enabled)
                    if !record.parameters.testIdentifiers.isEmpty { Text(record.parameters.testIdentifiers.joined(separator: "\n")).font(.system(size: 11, design: .monospaced)).textSelection(.enabled) }
                }.fixedSize(horizontal: false, vertical: true)
            }.accessibilityIdentifier("task.technical")
            if !diagnostic.isEmpty { TextEditor(text: $diagnostic).frame(height: 180).font(.system(size: 11, design: .monospaced)).mimicInput().accessibilityLabel(text("build.diagnostic.preview")); Button(text("build.diagnostic.copy")) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(diagnostic, forType: .string) } }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .mimicFont(.caption).accessibilityIdentifier("build.result")
            .task(id: diagnosticRequested) {
                guard diagnosticRequested else { return }
                let prompt = (try? await builds.diagnostic(record.id)) ?? ""
                guard !Task.isCancelled else { return }
                diagnostic = prompt
                diagnosticRequested = false
            }
            .onDisappear { diagnosticRequested = false }
    }
    @ViewBuilder private var actions: some View {
        if record.canCancel { Button(text("build.stop")) { builds.cancel(record.id) } }
        if record.parameters.backend == .xcodeMCP, record.status == .running { Text(text("build.stop.xcode")).font(.system(size: 11)).foregroundStyle(.secondary) }
        if record.diagnosticAvailable { Button(text("build.diagnostic.prepare")) { diagnosticRequested = true }.disabled(diagnosticRequested) }
        if record.parameters.backend == .xcodeMCP { BuildXcodeRecoveryView(builds: builds, record: record) }
        else if record.status == .unknown, record.queueReleased != true { Button(text("build.unknown.acknowledge")) { builds.acknowledgeUnknown(record.id) }.mimicActionHelp(text("build.unknown.help"), describing: true) }
    }
}

/// Viewing the compiler output never forwards keystrokes or escape-sequence replies to the process.
struct BuildTerminalContainer: NSViewRepresentable {
    let builds: BuildCoordinator; let id: UUID
    func makeCoordinator() -> BuildTerminalDelegate { .init(builds: builds) }
    func makeNSView(context: Context) -> TerminalView {
        let terminal = TerminalView(frame: .zero); terminal.terminalDelegate = context.coordinator
        terminal.nativeBackgroundColor = .textBackgroundColor; terminal.nativeForegroundColor = .textColor; terminal.backgroundOpacity = 1
        terminal.font = .monospacedSystemFont(ofSize: 12, weight: .regular); terminal.getTerminal().changeScrollback(10000)
        terminal.feed(byteArray: Array(builds.output(id))[...]); terminal.setAccessibilityLabel(text("build.output"))
        builds.attachTerminal(owner: context.coordinator.owner) { [weak terminal, id] operation, data in if operation == id { terminal?.feed(byteArray: Array(data)[...]) } }
        return terminal
    }
    func updateNSView(_ view: TerminalView, context: Context) { }
    static func dismantleNSView(_ view: TerminalView, coordinator: BuildTerminalDelegate) { view.terminalDelegate = nil; coordinator.builds.detachTerminal(owner: coordinator.owner) }
}
final class BuildTerminalDelegate: NSObject, TerminalViewDelegate {
    let builds: BuildCoordinator; let owner = UUID()
    init(builds: BuildCoordinator) { self.builds = builds }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) { }
    func setTerminalTitle(source: TerminalView, title: String) { }
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) { }
    func send(source: TerminalView, data: ArraySlice<UInt8>) { }
    func scrolled(source: TerminalView, position: Double) { }
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) { }
    func clipboardCopy(source: TerminalView, content: Data) { }
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) { }
}
