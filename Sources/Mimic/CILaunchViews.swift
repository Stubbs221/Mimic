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
    @State private var showingBranches = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @FocusState private var branchFocused: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let selected = self.launch.selected {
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
            .onAppear { self.launch.setVisible(self.presented, preserveDraft: !self.presented) }
            .onChange(of: self.presented) { _, value in if !value { self.showingBranches = false }; self.launch.setVisible(value, preserveDraft: !value) }
            .onDisappear { self.launch.setVisible(false, preserveDraft: true) }
    }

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
            TextField(text("ci.launch.search"), text: self.$query).textFieldStyle(.roundedBorder).mimicInput()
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
                        }.buttonStyle(BranchSelectionButtonStyle(current: self.launch.branch == branch)).focused(self.$branchFocused, equals: branch)
                            .accessibilityAddTraits(self.launch.branch == branch ? .isSelected : [])
                            .onKeyPress(.downArrow) { self.moveBranchFocus(from: branch, by: 1); return .handled }
                            .onKeyPress(.upArrow) { self.moveBranchFocus(from: branch, by: -1); return .handled }
                    }
                }
            }.frame(maxHeight: 260)
        }.mimicFont(.caption).padding(16).frame(width: 360)
            .onAppear { self.searchFocused = true }
            .onExitCommand { self.showingBranches = false }
    }

    private func moveBranchFocus(from branch: String, by offset: Int) {
        guard let index = self.launch.branches.firstIndex(of: branch), !self.launch.branches.isEmpty else { return }
        self.branchFocused = self.launch.branches[min(self.launch.branches.count - 1, max(0, index + offset))]
    }

}
