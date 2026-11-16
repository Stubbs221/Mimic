//
//  CIViews.swift
//  Mimic
//
//  Created by Василий Маслов on 02.10.2026.
import AppKit
import SwiftUI
import MimicCore

struct CIStatusBadge: View {
    let status: String
    private var theme = MimicTheme()
    private var color: Color {
        switch self.status {
        case "success": self.theme.color(.success)
        case "failed", "error", "submissionFailed": self.theme.color(.error)
        case "running", "pending", "preparing", "waiting_for_resource", "created": self.theme.color(.accent)
        default: self.theme.color(.muted)
        }
    }
    private var symbol: String { FooterCIStatus.pipelineSymbol(self.status) }

    var body: some View {
        let localized = text("ci.status." + self.status)
        Label(localized.hasPrefix("ci.status.") ? self.status : localized, systemImage: self.symbol).mimicFont(.caption).foregroundStyle(self.color).mimicStatus(self.status)
    }
}

/// One bounded history combines personal and subscribed pipelines; launch preferences never filter it.
struct CISection: View {
    var model: TaskCoordinator? = nil
    @ObservedObject var state: CIState
    @ObservedObject var settings: CISettingsModel
    var launch: CILaunchModel? = nil
    var jenkins: JenkinsSettings? = nil
    var openSettings: (() -> Void)? = nil
    var showsHeader = true
    var presented = true
    @Binding var expanded: Bool
    @State private var showingSearch = false
    @State private var userQuery = ""

    var body: some View {
        if self.state.context?.connection != nil || self.settings.connection != nil {
            VStack(alignment: .leading, spacing: MimicMetrics.medium) {
                if self.showsHeader { HStack {
                    Text("CI").mimicFont(.heading).accessibilityAddTraits(.isHeader)
                    if let owner = self.state.user { Text("@" + owner.username).mimicFont(.caption).foregroundStyle(.secondary).lineLimit(1).mimicHelp(owner.name) }
                    Spacer(minLength: 4)
                } }
                if self.expanded {
                    if let connection = self.state.context?.connection ?? self.settings.connection {
                        CICredentialAccessView(session: self.settings.credentialSession, id: connection.id, service: "GitLab", openSettings: self.openSettings) { await self.settings.requestCredentialAccess(connection: connection) }
                    }
                    if let jenkins, let connection = jenkins.connection {
                        CICredentialAccessView(session: jenkins.credentialSession, id: connection.id, service: "Jenkins", openSettings: self.openSettings) { await jenkins.requestCredentialAccess() }
                    }

                    self.extendedContent
                    if self.state.selectedPipelineID == nil { DisclosureGroup(text("ci.tracked.title")) {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(self.state.trackedUsers) { group in
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(group.user.name).lineLimit(2).mimicHelp(group.user.name)
                                        Text("@" + group.user.username).foregroundStyle(.secondary).lineLimit(1).mimicHelp(group.user.username)
                                        if let error = group.error, error != .credential, error != .authentication { Text(text(error.localizationKey)).mimicForeground(.warning) }
                                    }
                                    Spacer(minLength: 4)
                                    Button { self.state.untrack(group.id) } label: { Image(systemName: "person.badge.minus") }
                                        .buttonStyle(RowButtonStyle()).mimicActionHelp(text("ci.tracking.stop"), describing: true)
                                        .accessibilityLabel(text("ci.tracking.stop") + " · " + group.user.name)
                                }
                            }
                            Button(text("ci.tracking.add")) { self.showingSearch.toggle(); if !self.showingSearch { self.userQuery = ""; self.state.searchUsers("") } }
                                .disabled(self.state.user == nil).accessibilityIdentifier("ci.tracking.add")
                            if self.showingSearch { self.memberSearch }
                        }.padding(.top, 6)
                    }.mimicFont(.caption) }
                }
            }
            .onAppear { self.state.setFeedPresented(self.expanded && self.presented, preserveSelection: self.expanded && !self.presented) }
            .onDisappear { self.state.setFeedPresented(false) }
            .onChange(of: self.expanded) { _, value in self.state.setFeedPresented(value && self.presented, preserveSelection: value && !self.presented) }
            .onChange(of: self.presented) { _, value in self.state.setFeedPresented(value && self.expanded, preserveSelection: self.expanded && !value) }
            .onChange(of: self.state.context) { _, _ in self.launch?.contextChanged() }
            .onChange(of: self.state.user?.id) { previous, _ in self.userQuery = ""; self.showingSearch = false; if previous != nil { self.launch?.contextChanged() } }
        } else if let openSettings {
            CIConnectionSetupView(full: true, openSettings: openSettings)
        }
    }

    @ViewBuilder private var extendedContent: some View {
        if let pipelineID = self.state.selectedPipelineID,
           let entry = self.state.visibleEntries.first(where: { ($0.pipeline?.id ?? $0.run?.pipelineID) == pipelineID }) {
            self.heading("GitLab")
            CIPipelineCard(state: self.state, entry: entry, model: self.model, presented: self.presented)
            Button(text("ci.feed.title")) { self.state.clearDetails() }.buttonStyle(MimicAuxiliaryButtonStyle())
                .accessibilityIdentifier("ci.feed.back")
        } else {
            VStack(alignment: .leading, spacing: 6) {
                self.heading("GitLab")
                if let owner = self.state.user { Text("@" + owner.username).mimicFont(.caption).mimicForeground(.muted).mimicHelp(owner.name) }
            }
            if let launch {
                VStack(alignment: .leading, spacing: 6) {
                    self.heading("Jenkins")
                    CILaunchActions(launch: launch, preferences: launch.preferences, presented: self.presented)
                    if let run = self.state.personalEntries.compactMap(\.run).first(where: {
                        $0.status == "queued" && $0.checkout.path == (self.model?.ciInspection?.checkout ?? self.state.context?.checkout)
                    }) { CIQueuedRun(branch: run.branch, url: run.queueURL) }
                }
            }
            self.recentRuns
        }
    }

    private var recentRuns: some View {
        VStack(alignment: .leading, spacing: 6) {
            self.heading(text("ci.feed.title"))
            if let error = self.state.error, error != .credential,
               self.settings.connection.flatMap({ self.settings.credentialSession.failures[$0.id] }) == nil {
                self.heading(text("ci.feed.error")).mimicForeground(.warning)
                Text(text(error.localizationKey)).mimicFont(.caption).mimicForeground(.muted)
                if let date = self.state.loadedAt {
                    Text(text("ci.feed.cached") + " · " + ciDate(date)).mimicFont(.caption).mimicForeground(.muted)
                }
                Button(text("ci.feed.retry")) { self.state.refresh(manual: true) }
                    .buttonStyle(MimicAuxiliaryButtonStyle()).disabled(self.state.loading)
            }
            if self.state.visibleEntries.isEmpty, self.state.error == nil {
                if self.state.loading { CISkeleton(presented: self.presented) }
                else { Text(text("ci.empty")).mimicFont(.caption).mimicForeground(.muted) }
            }
            ForEach(self.state.visibleEntries) { entry in
                if let id = entry.pipeline?.id ?? entry.run?.pipelineID {
                    Button { self.state.revealPipeline(id) } label: {
                        HStack(spacing: 6) {
                            Text("#\(id)").mimicFont(.caption)
                            CIStatusBadge(status: entry.status)
                        }.padding(.vertical, 3).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(RowButtonStyle(contentInsets: EdgeInsets()))
                        .mimicActionHelp(entry.branch, describing: true).accessibilityIdentifier("ci.feed.run." + entry.id)
                } else if entry.status != "queued" {
                    CIPipelineCard(state: self.state, entry: entry, model: self.model, presented: self.presented)
                }
            }
            if self.state.historyIncomplete { Text(text("ci.history.incomplete")).mimicFont(.caption).mimicForeground(.muted) }
            if self.state.canShowMore {
                Button(text("ci.feed.more")) { self.state.showMore() }.buttonStyle(MimicAuxiliaryButtonStyle())
                    .disabled(self.state.loading).accessibilityIdentifier("ci.feed.more")
            }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).mimicFont(.heading).accessibilityAddTraits(.isHeader)
    }

    private var memberSearch: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(text("ci.tracking.search"), text: self.$userQuery).textFieldStyle(.roundedBorder).mimicInput()
                .accessibilityLabel(text("ci.tracking.search")).accessibilityIdentifier("ci.tracking.search")
                .onChange(of: self.userQuery) { _, query in self.state.searchUsers(query) }
            if self.state.searching { ProgressView().controlSize(.small) }
            if let error = self.state.searchError { Text(text(error.localizationKey)).mimicForeground(.warning) }
            if !self.userQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !self.state.searching, self.state.searchError == nil, self.state.searchResults.isEmpty {
                Text(text("ci.tracking.noResults")).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(self.state.searchResults) { user in
                        Button { self.state.track(user); self.userQuery = ""; self.showingSearch = false } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(user.name).lineLimit(2)
                                Text("@" + user.username).foregroundStyle(.secondary).lineLimit(1)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(RowButtonStyle()).mimicActionHelp(user.name + " · @" + user.username, describing: true)
                            .accessibilityLabel(text("ci.tracking.add") + " · " + user.name + " · @" + user.username)
                    }
                }
            }.frame(maxHeight: 180)
        }.mimicFont(.body)
    }

}

struct CIPipelineDetailsView: View {
    var presented = true
    @ObservedObject
    var state: CIState
    private var stages: [String] {
        var seen = Set<String>()
        return (self.state.details?.jobs ?? []).sorted { $0.id < $1.id }.map(\.stage).filter { seen.insert($0).inserted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if self.state.loadingDetails, self.state.details == nil { CISkeleton(presented: self.presented && self.state.visible) }
            if let details = state.details {
                if !details.jobs.isEmpty { Text(text("ci.checks.title")).mimicFont(.heading).accessibilityAddTraits(.isHeader) }
                ForEach(self.stages, id: \.self) { stage in
                    Text(stage).mimicFont(.caption, weight: .semibold).foregroundStyle(.secondary)
                    ForEach(details.jobs.filter { $0.stage == stage }.sorted { $0.id < $1.id }) { job in
                        HStack {
                            Text(job.name).lineLimit(1).truncationMode(.middle).mimicHelp(job.name)
                            Spacer()
                            if job.allowFailure { Image(systemName: "info.circle").mimicHelp(text(job.status == "failed" ? "ci.job.allowedFailure" : "ci.allowed.failure")) }
                            CIStatusBadge(status: job.status)
                            CIWebButton(url: job.webURL)
                        }
                        if job.allowFailure, job.status == "failed" { Text(text("ci.job.allowedFailure")).foregroundStyle(.secondary) }
                    }
                }
                if !details.bridges.isEmpty { Text(text("ci.children")).mimicFont(.heading).accessibilityAddTraits(.isHeader) }
                ForEach(details.bridges) { bridge in
                    HStack {
                        Text(bridge.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        CIStatusBadge(status: bridge.downstreamPipeline?.status ?? bridge.status)
                        CIWebButton(url: bridge.downstreamPipeline?.webURL ?? bridge.webURL)
                    }
                }
                if let error = details.bridgeError { Text(text("ci.children.error") + " " + text(error.localizationKey)).mimicForeground(.warning) }
                if details.jobs.isEmpty, details.bridges.isEmpty, details.bridgeError == nil { Text(text("ci.jobs.empty")).foregroundStyle(.secondary) }
            }
        }.mimicFont(.caption)
    }
}

struct CIWebButton: View {
    let url: URL
    var title: String? = nil
    @Environment(\.openURL) private var openURL
    var body: some View {
        Group {
            if let title {
                Button(title, action: self.open).buttonStyle(MimicAuxiliaryButtonStyle())
            } else {
                Button(action: self.open) { Image(systemName: "arrow.up.right.square") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(text("ci.open.browser"))
                    .mimicIconHelp(text("ci.open.browser"))
            }
        }.background(PanelControlRegion())
    }
    private func open() {
        if ["https", "http"].contains(self.url.scheme?.lowercased() ?? "") { self.openURL(self.url) }
    }
}

/// The queue link and waiting message belong to a run Jenkins has admitted.
struct CIQueuedRun: View {
    let branch: String
    let url: URL?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text("ci.status.queued")).mimicFont(.heading).accessibilityAddTraits(.isHeader)
            Text(text("ci.queue.accepted")).mimicFont(.body).mimicForeground(.accent)
            Text(self.branch).mimicFont(.caption).mimicForeground(.muted).mimicHelp(self.branch)
            Text(text("ci.queue.waiting")).mimicFont(.caption).mimicForeground(.muted)
            if let url { CIWebButton(url: url, title: text("ci.open.jenkins")) }
        }.accessibilityIdentifier("ci.queue.confirmed")
    }
}

/// Shared native form; the setup wizard adds a frame, grouped settings omit it.
struct CISettingsView: View {
    @ObservedObject var settings: CISettingsModel
    let hasCheckout: Bool
    var framed = true
    var body: some View {
        SettingsFormContainer(framed: self.framed) {
            CIConnectionForm(service: "GitLab", connected: self.settings.connection != nil,
                             checking: self.settings.checking, verified: self.settings.verified,
                             error: self.settings.error.map { text($0.localizationKey) },
                             unavailable: self.hasCheckout ? nil : text("settings.connection.checkout"),
                             check: self.settings.check, save: self.settings.save, disconnect: self.settings.disconnect,
                             identifier: "gitlab") {
                SettingsField(title: text("settings.field.server"), connectionControl: true) {
                    TextField("https://gitlab.example.com", text: self.$settings.address).mimicInput().accessibilityIdentifier("gitlab.address")
                }
                SettingsField(title: text("ci.project"), connectionControl: true) {
                    TextField("team/mobile", text: self.$settings.projectPath).mimicInput().accessibilityIdentifier("gitlab.project")
                }
                SettingsField(title: text("ci.token"), connectionControl: true) {
                    SecureField(text(self.settings.connection == nil ? "settings.token.placeholder" : "ci.token.replace"), text: self.$settings.enteredToken)
                        .mimicInput().accessibilityIdentifier("gitlab.token")
                }
                Text(text("ci.token.scope")).mimicFont(.caption).foregroundStyle(.secondary)
            } credential: {
                if let connection = self.settings.connection {
                    CICredentialAccessView(session: self.settings.credentialSession, id: connection.id, service: "GitLab", alwaysShow: true) {
                        await self.settings.requestCredentialAccess()
                    }
                }
            }
        }
    }
}

/// Compact actions retain their intrinsic labels and flow onto another line when necessary.
struct MimicActionLayout: Layout {
    private let spacing = MimicMetrics.medium

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        self.arrangement(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arrangement = self.arrangement(width: bounds.width, subviews: subviews)
        for (index, point) in arrangement.points.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), anchor: .topLeading, proposal: .unspecified)
        }
    }

    private func arrangement(width: CGFloat, subviews: Subviews) -> (size: CGSize, points: [CGPoint]) {
        var points: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, usedWidth: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0; y += rowHeight + self.spacing; rowHeight = 0
            }
            points.append(CGPoint(x: x, y: y))
            usedWidth = max(usedWidth, x + size.width)
            rowHeight = max(rowHeight, size.height)
            x += size.width + self.spacing
        }
        return (CGSize(width: usedWidth, height: y + rowHeight), points)
    }
}
