//
//  CIRepairOptions.swift
//  Mimic
//
//  Created by Василий Маслов on 29.10.2026.
import SwiftUI
import MimicCore

/// The selected jobs and actions stay with their pipeline when the feed refreshes.
struct CIRepairOptions: View {
    let model: TaskCoordinator
    @ObservedObject var coordinator: CIRepairCoordinator
    let summary: CICompactSummary
    @State private var excluded: Set<Int> = []

    private var selected: [Int] { (summary.failedChecks ?? []).map(\.id).filter { !excluded.contains($0) } }

    var body: some View {
        let session = coordinator.latest(for: summary)
        if let session, session.stage != "cancelled" {
            CIRepairProgress(model: model, coordinator: coordinator, session: session)
        } else {
            VStack(alignment: .leading, spacing: MimicMetrics.medium) {
                Text(text("ci.analysis.title")).mimicFont(.heading).accessibilityAddTraits(.isHeader)
                Text([summary.branch, summary.sha.map { String($0.prefix(8)) }].compactMap { $0 }.joined(separator: " · "))
                    .mimicFont(.caption).mimicForeground(.muted).fixedSize(horizontal: false, vertical: true)
                ForEach(summary.failedChecks ?? [], id: \.id) { job in
                    Toggle(isOn: Binding(get: { !excluded.contains(job.id) }, set: { checked in
                        if checked { excluded.remove(job.id) } else { excluded.insert(job.id) }
                    })) {
                        Text(job.name).fixedSize(horizontal: false, vertical: true)
                    }.toggleStyle(MimicCheckboxStyle()).mimicFont(.body).tint(MimicTheme().color(.accent))
                        .accessibilityIdentifier("ci.repair.job." + String(job.id))
                }
                Text(text("ci.repair.permission")).mimicFont(.caption).mimicForeground(.muted)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: MimicMetrics.small) {
                    CIAnalysisButton(model: model, coordinator: coordinator, summary: summary, mode: .repairAndPush, compact: false, selectedIDs: selected)
                    CIAnalysisButton(model: model, coordinator: coordinator, summary: summary, mode: .analyze, compact: false, selectedIDs: selected)
                }.disabled(selected.isEmpty)
            }
        }
    }
}

/// Presents verified local evidence per job and keeps the remote CI outcome independent.
struct CIRepairProgress: View {
    let model: TaskCoordinator
    @ObservedObject var coordinator: CIRepairCoordinator
    let session: CIRepairSession
    @State private var controlError = false

    var body: some View {
        let summary = session.snapshot.summary
        let stage = session.mode == .analyze && session.stage == "verification" ? "analysisVerification" : session.stage
        let failedDelivery = !session.sending && session.blockerCode == "delivery"
        VStack(alignment: .leading, spacing: MimicMetrics.medium) {
            Text(text(session.mode == .analyze ? "ci.repair.analysisTitle" : "ci.analysis.title"))
                .mimicFont(.heading).accessibilityAddTraits(.isHeader)
            Text([session.source?.branch ?? summary.branch,
                  (session.source?.headSHA ?? summary.sha).map { String($0.prefix(8)) }].compactMap { $0 }.joined(separator: " · "))
                .mimicFont(.caption).mimicForeground(.muted)
            if !failedDelivery {
                Text(text(session.awaitingDraft ? "ci.repair.draftReady" : session.sending ? "ci.analysis.sending" : "ci.repair.stage." + stage)).mimicFont(.body, weight: .semibold)
                    .mimicForeground(session.stage == "cancelled" ? .muted : session.finished ? .success : session.canResume ? .warning : .accent)
            }
            if !session.sending && !failedDelivery {
                ForEach(session.selectedJobs, id: \.id) { job in
                    let result = session.verifications.first { $0.jobID == job.id }
                    let label = session.skippedJobs.contains(job.id) ? text("ci.repair.retried") : result.map { "Local PASS · \($0.passed)" } ?? text("ci.repair.pending")
                    Text(job.name + " · " + label).mimicFont(.caption).mimicForeground(result == nil ? .muted : .success)
                }
            }
            if let commit = session.commitSHA { Text("Commit · " + commit).mimicFont(.caption).textSelection(.enabled) }
            if failedDelivery || controlError {
                Text(text("ci.analysis.unavailable")).mimicFont(.caption).mimicForeground(.warning)
            } else if let error = session.error, !session.sending {
                Text(error).mimicFont(.caption).mimicForeground(.warning).textSelection(.enabled)
            }
            if session.stage == "pushed" { Text(text("ci.repair.ciPending")).mimicFont(.caption).mimicForeground(.muted) }
            if session.canResume {
                CIAnalysisButton(model: model, coordinator: coordinator, summary: summary, mode: session.mode, compact: false,
                                 selectedIDs: session.selectedJobs.map(\.id), retry: true)
            }
            if session.canStop && !session.sending {
                Button(text("stop")) {
                    do { try model.stopCIRepair(session); controlError = false }
                    catch { controlError = true }
                }.buttonStyle(MimicAuxiliaryButtonStyle()).disabled(coordinator.busy.contains(session.id))
                    .accessibilityIdentifier("ci.repair.stop")
            }
        }.fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("ci.repair.progress")
    }
}
