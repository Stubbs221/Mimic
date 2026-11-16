//
//  BranchWorktreeReleaseControls.swift
//  Mimic
//
//  Created by Василий Маслов on 02.11.2026.
import Foundation
import MimicCore
import SwiftUI

/// Both the compact header and full panel retain the actual recovery action, without opening task details.
struct BranchWorktreeReleaseControls: View {
    @ObservedObject var model: TaskCoordinator
    let operation: BranchSwitchOperation
    let release: BranchWorktreeRelease
    @State private var confirming = false
    @State private var acknowledged = false
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(release.branch).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Text(release.path).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if release.released == true {
                Text(text(release.archived == true ? "branch.release.archived" : "branch.release.done")).mimicForeground(.success)
                if operation.phase == .succeeded && release.archived != true {
                    if release.mimicOwned == true {
                        Button(text("branch.release.archive")) {
                            Task { do { try await model.archiveBranchWorktree(operation.id) } catch { self.error = text("branch.error.archiveUnsafe") } }
                        }.disabled(model.switchingBranch)
                    } else if let thread = release.archiveThreadID, let url = URL(string: "codex://threads/" + thread.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!) {
                        Button(text("branch.release.archiveChat")) { NSWorkspace.shared.open(url) }
                        Text(text("branch.release.archiveHelp")).foregroundStyle(.secondary)
                    }
                }
            } else {
                ForEach(release.blockers, id: \.self) { Text(text($0)).mimicForeground(.warning) }
                if operation.phase == .awaitingWorktreeRelease && release.blockers.isEmpty {
                    Button(text("branch.release.action")) { acknowledged = false; error = ""; confirming = true }
                        .disabled(model.switchingBranch)
                } else if [.awaitingWorktreeRelease, .failed].contains(operation.phase) {
                    Button(text("branch.release.checkAgain")) { self.checkAgain() }.disabled(model.switchingBranch)
                }
            }
            if !error.isEmpty { Text(error).mimicForeground(.warning).fixedSize(horizontal: false, vertical: true) }
        }
        .accessibilityIdentifier("branch.worktreeRelease")
        .popover(isPresented: $confirming) {
            VStack(alignment: .leading, spacing: 12) {
                Text(text("branch.release.action")).mimicFont(.heading)
                Text(release.branch).textSelection(.enabled)
                Text(release.path).textSelection(.enabled)
                Text(text("branch.release.checked"))
                Text(text("branch.release.externalUnknown")).foregroundStyle(.secondary)
                Toggle(text("branch.release.acknowledge"), isOn: $acknowledged).toggleStyle(MimicCheckboxStyle())
                if !error.isEmpty { Text(error).mimicForeground(.warning) }
                VStack(alignment: .leading, spacing: 8) {
                    Button(text("branch.release.dismiss")) { confirming = false }.keyboardShortcut(.cancelAction)
                    Button(text("branch.release.action")) {
                        do {
                            _ = try model.releaseBranchWorktree(operation.id, token: release.token, confirmed: acknowledged)
                            confirming = false
                        } catch { self.error = (error as? BranchSwitchBlocker)?.message ?? text("branch.error.releaseChanged") }
                    }.disabled(!acknowledged || model.switchingBranch)
                }
            }
            .padding(16).frame(idealWidth: 420, maxWidth: 480).fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: release.token) { _, _ in confirming = false; acknowledged = false; error = "" }
    }

    private func checkAgain() {
        do { _ = try model.startBranchSwitch(operation.selectionID, project: operation.source, requestID: UUID(), threadID: operation.sourceThreadID) }
        catch { self.error = (error as? BranchSwitchBlocker)?.message ?? text("branch.error.releaseChanged") }
    }
}
