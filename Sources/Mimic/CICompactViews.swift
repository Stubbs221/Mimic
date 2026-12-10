// Created by Василий Маслов on 06.10.2026.
import SwiftUI
import MimicCore

/// Polling a CI run updates its card without rebuilding the grid or the hidden settings document.
struct CICompactSummaryView: View {
    let state: CIState
    var model: TaskCoordinator? = nil
    @ObservedObject var settings: CISettingsModel
    let full: Bool
    let openSettings: () -> Void
    let open: (CICompactSummary) -> Void
    var body: some View {
        let summaries = state.compactPresentation.summaries
        if self.state.context?.connection == nil && self.settings.connection == nil {
            CIConnectionSetupView(full: self.full, openSettings: self.openSettings)
        } else if summaries.isEmpty {
            if self.state.loading, self.state.loadedAt == nil {
                CISkeleton(presented: self.state.visible || self.state.monitoring)
            } else {
                Text(text("ci.compact.empty")).mimicFont(.caption).foregroundStyle(.secondary)
            }
        } else {
            CICompactRuns(summaries: Array(summaries.prefix(full ? 2 : 1)), open: open, model: self.model)
        }
    }
}

/// Each run owns its status and evidence; compact layout never infers time or completion.
struct CICompactBody: View {
    let summary: CICompactSummary
    /// Only collapsed cards consume spare height; activity and details stay intrinsic.
    var fillsAvailableHeight = false
    var condensed = false
    var showsContext = true
    var repairCaption: String? = nil
    private var theme = MimicTheme()
    @Environment(\.mimicTextScale) private var textScale
    var body: some View {
        VStack(alignment: .leading, spacing: self.condensed ? 2 : 4) {
            HStack(spacing: 4) {
                Text(self.summary.displayID ?? text("ci.compact.launch")).mimicFont(.body, weight: .semibold)
                    .lineLimit(1).mimicHelp(self.summary.displayID ?? text("ci.compact.launch"))
                Spacer(minLength: 2)
                if self.condensed {
                    Text(self.statusLabel).mimicFont(.caption).foregroundStyle(self.theme.color(self.statusRole))
                        .lineLimit(1).layoutPriority(1).mimicHelp(self.statusLabel)
                } else {
                    CIStatusBadge(status: self.summary.status).lineLimit(1)
                        .mimicHelp(self.statusLabel)
                }
                if self.summary.stale {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(.secondary)
                        .mimicHelp(text("ci.compact.stale")).accessibilityLabel(text("ci.compact.stale"))
                }
            }.frame(height: self.fillsAvailableHeight ? 19 * self.textScale : nil)
            Text(self.summary.branch).mimicRetrofittedFont(.system(size: 11 * self.textScale, design: .monospaced))
                .mimicForeground(self.condensed ? .muted : .ink)
                .lineLimit(1).truncationMode(.middle).mimicHelp(self.summary.branch)
                .frame(height: self.fillsAvailableHeight ? 16 * self.textScale : nil)
            if self.condensed {
                HStack(spacing: 6) {
                    Text(self.current ?? " ").lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        .mimicHelp(self.summary.runningJobs.isEmpty ? (self.current ?? "") : self.summary.runningJobs.joined(separator: "\n"))
                    if self.summary.active {
                        Text(self.progressCount)
                            .monospacedDigit().fixedSize().foregroundStyle(.secondary)
                            .mimicHelp(text(self.summary.fraction == nil ? "ci.compact.progress.unknown" : "ci.checks.progress"))
                    }
                }.frame(height: self.fillsAvailableHeight ? 16 * self.textScale : nil)
                if self.summary.active { CICompactProgress(summary: self.summary, showsCount: false) }
            } else {
                if self.summary.active { CICompactProgress(summary: self.summary, inline: true) }
                CICompactTiming(summary: self.summary)
                if self.showsContext, let current = self.current {
                    Text(current).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        .mimicHelp(self.summary.runningJobs.isEmpty ? current : self.summary.runningJobs.joined(separator: "\n"))
                }
            }
        }
            .mimicFont(.caption).transaction { $0.animation = nil }
    }
    var statusLabel: String {
        let key = "ci.status." + self.summary.status
        let localized = text(key)
        return localized == key ? self.summary.status : localized
    }
    private var statusRole: PanelColorRole {
        switch self.summary.status {
        case "success": self.theme.retro ? .ink : .success
        case "failed", "error", "submissionFailed": .error
        case "running": .accent
        default: .muted
        }
    }
    var progressCount: String {
        guard self.summary.fraction != nil, let completed = self.summary.completed, let total = self.summary.total else { return "—" }
        return "\(completed)/\(total)"
    }
    var current: String? {
        if self.condensed, let repairCaption { return repairCaption }
        if self.summary.status == "failed" {
            return self.summary.firstFailedJob.map { text(self.condensed ? "ci.compact.failedCheck" : "ci.checks.failed") + " " + $0 }
        }
        guard self.summary.active else { return self.summary.finishedAt.map { text(self.condensed ? "ci.compact.finished" : "ci.time.finished") + " " + ciDate($0) } }
        if self.summary.runningJobs.count == 1 { return self.summary.runningJobs[0] }
        if self.summary.runningJobs.count > 1 { return String(format: text("ci.checks.parallel"), self.summary.runningJobs.count) }
        if self.summary.waitingForManual { return text("ci.checks.manual") }
        return self.condensed && self.summary.fraction == nil && self.summary.status == "running" ? text("ci.checks.loading") : nil
    }
}

/// Compact cards reserve the trailing space for actions; full timestamps remain in help and AX values.
struct CICompactTiming: View {
    let summary: CICompactSummary
    var compact = false
    var body: some View {
        MimicActivityClock(running: self.summary.status == "running" && !self.summary.stale && self.summary.startedAt != nil) { now in
            HStack(spacing: self.compact ? 3 : 8) {
                Text(self.summary.startedAt.map { ciDate($0) } ?? "—").lineLimit(1)
                    .mimicHelp(text("ci.time.begin") + " · " + (self.summary.startedAt?.formatted(date: .complete, time: .complete) ?? "—"))
                    .accessibilityLabel(text("ci.time.begin"))
                    .accessibilityValue(self.summary.startedAt.map { ciDate($0) } ?? "—")
                if self.compact { Text("·").accessibilityHidden(true) }
                else { Spacer(minLength: 0) }
                Group {
                    if self.compact { Text(self.elapsed(now)) }
                    else { Label(self.elapsed(now), systemImage: "timer") }
                }.lineLimit(1).fixedSize()
                    .mimicHelp(text("ci.time.duration")).accessibilityLabel(text("ci.time.duration"))
                    .accessibilityValue(self.elapsed(now))
            }.monospacedDigit().foregroundStyle(.secondary).mimicFont(.caption)
        }.mimicImmediate()
    }
    private func elapsed(_ now: Date) -> String {
        let value = self.summary.status == "running" && !self.summary.stale
            ? self.summary.startedAt.map { now.timeIntervalSince($0) } : self.summary.duration
        return value.map(ciElapsed) ?? "—"
    }
}

/// Completion belongs inside a run, rather than on the outside edge of its container.
struct CICompactProgress: View {
    private var theme = MimicTheme()
    let summary: CICompactSummary
    var inline = false
    var showsCount = true
    private var layout: AnyLayout { self.inline ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 3)) }
    var body: some View {
        self.layout {
            MimicProgressBar(value: self.summary.fraction, color: theme.color(self.showsCount ? .usageOlive : .progress), label: text("ci.checks.progress"),
                             trackColor: self.showsCount ? nil : self.theme.color(.line))
                .scaleEffect(x: 1, y: self.theme.retro ? 1 : 2.0 / 3.0).frame(height: self.theme.retro ? 13 : 4)
            if self.showsCount { Text(self.summary.fraction == nil ? (self.inline ? "—" : text("ci.compact.progress.unknown")) : "\(self.summary.completed ?? 0)/\(self.summary.total ?? 0)")
                .mimicFont(.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                .accessibilityLabel(self.summary.fraction == nil ? text("ci.compact.progress.unknown") : text("ci.checks.progress"))
            }
        }
    }
}

struct CIProjectName: View {
    let checkout: String
    var body: some View {
        HStack(spacing: 4) {
            Text("·")
            Text(URL(fileURLWithPath: self.checkout).lastPathComponent).lineLimit(1).truncationMode(.middle)
        }.mimicFont(.caption).foregroundStyle(.secondary).mimicHelp(self.checkout)
    }
}

/// Stable identities keep keyboard focus on its run when active priority changes their order.
struct CICompactRuns: View {
    let summaries: [CICompactSummary]
    let open: (CICompactSummary) -> Void
    var model: TaskCoordinator? = nil
    @Environment(\.mimicTextScale) private var textScale
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(self.summaries, id: \.identity) { summary in
                let repair = self.model?.ciRepair.latest(for: summary)
                let repairCaption = repair.map {
                    text($0.sending ? "ci.analysis.sending" : $0.blockerCode == "delivery" ? "ci.analysis.deliveryError" : "ci.repair.stage." + $0.stage)
                }
                let body = CICompactBody(summary: summary, fillsAvailableHeight: true, condensed: true, showsContext: false, repairCaption: repairCaption)
                // Both sizes keep an 8-point inset inside the hover surface. Only the
                // gap above the footer stretches; completed runs reserve no progress row.
                VStack(alignment: .leading, spacing: 0) {
                    Button { self.open(summary) } label: {
                        body
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .topLeading).contentShape(Rectangle())
                    }.buttonStyle(RowButtonStyle(contentInsets: EdgeInsets(), showsHoverBackground: false))
                        .mimicActionHelp(text("ci.run.information"))
                        .accessibilityLabel((summary.displayID ?? text("ci.compact.launch")) + " · " + summary.branch)
                        .accessibilityValue(([body.statusLabel, body.current].compactMap { $0 } +
                            (summary.active ? [body.progressCount == "—" ? text("ci.compact.progress.unknown") : body.progressCount] : [])).joined(separator: " · "))
                    Spacer(minLength: 4 * self.textScale)
                    HStack(spacing: self.textScale > 1 ? 2 : 4) {
                        CICompactTiming(summary: summary, compact: true).frame(maxWidth: .infinity, alignment: .leading).layoutPriority(-1)
                        if (summary.canAnalyze || repair.map { !$0.finished } == true), let model = self.model {
                            CIAnalysisButton(model: model, coordinator: model.ciRepair, summary: summary)
                        }
                        if let url = summary.gitlabURL, ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
                            CIGitLabButton(url: url, compact: true)
                        }
                    }.frame(height: 28 * self.textScale)
                }.padding(8 * self.textScale)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .modifier(CIRunSurface(inset: self.summaries.count == 2))
                    .background(PanelControlRegion())
                    .id(summary.checkout + "\0" + summary.identity)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("ci.compact.run." + summary.id)
            }
        }.frame(maxHeight: .infinity, alignment: .top)
    }
}

/// Shared lavender pointer feedback preserves the same list identity in compact and detailed CI.
struct CIRunSurface: ViewModifier {
    var inset = true
    @State private var hovered = false
    private var theme = MimicTheme()
    func body(content: Content) -> some View {
        content.background(self.hovered ? self.theme.color(.accentSoft) : self.inset ? self.theme.color(.paper) : .clear,
                           in: RoundedRectangle(cornerRadius: self.theme.retro ? 0 : 10))
            .onHover { self.hovered = $0 }
    }
}

struct CIActivitySection: View {
    let summary: CICompactSummary
    let open: () -> Void
    let hide: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.seal").foregroundStyle(PanelCardPalette.color(.ci))
                Text(text("panel.block.ci")).mimicFont(.heading)
                CIProjectName(checkout: self.summary.checkout)
                Spacer(minLength: 0)
                BootstrapIconButton(symbol: "xmark", label: text("ci.compact.hide"), action: self.hide, inControlBar: true)
            }.mimicRetroHeading()
            CICompactBody(summary: self.summary).allowsHitTesting(false)
        }.padding(MimicMetrics.cardInsets).frame(width: MimicMetrics.cardWidth, alignment: .leading)
            .background(CardMouseSurface(open: self.open, label: text("ci.compact.open")))
            .accessibilityIdentifier("ci.quick.activity")
    }
}
