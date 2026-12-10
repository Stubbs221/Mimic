//
//  AIUsageViews.swift
//  Mimic
//
//  Created by Василий Маслов on 05.10.2026.
import AppKit
import SwiftUI
import MimicCore

/// The existing status button remains the only click target and panel anchor.
@MainActor
enum AIUsageStatusPresentation {
    static func apply(button: NSStatusBarButton, usage: AIUsageCoordinator, marker: StatusIcon.Marker, health: String, icon: NSImage? = nil) {
        button.image = icon ?? StatusIcon.image(marker: marker)
        button.imagePosition = .imageLeading
        button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        button.title = " " + usage.percentage
        button.toolTip = text("app.name") + " · " + health + "\n" + usage.statusDescription
        button.setAccessibilityLabel(text("app.name"))
        button.setAccessibilityValue(health + " · " + usage.statusDescription)
    }
}

struct AIUsageSection: View {
    @ObservedObject var model: TaskCoordinator
    let usage: AIUsageCoordinator
    var showsHeader = true
    private var expanded: Bool { !self.showsHeader || self.model.expandedSection == .usage }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if self.showsHeader {
            Button { self.model.toggleSection(.usage) } label: {
                HStack(spacing: MimicMetrics.medium) {
                    Image(systemName: "chart.bar").frame(width: 24)
                    Text(text("usage.title")).mimicFont(.heading).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 4)
                    Text(self.usage.activeProvider.displayName).foregroundStyle(.secondary)
                    Text(self.usage.percentage).monospacedDigit()
                    Image(systemName: self.expanded ? "chevron.up" : "chevron.down").font(.system(size: 9))
                }.contentShape(Rectangle())
            }.buttonStyle(RowButtonStyle(contentInsets: EdgeInsets(top: MimicMetrics.medium, leading: MimicMetrics.medium, bottom: MimicMetrics.medium, trailing: MimicMetrics.medium))).mimicActionHelp(self.usage.statusDescription, describing: true)
                .accessibilityIdentifier("usage.toggle").accessibilityValue(disclosureValue(self.expanded) + " · " + self.usage.statusDescription)
            }
            MimicCollapse(expanded: self.expanded, source: self.model.navigationSource) {
                VStack(alignment: .leading, spacing: MimicMetrics.medium) {
                    let active = self.usage.activeProvider
                    ForEach([active] + AIProvider.allCases.filter { $0 != active }, id: \.self) { provider in
                        AIUsageProviderView(provider: provider, usage: self.usage)
                    }
                    HStack {
                        Button(text("usage.refresh")) { self.usage.refreshVisible() }.buttonStyle(MimicAuxiliaryButtonStyle())
                            .disabled(!self.usage.refreshing.isEmpty).accessibilityIdentifier("usage.refresh")
                        if !self.usage.refreshing.isEmpty { ProgressView().controlSize(.small).accessibilityLabel(text("usage.refreshing")) }
                    }
                }.padding(.top, MimicMetrics.medium).onAppear { self.usage.detailsOpened() }
            }
        }.id(PanelSection.usage.scrollID)
            .onChange(of: self.expanded) { _, expanded in if !expanded { AIUsageTrendPopoverController.dismissAll() } }
            .onChange(of: self.usage.activeProvider) { _, _ in AIUsageTrendPopoverController.dismissAll() }
    }
}

private struct AIUsageProviderView: View {
    private var theme = MimicTheme()
    let provider: AIProvider
    let usage: AIUsageCoordinator
    private var snapshot: AIUsageSnapshot? { self.usage.snapshots[self.provider] }
    private var expanded: Bool { self.usage.isExpanded(self.provider) }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { self.usage.toggleProvider(self.provider) } label: {
                HStack(spacing: 8) {
                    Text(self.provider.displayName).mimicFont(.body, weight: .semibold)
                    if self.usage.activeProvider == self.provider {
                        Spacer(minLength: 4)
                        Text(text("usage.lastUsed")).mimicFont(.caption).mimicForeground(.muted)
                    }
                    Spacer(minLength: 4)
                    Text(self.usage.percentage(for: self.provider)).mimicFont(.caption).monospacedDigit().mimicForeground(.muted)
                    Image(systemName: self.expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9))
                        .mimicForeground(.muted)
                        .accessibilityHidden(true)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle(contentInsets: EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)))
            .accessibilityIdentifier("usage.provider.toggle." + self.provider.rawValue)
            .accessibilityValue(disclosureValue(self.expanded))
            if self.expanded {
                VStack(alignment: .leading, spacing: 8) {
                    Text(self.snapshot?.plan ?? text("usage.plan.unknown")).mimicFont(.caption).mimicForeground(.muted).lineLimit(1)
                    ForEach(AIUsagePeriod.allCases, id: \.self) { period in self.window(period) }
                    AIUsageTrendView(provider: self.provider, points: self.usage.histories[self.provider] ?? [], unknownModels: self.usage.unknownModels[self.provider] ?? []).equatable()
                        .accessibilityIdentifier("usage.trend." + self.provider.rawValue)
                    if self.usage.refreshing.contains(self.provider) {
                        Text(text("usage.refreshing")).mimicFont(.caption).mimicForeground(.muted)
                    } else if let error = self.usage.errors[self.provider] {
                        Text(text(error.localizationKey)).mimicFont(.caption).mimicForeground(.muted).fixedSize(horizontal: false, vertical: true)
                        if case .rateLimited = error, let retry = self.usage.nextRefresh[self.provider] {
                            Text(text("usage.retry") + " " + retry.formatted(date: .omitted, time: .shortened)).mimicFont(.caption).mimicForeground(.muted)
                        }
                    }
                    if self.provider == .glm, self.snapshot == nil {
                        Link(text("opencode.usage.dashboard"), destination: URL(string: "https://z.ai/manage-apikey/coding-plan/personal/usage")!)
                    }
                    if let fetched = self.snapshot?.fetchedAt {
                        Text(text("usage.updated") + " " + fetched.formatted(date: .omitted, time: .shortened)).mimicFont(.caption).mimicForeground(.muted)
                    }
                }.padding(EdgeInsets(top: 4, leading: 10, bottom: 10, trailing: 10))
            }
        }
        .background {
            let outline = RoundedRectangle(cornerRadius: self.theme.retro ? 0 : MimicTheme.metric(.controlRadius))
            outline.fill(self.theme.color(.raised))
            outline.strokeBorder(self.theme.color(.line), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
            .accessibilityIdentifier("usage.provider." + self.provider.rawValue)
            .onChange(of: self.expanded) { _, expanded in if !expanded { AIUsageTrendPopoverController.dismiss(for: self.provider) } }
    }

    private func window(_ period: AIUsagePeriod) -> some View {
        let window = self.snapshot?.window(period)
        let remaining = window?.remainingPercent
        let state = AIUsagePace.evaluate(window: window, stale: self.snapshot?.isStale(at: self.usage.currentDate) ?? false, now: self.usage.currentDate)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(text("usage.period." + period.rawValue)).mimicFont(.body, weight: .semibold)
                Spacer(minLength: 4)
                self.warning(state)
            }
            if let window, let summary = AICompactWindowSummary(window: window, snapshotStale: state == .stale, now: self.usage.currentDate) {
                AIUsageMeterControl(provider: self.provider, summary: summary, now: self.usage.currentDate)
            } else {
                AIUsageMeter(provider: self.provider, fraction: nil, pace: .unavailable).accessibilityHidden(true)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(self.remainingText(remaining)).mimicFont(.caption).monospacedDigit()
                Spacer(minLength: 4)
                if let reset = window?.resetsAt {
                    Text(text("usage.reset") + " " + reset.formatted(date: .abbreviated, time: .shortened))
                        .mimicFont(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                } else if remaining != nil {
                    Text(text("usage.reset.unknown")).mimicFont(.caption).foregroundStyle(.secondary)
                }
            }
            if state == .stale { Text(text("usage.stale")).mimicFont(.caption).foregroundStyle(.secondary) }
        }.accessibilityElement(children: .contain)
    }
    private func remainingText(_ remaining: Double?) -> String {
        remaining.map { "\(Int($0.rounded()))% " + text("usage.remaining") } ?? text("usage.unavailable")
    }
    @ViewBuilder private func warning(_ state: AIUsagePace.State) -> some View {
        switch state {
        case let .closeToLimit(spare, _, _):
            Text(String(format: text("usage.pace.spare"), spare)).mimicFont(.caption).foregroundStyle(.secondary).mimicHelp(self.tooltip(state))
        case .spent:
            self.flame(text("usage.pace.spent"), state: state)
        case let .runningOut(at, _, _):
            self.flame(at.map { text("usage.pace.limitAt") + " " + $0.formatted(date: .abbreviated, time: .shortened) }, state: state)
        default: EmptyView()
        }
    }
    private func flame(_ label: String?, state: AIUsagePace.State) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "flame.fill").mimicForeground(.error).accessibilityLabel(text("usage.pace.limit"))
            if let label { Text(label).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
        }.mimicFont(.caption).mimicHelp(self.tooltip(state))
    }
    private func tooltip(_ state: AIUsagePace.State) -> String {
        let forecast = switch state {
        case .spent: text("usage.pace.spent")
        case let .healthy(projected): String(format: text("usage.pace.leftAtReset"), Int((100 - projected).rounded()))
        case let .closeToLimit(_, projected, _): String(format: text("usage.pace.usedAtReset"), Int(projected.rounded()))
        case let .runningOut(_, projected, _):
            String(format: text(projected > 100 ? "usage.pace.overAtReset" : "usage.pace.usedAtReset"), Int((projected > 100 ? projected - 100 : projected).rounded()))
        case .stale: text("usage.stale")
        default: text("usage.pace.unavailable")
        }
        return state.tick == nil ? forecast : forecast + "\n" + text("usage.compact.paceMarker")
    }
}

// MARK: - Reported balance and pacing

/// The compact graph and the meter remain independent keyboard controls.
struct AIUsageMeterControl: View {
    let provider: AIProvider
    let summary: AICompactWindowSummary
    let now: Date
    @State private var showingHelp = false
    private var theme = MimicTheme()

    var body: some View {
        Button {
            self.showingHelp.toggle()
        } label: {
            AIUsageMeter(provider: self.provider, fraction: self.summary.fraction, pace: self.summary.pace)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).background(PanelControlRegion())
        .accessibilityIdentifier("usage.meter." + self.provider.rawValue + "." + self.summary.id.rawValue)
        .accessibilityLabel(self.summary.title)
        .accessibilityValue(self.summary.tooltip)
        .mimicHelp(self.summary.tooltip)
        .popover(isPresented: self.$showingHelp, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text(self.summary.title).mimicFont(.heading)
                Text(self.summary.forecast).mimicForeground(.muted)
                Text(self.summary.window.resetsAt == nil ? text("usage.reset.unknown") : text("usage.reset") + " " + self.summary.resetText(now: self.now))
                    .mimicForeground(.muted)
                if self.summary.pace.tick != nil { Text(text("usage.compact.paceMarker")).mimicForeground(.muted) }
            }.mimicFont(.caption).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(12).frame(width: 300)
                .background(self.theme.color(.surface))
                .accessibilityIdentifier("usage.meter.help")
                .onExitCommand { self.showingHelp = false }
        }
    }
}

/// The fill is the reported balance. The marker locates an even rate of use on the same track.
struct AIUsageMeter: View {
    let provider: AIProvider
    let fraction: Double?
    let pace: AIUsagePace.State
    private var theme = MimicTheme()
    private var accessibility = MimicAccessibility()

    var body: some View {
        GeometryReader { geometry in
            let inset: CGFloat = self.theme.retro ? 3 : 0
            let trackWidth = max(0, geometry.size.width - 2 * inset)
            ZStack(alignment: .leading) {
                if self.theme.retro {
                    NativeRetroArtwork(appearance: self.theme.appearance, kind: .progress(self.fraction))
                } else {
                    Capsule().fill(self.theme.color(.line))
                    if let fraction = self.fraction {
                        Capsule().fill(self.theme.usageColor(self.pace, provider: self.provider))
                            .frame(width: trackWidth * fraction)
                    }
                    if self.accessibility.increasedContrast {
                        Capsule().strokeBorder(self.theme.color(.ink), lineWidth: 0.5)
                    }
                }
                if let tick = self.pace.tick, trackWidth >= 2 {
                    RoundedRectangle(cornerRadius: self.theme.retro ? 0 : 1)
                        .fill(self.theme.color(.muted))
                        .frame(width: 2, height: self.theme.retro ? 7 : 6)
                        .offset(x: inset + min(trackWidth - 2, max(0, trackWidth * tick - 1)))
                }
            }
        }.frame(height: self.theme.retro ? 13 : 6)
    }
}
