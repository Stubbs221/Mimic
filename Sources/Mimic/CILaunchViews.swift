//
//  CILaunchViews.swift
//  Mimic
//
//  Created by Василий Маслов on 05.10.2026.
import SwiftUI
import MimicCore

/// Intrinsic button labels share the same wrapping layout at every panel width.
struct CILaunchButton: View {
    let kind: RemoteCIKind
    var isExpanded = false
    var disabled = false
    var helpKey: String? = nil
    let action: () -> Void
    var body: some View {
        Button(text("ci.launch." + self.kind.rawValue), action: self.action)
            .buttonStyle(MimicAuxiliaryButtonStyle()).disabled(self.disabled)
            .background(PanelControlRegion())
            .mimicActionHelp(text(self.helpKey ?? "ci.launch." + self.kind.rawValue), describing: true)
            .accessibilityValue(disclosureValue(self.isExpanded))
            .accessibilityIdentifier("ci.launch." + self.kind.rawValue)
    }
}

struct CILaunchPreferencesView: View {
    @ObservedObject var preferences: CILaunchPreferences
    var framed = true
    var body: some View {
        SettingsFormContainer(framed: self.framed) {
            VStack(alignment: .leading, spacing: 8) {
                Text(text("ci.launch.preferences")).mimicFont(.heading)
                SettingsSwitch(title: text("ci.launch.showQualityGates"), isOn: self.$preferences.qualityGates, identifier: "ci.launch.showQualityGates")
                SettingsSwitch(title: text("ci.launch.showBeta"), isOn: self.$preferences.beta, identifier: "ci.launch.showBeta")
                Text(text("ci.launch.preferences.detail")).mimicFont(.caption).foregroundStyle(.secondary)
            }.mimicFont(.body)
        }
    }
}

/// The native form uses a searchable remote branch, without touching the local checkout.
struct CILaunchActions: View {
    @ObservedObject var launch: CILaunchModel
    @ObservedObject var preferences: CILaunchPreferences
    var presented = true
    var standalone: RemoteCIKind? = nil
    var full = false
    var project: ProjectContext? = nil
    var connect: () -> Void = {}
    private var projectName: String { project.map { URL(fileURLWithPath: $0.path).lastPathComponent } ?? "" }
    private var theme = MimicTheme()
    @State private var showingBranches = false
    @State private var showingParameters = false
    @State private var dismissedRun: UUID?
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @FocusState private var branchFocused: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let standalone {
                self.compact(standalone)
            } else if let selected = self.launch.selected {
                self.form(selected)
            } else {
                ForEach(self.preferences.kinds, id: \.self) { kind in
                    CILaunchButton(kind: kind,
                                   disabled: self.launch.contracts[kind] == nil || self.launch.checking.contains(kind) || self.launch.submitting,
                                   helpKey: self.launch.capabilityErrors[kind]) { self.launch.open(kind) }
                }
                if !self.launch.checking.isEmpty, self.launch.contracts.isEmpty { CISkeleton(presented: self.presented) }
                if let error = self.preferences.kinds.compactMap({ self.launch.capabilityErrors[$0] }).first,
                   !(self.launch.credentialBlocked && ["ci.error.credential", "jenkins.error.credential", "ci.error.authentication", "jenkins.error.authentication"].contains(error)) {
                    self.unavailable(error) { self.launch.refreshCapabilities() }
                }
            }
        }.mimicFont(.caption)
            .onAppear { self.launch.setVisible(self.presented, preserveDraft: !self.presented); self.prepareStandalone() }
            .onChange(of: self.presented) { _, value in
                if !value { showingBranches = false; showingParameters = false }
                launch.setVisible(value, preserveDraft: !value)
                prepareStandalone()
            }
            .onChange(of: project) { _, _ in
                if standalone != nil { showingBranches = false; showingParameters = false; launch.contextChanged() }
            }
            .onChange(of: self.standalone.flatMap { self.launch.contracts[$0] }) { _, _ in self.prepareStandalone() }
            .onDisappear { self.launch.setVisible(false, preserveDraft: true) }
    }

    // MARK: - Standalone action cards

    private func prepareStandalone() {
        guard presented, let standalone, launch.selected == nil else { return }
        launch.open(standalone)
    }

    @ViewBuilder private func compact(_ kind: RemoteCIKind) -> some View {
        if let run = launch.latestRun, run.id != dismissedRun {
            compactRun(run)
        } else if launch.credentialBlocked || launch.capabilityErrors[kind] == "ci.launch.configure" {
            Text(text("ci.launch.configure")).mimicFont(.caption).mimicForeground(.muted)
                .lineLimit(2).mimicHelp(text("ci.launch.configure"))
            Spacer(minLength: 4)
            compactButton(text("settings"), action: connect)
        } else if let error = launch.capabilityErrors[kind] {
            Text(text(error)).mimicFont(.caption).mimicForeground(.error).lineLimit(2).mimicHelp(text(error))
            Spacer(minLength: 4)
            compactButton(text("ci.feed.retry")) { launch.refreshCapabilities() }
        } else {
            let layout = full ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(spacing: 4))
            if full, !projectName.isEmpty {
                Text(projectName + " · Jenkins").mimicFont(.caption).mimicForeground(.muted).lineLimit(1)
            }
            layout {
                compactButton(launch.branch.isEmpty ? text("ci.launch.branch") : launch.branch, symbol: "chevron.down") {
                    query = ""; showingBranches = true; launch.searchBranches("")
                }.disabled(launch.selected == nil || launch.submitting)
                    .accessibilityIdentifier("ci.launch.branch").mimicHelp(launch.branch)
                    .mimicPopover(isPresented: $showingBranches, width: 320, keepsPresentationOnThemeChange: true) { branchPicker }
                compactButton(parameterTitle(kind), symbol: kind == .beta ? "chevron.right" : "chevron.down") { showingParameters = true }
                    .disabled(launch.selected == nil || launch.submitting)
                    .accessibilityIdentifier("ci.action.parameters")
                    .mimicPopover(isPresented: $showingParameters, width: 320, keepsPresentationOnThemeChange: true) { parameterPicker(kind) }
            }
            Spacer(minLength: 2)
            let issue = launch.message ?? launch.branchError
            compactButton(text(launch.submitting ? "ci.launch.submitting" : "ci.launch.submit"), primary: true) { launch.submit() }
                .disabled(!launch.canSubmit).accessibilityIdentifier("ci.launch.submit")
                .mimicActionHelp(issue.map(text) ?? text("ci.launch.submit"), describing: issue != nil)
            if let issue {
                Text(text(issue)).mimicFont(.caption).mimicForeground(.error).lineLimit(1).mimicHelp(text(issue))
            }
        }
    }

    private func compactButton(_ title: String, symbol: String? = nil, primary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title).lineLimit(1).truncationMode(.middle)
                if let symbol { Image(systemName: symbol).font(.system(size: 8)).accessibilityHidden(true) }
            }.frame(maxWidth: .infinity)
        }.buttonStyle(MimicAuxiliaryButtonStyle(primary: primary, height: 28, horizontalPadding: 6))
            .background(PanelControlRegion())
    }

    private func parameterTitle(_ kind: RemoteCIKind) -> String {
        switch kind {
        case .uiTests: text("ci.card.plan") + " · " + launch.plan.rawValue
        case .qualityGates: String(format: text("ci.card.gates"), launch.gates.values.count(where: { $0 }), QualityGate.allCases.count)
        case .beta: text("ci.card.beta")
        }
    }

    private func parameterPicker(_ kind: RemoteCIKind) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(parameterTitle(kind)).mimicFont(.heading, weight: .semibold).accessibilityAddTraits(.isHeader)
            switch kind {
            case .uiTests:
                ForEach(launch.availablePlans, id: \.self) { plan in
                    compactButton(plan.rawValue, symbol: launch.plan == plan ? "checkmark" : nil) {
                        launch.plan = plan; showingParameters = false
                    }
                }
            case .qualityGates:
                ForEach(QualityGate.allCases, id: \.self) { gate in
                    Toggle(text(gate.localizationKey), isOn: Binding(get: { launch.gates[gate] == true }, set: { launch.gates[gate] = $0 }))
                        .toggleStyle(MimicCheckboxStyle())
                }
            case .beta:
                Text(text("ci.card.beta.server")).mimicForeground(.muted)
                SettingsField(title: text("ci.launch.product")) { Text(launch.betaValue(.target) ?? "—") }
                SettingsField(title: text("ci.launch.rebase")) { Text(launch.betaValue(.rebase).flatMap { $0.isEmpty ? nil : $0 } ?? text("ci.launch.none")) }
                SettingsField(title: "Firebase") { Text(text(launch.betaValue(.upload)?.uppercased() == "TRUE" ? "ci.launch.enabled" : "ci.launch.disabled")) }
            }
            compactButton(text("panel.chrome.close")) { showingParameters = false }
        }.padding(12).mimicFont(.body)
            .onExitCommand { showingParameters = false }
    }

    private func compactRun(_ run: ProfileRemoteRun) -> some View {
        let finished = run.jobs.count { ["success", "failed", "canceled", "skipped"].contains($0.status) }
        let fraction = run.jobs.isEmpty ? nil : Double(finished) / Double(run.jobs.count)
        let failed = run.jobs.count { $0.status == "failed" && !$0.allowFailure }
        let unknown = run.status == "unknown"
        let label = unknown ? text("ci.card.unknown") : failed > 0 && run.terminal
            ? String(format: text("ci.card.failedChecks"), failed, run.jobs.count)
            : fraction != nil && !run.terminal ? String(format: text("ci.card.progress"), finished, run.jobs.count)
            : text("ci.status." + run.status)
        return VStack(alignment: .leading, spacing: 4) {
            Text(label).mimicFont(.caption).mimicForeground(unknown ? .warning : run.status == "failed" ? .error : run.status == "success" ? .success : .accent)
                .lineLimit(2).mimicStatus(label)
            Text([run.branch, projectName].filter { !$0.isEmpty }.joined(separator: " · "))
                .mimicFont(.caption).mimicForeground(.muted).lineLimit(1).truncationMode(.middle).mimicHelp(run.branch)
            if !run.terminal, !run.submissionUnconfirmed, run.status != "queued" {
                MimicProgressBar(value: fraction, color: theme.color(.progress), label: text("ci.checks.progress"))
            }
            Text(run.createdAt, style: .time).mimicFont(.caption).mimicForeground(.muted).mimicImmediate()
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                if let url = run.buildURL ?? run.queueURL ?? (unknown ? run.jenkins.baseURL.appendingPathComponent("queue") : nil) {
                    Link(unknown ? text("ci.card.checkQueue") : "Jenkins", destination: url).buttonStyle(MimicAuxiliaryButtonStyle(height: 26))
                }
                if let url = run.pipelineURL { Link("GitLab", destination: url).buttonStyle(MimicAuxiliaryButtonStyle(height: 26)) }
                if run.terminal, !run.submissionUnconfirmed {
                    compactButton(text("ci.card.new")) { dismissedRun = run.id; prepareStandalone() }
                }
            }
        }.accessibilityIdentifier("ci.action.run")
    }

    // MARK: - Extended launch form

    private func form(_ kind: RemoteCIKind) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text("ci.launch." + kind.rawValue)).mimicFont(.heading).accessibilityAddTraits(.isHeader)
            Text(text("ci.launch.branch")).mimicFont(.caption).mimicForeground(.muted)
            Button {
                self.query = ""; self.showingBranches = true; self.launch.searchBranches("")
            } label: {
                HStack {
                    Image(systemName: "arrow.triangle.branch")
                    Text(self.launch.branch.isEmpty ? text("ci.launch.branch") : self.launch.branch).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                }.frame(maxWidth: .infinity).frame(minHeight: 28)
            }.buttonStyle(MimicAuxiliaryButtonStyle()).accessibilityIdentifier("ci.launch.branch")
                .mimicActionHelp(self.launch.branch, describing: true).popover(isPresented: self.$showingBranches) { self.branchPicker }
            if kind == .uiTests {
                Text(text("ci.launch.plan")).mimicFont(.caption).mimicForeground(.muted)
                Picker(text("ci.launch.plan"), selection: self.$launch.plan) {
                    ForEach(self.launch.availablePlans, id: \.self) { plan in Text(plan.rawValue).tag(plan) }
                }.labelsHidden()
                    .mimicSelection(text("ci.launch.plan"), selection: self.$launch.plan,
                                    options: self.launch.availablePlans.map { .init($0.rawValue, $0) }, labelsHidden: true)
            }
            if kind == .qualityGates {
                ForEach(QualityGate.allCases, id: \.self) { gate in
                    Toggle(text(gate.localizationKey), isOn: Binding(get: { self.launch.gates[gate] == true }, set: { self.launch.gates[gate] = $0 })).toggleStyle(MimicCheckboxStyle())
                }
            }
            if kind == .beta, self.launch.reviewedContract != nil {
                Text(text("ci.launch.product") + " · " + (self.launch.betaValue(.target) ?? "—"))
                Text(text("ci.launch.rebase") + " · " + (self.launch.betaValue(.rebase).flatMap { $0.isEmpty ? nil : $0 } ?? text("ci.launch.none")))
                Text("Firebase · " + text(self.launch.betaValue(.upload) == "TRUE" ? "ci.launch.enabled" : "ci.launch.disabled"))
            }
            let branchUnavailable = self.launch.branchError != nil && self.launch.branch.isEmpty
            if let error = self.launch.branchError, branchUnavailable {
                self.unavailable(error) { self.launch.searchBranches(self.query) }
            } else {
                let message = self.launch.hasUnconfirmedSubmission ? "ci.launch.submissionUnknown"
                    : self.launch.message == "ci.launch.submissionUnknown" ? nil : self.launch.message
                if let message, !(self.launch.credentialBlocked && ["ci.error.credential", "jenkins.error.credential", "ci.error.authentication", "jenkins.error.authentication"].contains(message)) {
                    Text(text(message)).mimicForeground(.warning).fixedSize(horizontal: false, vertical: true)
                }
            }
            MimicActionLayout {
                if !branchUnavailable {
                    Button(text(self.launch.submitting ? "ci.launch.submitting" : "ci.launch.submit")) { self.launch.submit() }
                        .buttonStyle(MimicAuxiliaryButtonStyle(primary: true)).disabled(!self.launch.canSubmit)
                        .accessibilityIdentifier("ci.launch.submit")
                }
                Button(text("ci.launch.close")) { self.launch.close() }
                    .buttonStyle(MimicAuxiliaryButtonStyle()).accessibilityIdentifier("ci.launch.close")
            }
        }.mimicFont(.body)
            .background(PanelControlRegion())
            .disabled(self.launch.submitting)
    }
    private func unavailable(_ error: String, retry: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text("ci.launch.unavailable")).mimicFont(.heading)
            Text(text(error)).mimicForeground(.warning).fixedSize(horizontal: false, vertical: true)
            Button(text("ci.feed.retry"), action: retry).buttonStyle(MimicAuxiliaryButtonStyle())
                .disabled(!self.launch.checking.isEmpty || self.launch.searchingBranches)
        }
    }

    private var branchPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text("ci.launch.branch")).mimicFont(.heading)
            TextField(text("ci.launch.search"), text: self.$query).mimicRoundedInput()
                .focused(self.$searchFocused).accessibilityIdentifier("ci.launch.branch.search")
                .onChange(of: self.query) { _, value in self.launch.searchBranches(value) }
                .onKeyPress(.downArrow) { self.branchFocused = self.launch.branches.first; return .handled }
            if self.launch.searchingBranches { CISkeleton(presented: self.showingBranches) }
            else if let error = self.launch.branchError {
                self.unavailable(error) { self.launch.searchBranches(self.query) }
            } else if self.launch.branches.isEmpty { Text(text("ci.launch.noBranches")).foregroundStyle(.secondary) }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(self.launch.branches, id: \.self) { branch in
                        Button {
                            self.launch.chooseBranch(branch); self.showingBranches = false
                        } label: {
                            HStack {
                                Text(branch).font(.system(.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 4)
                                if self.launch.branch == branch { Image(systemName: "checkmark") }
                            }.frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                        }.buttonStyle(BranchSelectionButtonStyle(current: self.launch.branch == branch))
                            .focused(self.$branchFocused, equals: branch).focusEffectDisabled()
                            .accessibilityAddTraits(self.launch.branch == branch ? .isSelected : [])
                            .onKeyPress(.downArrow) { self.moveBranchFocus(from: branch, by: 1); return .handled }
                            .onKeyPress(.upArrow) { self.moveBranchFocus(from: branch, by: -1); return .handled }
                    }
                }
            }.frame(maxHeight: 260)
        }.mimicFont(.caption).padding(16).frame(width: standalone == nil ? 360 : nil)
            .onAppear { self.searchFocused = true }
            .onExitCommand { self.showingBranches = false }
    }

    private func moveBranchFocus(from branch: String, by offset: Int) {
        guard let index = self.launch.branches.firstIndex(of: branch), !self.launch.branches.isEmpty else { return }
        self.branchFocused = self.launch.branches[min(self.launch.branches.count - 1, max(0, index + offset))]
    }

}
