//
//  CIAnalysisButton.swift
//  Mimic
//
//  Created by Василий Маслов on 28.10.2026.
import AppKit
import SwiftUI
import MimicCore

/// Delivers a pinned CI request to a connected panel or opens a Codex draft for manual sending.
struct CIAnalysisButton: View {
    let model: TaskCoordinator
    @ObservedObject var coordinator: CIRepairCoordinator
    let summary: CICompactSummary
    var mode: CIRequestMode = .repairAndPush
    var compact = true
    var selectedIDs: [Int]? = nil
    var retry = false
    @State private var presented = false
    @State private var panels: [CIRepairCoordinator.Panel] = []
    @State private var failure: String?
    @Environment(\.mimicTextScale) private var textScale
    private var theme = MimicTheme()
    private var activeSession: CIRepairSession? {
        guard let session = self.coordinator.latest(for: self.summary), !session.finished else { return nil }
        return session
    }
    private var labelKey: String {
        if self.activeSession?.awaitingDraft == true, self.retry || self.compact {
            return self.retry ? "ci.repair.openDraft" : "ci.repair.resume"
        }
        if self.retry { return self.activeSession?.blockerCode == "delivery" ? "ci.repair.checkConnection" : "ci.repair.resume" }
        if self.compact, let session = self.activeSession {
            return session.sending ? "ci.analysis.sendingCompact" : session.canResume ? "ci.repair.resume" : "stop"
        }
        return self.mode == .repairAndPush ? (self.compact ? "ci.analysis.action" : "ci.repair.fullAction") : "ci.analysis.only"
    }
    private func activate() {
        if self.compact, let session = self.activeSession, !session.canResume {
            do { try self.model.stopCIRepair(session) }
            catch { self.failure = text("ci.analysis.unavailable"); self.presented = true }
        } else { self.chooseRecipient() }
    }

    var body: some View {
        Group {
            if self.retry {
                Button(text(self.labelKey)) { self.activate() }
                    .buttonStyle(MimicAuxiliaryButtonStyle(primary: self.activeSession?.blockerCode != "delivery"))
            } else if self.compact && self.theme.retro {
                self.action.buttonStyle(NativeRetroPrimitiveButtonStyle(height: 28, horizontalPadding: 0))
            } else {
                self.action.buttonStyle(RowButtonStyle(contentInsets: EdgeInsets()))
            }
        }.disabled(self.compact && self.activeSession?.sending == true)
            .background(PanelControlRegion()).mimicActionHelp(text(self.mode == .repairAndPush ? "ci.analysis.help" : "ci.analysis.only.help"), describing: true)
            .accessibilityLabel(text(self.labelKey) + " · " + (self.summary.displayID ?? self.summary.id))
            .accessibilityIdentifier(self.retry ? "ci.repair.resume" : self.mode == .repairAndPush ? "ci.analysis" : "ci.analysis.only")
            .popover(isPresented: self.$presented) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(text("ci.analysis.title")).mimicFont(.heading)
                    Text(self.summary.branch).mimicFont(.caption).foregroundStyle(.secondary)
                    if let failure { Text(failure).mimicForeground(.warning) }
                    ForEach(self.panels) { panel in Button(panel.title) { self.deliver(to: panel.id) }.buttonStyle(BootstrapControlStyle()) }
                    if self.panels.isEmpty { Button(text("ci.repair.openDraft")) { self.deliver(to: nil) }.buttonStyle(BootstrapControlStyle()) }
                }.mimicFont(.body).padding(16).frame(width: 360, alignment: .leading)
            }
    }

    private var action: some View {
        Button { self.activate() } label: {
            HStack(spacing: 4 * self.textScale) {
                CIAnalysisSparkles().frame(width: 14 * self.textScale, height: 14 * self.textScale)
                Text(text(self.labelKey)).mimicFont(.caption, weight: .semibold).fixedSize()
            }.foregroundStyle(self.theme.color(.accent))
                .padding(.horizontal, self.compact ? 6 * self.textScale : 8)
                .frame(minWidth: self.compact ? (self.textScale > 1 ? 78 : 84) * self.textScale : nil)
                .fixedSize(horizontal: true, vertical: false)
                .frame(height: 28 * self.textScale)
                .background(self.compact && self.theme.retro ? .clear : self.theme.color(.accent).opacity(0.12),
                            in: RoundedRectangle(cornerRadius: self.theme.retro ? 0 : 10))
        }
    }

    private func chooseRecipient() {
        self.panels = self.activeSession?.awaitingDraft == true ? [] : self.coordinator.availablePanels(checkout: self.summary.checkout)
        self.failure = nil
        switch self.panels.count {
        case 0: self.deliver(to: nil)
        case 1: self.deliver(to: self.panels[0].id)
        default: self.presented = true
        }
    }
    private func deliver(to thread: String?) {
        do {
            guard let integration = self.model.integration else { throw BuildError.unavailable }
            if let thread, !self.coordinator.availablePanels(checkout: self.summary.checkout).contains(where: { $0.id == thread }) {
                self.panels = self.coordinator.availablePanels(checkout: self.summary.checkout)
                self.failure = text("ci.analysis.unavailable")
                self.presented = true
                return
            }
            let resumed = (self.compact || self.retry) ? self.activeSession.flatMap { $0.canResume ? $0 : nil } : nil
            let session = try integration.prepareCIRequest(self.summary, mode: resumed?.mode ?? self.mode, thread: thread,
                                                           selectedIDs: resumed?.selectedJobs.map(\.id) ?? self.selectedIDs)
            if thread == nil {
                guard let url = session.codexDraftURL, NSWorkspace.shared.open(url) else {
                    self.failure = text("ci.repair.draftOpenFailed"); self.presented = true
                    return
                }
            }
            self.presented = false; self.failure = nil
        } catch { self.failure = text("ci.analysis.unavailable"); self.presented = true }
    }
}

/// The two editable sparkles in the approved design, drawn in the current application accent.
struct CIAnalysisSparkles: Shape {
    func path(in rect: CGRect) -> Path {
        var main = Path()
        main.addLines([CGPoint(x: 10, y: 5), CGPoint(x: 12.4, y: 11.6), CGPoint(x: 19, y: 14), CGPoint(x: 12.4, y: 16.4), CGPoint(x: 10, y: 23), CGPoint(x: 7.6, y: 16.4), CGPoint(x: 1, y: 14), CGPoint(x: 7.6, y: 11.6)])
        main.closeSubpath()
        var path = main.strokedPath(StrokeStyle(lineWidth: 1.6, lineJoin: .round))
        var small = Path()
        small.addLines([CGPoint(x: 19, y: 1), CGPoint(x: 20.1, y: 4), CGPoint(x: 23, y: 5), CGPoint(x: 20.1, y: 6.1), CGPoint(x: 19, y: 9), CGPoint(x: 17.9, y: 6.1), CGPoint(x: 15, y: 5), CGPoint(x: 17.9, y: 4)])
        small.closeSubpath(); path.addPath(small)
        return path.applying(CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 24))
    }
}

/// Clipboard and URL carry the same sanitized immutable request. Opening a draft is not proof of sending it.
@MainActor enum CIAnalysisHandoff {
    static func copy(_ snapshot: CIAnalysisSnapshot, pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(snapshot.prompt(fragment: snapshot.text, comment: ""), forType: .string)
    }
    static func open(_ snapshot: CIAnalysisSnapshot, pasteboard: NSPasteboard = .general, openURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }) -> (copied: Bool, opened: Bool) {
        let copied = self.copy(snapshot, pasteboard: pasteboard)
        let opened = snapshot.newChatURL.map(openURL) ?? false
        return (copied, opened)
    }
}

extension TaskCoordinator {
    /// Capture the authoritative run in its original account scope, independently of desktop selection.
    func ciAnalysisSnapshot(_ requested: CICompactSummary, mode: CIRequestMode? = nil, selectedIDs: [Int]? = nil, id: UUID = UUID()) throws -> CIAnalysisSnapshot {
        guard let state = self.ciMonitor.state(for: requested),
              let entry = state.inspectPersonalEntry(requested.id, viewer: "native.analysis"),
              var summary = state.compactSummary(for: entry), summary.identity == requested.identity,
              summary.canAnalyze else { throw CIError.notFound }
        summary.checkout = requested.checkout
        var snapshot = CIAnalysisSnapshot(summary: summary, id: id, connection: state.context?.connection, mode: mode)
        snapshot.selectedJobIDs = selectedIDs ?? summary.failedChecks?.map(\.id)
        try CIAnalysisSnapshotStore(root: self.builds.artifactRoot).save(snapshot)
        return snapshot
    }
}
