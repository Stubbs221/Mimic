//
//  BuildResourceRecoveryView.swift
//  Mimic
//
//  Created by Василий Маслов on 27.10.2026.
import SwiftUI
import MimicCore

struct BuildResourceReason: View {
    let check: BuildResourceCheck
    var compact = false
    private var identity: String {
        check.title + " · " + text("bootstrap.platform.short." + check.platform.rawValue) + (check.expectedVersion.map { " · " + $0 } ?? "")
    }
    private var message: String {
        String(format: text("build.resources.short." + check.status.rawValue), check.title)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !compact { Text(identity).mimicFont(.caption).mimicForeground(.muted) }
            Text(message).mimicFont(.caption).mimicForeground(.warning).lineLimit(compact ? 1 : nil)
                .mimicHelp(String(format: text("build.resources." + check.status.rawValue), check.title) + " · " + identity)
                .accessibilityIdentifier("build.resources.reason")
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// R1 uses the primary slot in both compact sizes; it never opens Extended to start a repair.
struct BuildResourceRestoreButton: View {
    @ObservedObject var model: TaskCoordinator
    let project: ProjectContext
    let platform: BootstrapPlatform
    let check: BuildResourceCheck
    var retry = false
    var height: CGFloat = 32
    var body: some View {
        Button {
            Task {
                do { _ = try await model.restoreBuildResources(project: project, platform: platform, resourceID: check.id, requestID: UUID()) }
                catch { model.message = text("build.resources.recoveryFailed") }
            }
        } label: {
            let key = retry ? "build.resources.retry" : check.status == .missing ? "build.resources.add" : check.status == .stale ? "build.resources.update" : "build.resources.prepare"
            Text(text(key)).mimicFont(height < 32 ? .caption : .body, weight: .medium).lineLimit(1).frame(maxWidth: .infinity)
        }.buttonStyle(MimicAuxiliaryButtonStyle(primary: true, height: height, horizontalPadding: 8))
            .disabled(!check.canRecover || model.resourceRecoveryAdmissions.contains(model.buildResourceKey(project: project, platform: platform)) || model.admissionsClosed || model.switchingBranch)
            .accessibilityIdentifier("build.resources.restore")
    }
}

/// Recovery is an ordinary queued profile action, with the same cancel and log ownership as other tools.
struct BuildResourceRecoveryView: View {
    @ObservedObject var model: TaskCoordinator
    let project: ProjectContext
    let platform: BootstrapPlatform
    let state: BuildResourceState
    let record: TaskRecord?
    var compact = false
    private var theme = MimicTheme()
    private var pending: Bool { record == nil || record.map { [.queued, .running].contains($0.status) || model.agentMetadataPending.contains($0.id) } == true }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if pending {
                Text(text(record?.status == .queued ? "build.resources.queued" : "build.resources.restoring")).mimicFont(.body).lineLimit(1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                let name = state.blocker?.title ?? text("build.resources.verifying")
                Text(name).lineLimit(1).mimicHelp(name)
                Spacer(minLength: 0)
                if let record {
                    MimicActivityClock(running: pending) { now in
                        let seconds = max(0, Int((record.finishedAt ?? now).timeIntervalSince(record.startedAt ?? record.createdAt)))
                        Text(String(format: "%02d:%02d", seconds / 60, seconds % 60)).monospacedDigit()
                    }
                }
            }.mimicFont(.caption).mimicForeground(theme.retro ? .ink : .muted)
            if pending {
                MimicProgressBar(value: nil, color: theme.color(.progress), label: text("build.resources.restoring"))
            }
            if compact { Spacer(minLength: pending ? 4 : 0) }
            if !pending {
                Text(text("build.resources.recoveryFailed")).mimicFont(.caption).mimicForeground(.warning)
                    .mimicHelp(record?.error ?? text("build.resources.recoveryFailed"))
            }
            HStack(spacing: 8) {
                if let record, [.queued, .running].contains(record.status) {
                    Button { model.cancel(id: record.id) } label: {
                        Text(text("build.resources.stop")).mimicFont(.caption, weight: .medium).frame(maxWidth: .infinity)
                    }
                        .buttonStyle(MimicAuxiliaryButtonStyle(height: 28))
                        .accessibilityIdentifier("build.resources.cancel")
                } else if !pending, let check = state.blocker {
                    BuildResourceRestoreButton(model: model, project: project, platform: platform, check: check, retry: true, height: 28)
                }
                if let record {
                    Button { model.showHistory(id: record.id, focusTerminal: true) } label: {
                        Text(text("build.resources.log")).mimicFont(.caption, weight: .medium).frame(maxWidth: .infinity)
                    }
                        .buttonStyle(MimicAuxiliaryButtonStyle(height: 28)).accessibilityIdentifier("build.resources.log")
                }
            }.padding(.top, !pending || !compact ? 4 : 0)
        }.accessibilityIdentifier("build.resources.activity")
    }
}
