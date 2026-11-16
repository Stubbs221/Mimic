//
//  CleanupCardView.swift
//  Mimic
//
//  Created by Василий Маслов on 15.11.2026.
import Accessibility
import MimicCore
import SwiftUI

/// The coordinator owns cleanup and cancellation. This view owns only the transient result.
struct CleanupCardView: View {
    @ObservedObject var model: TaskCoordinator
    @Environment(\.mimicTextScale) private var textScale
    @State private var result: TaskRecord?
    @State private var checkout = ""
    private var theme = MimicTheme()
    private var latest: TaskRecord? { model.latestCleanupResult(checkout: model.selectedProjectPath) }

    var body: some View {
        Group {
            if let active = model.activeCleanup {
                if active.project.path == model.selectedProjectPath { running(active) }
                else { Text(text("cleanup.otherCheckout")).mimicFont(.body).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity) }
            } else if let result {
                outcome(result).transition(.opacity)
            } else {
                ready.transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { checkout = model.selectedProjectPath }
        .onChange(of: model.selectedProjectPath) { _, next in
            checkout = next
            result = nil
        }
        .onChange(of: model.panelVisible) { _, visible in if !visible { result = nil } }
        .onChange(of: model.activeCleanup?.id) { _, id in if id != nil { result = nil } }
        .onChange(of: latest?.id) { _, id in
            guard model.panelVisible, checkout == model.selectedProjectPath, let latest, latest.id == id,
                  let finished = latest.finishedAt, Date().timeIntervalSince(finished) < 4 else { return }
            result = latest
            AccessibilityNotification.Announcement(text("status." + latest.status.rawValue)).post()
        }
        .task(id: result?.id) {
            guard let id = result?.id else { return }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            guard result?.id == id else { return }
            let reduceMotion = model.motionSettings.nativeReduceMotion
            let policy = MimicMotionPolicy(source: .automatic, reduceMotion: reduceMotion, retro: theme.retro)
            withAnimation(reduceMotion ? nil : policy.animation(.status)) { result = nil }
        }
    }

    // MARK: - Ready and running

    private var ready: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !theme.retro {
                Text(text("panel.block.cleanup")).mimicFont(.heading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PanelDragHeaderRegion())
            }
            Spacer(minLength: 0)
            VStack(spacing: 8) {
                launch(.derivedDataCleanup)
                launch(.fullCleanup)
            }
            if theme.retro { Spacer(minLength: 0) }
        }.frame(maxHeight: .infinity)
    }

    private func launch(_ tool: ProjectTool) -> some View {
        let title = name(tool)
        let execution = try? model.profileExecution(tool.action)
        let effects = model.toolEffects(tool, execution: execution) + " " + text("cleanup.xcodeQuit")
        return Button { model.launchTool(tool) } label: {
            if tool == .fullCleanup {
                ViewThatFits(in: .horizontal) {
                    Text(title).fixedSize()
                    Text(text("cleanup.full.short")).fixedSize()
                }.frame(maxWidth: .infinity)
            } else {
                Text("Derived\u{200B}Data").multilineTextAlignment(.center).frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(TileGridButtonStyle(height: 44 * textScale, horizontalPadding: 6))
        .disabled(!model.canLaunchTool(tool))
        .mimicActionHelp(effects)
        .accessibilityLabel(title)
        .accessibilityHint(effects)
        .accessibilityIdentifier("cleanup.launch." + tool.rawValue)
        .background(PanelControlRegion())
    }

    private func running(_ record: TaskRecord) -> some View {
        let phase = model.cleanupPhase(record)
        return VStack(alignment: .leading, spacing: 5) {
            commandName(record.cleanupTool).mimicFont(.heading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PanelDragHeaderRegion())
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 4) {
                Text(text("cleanup.phase." + phase)).mimicFont(.body).lineLimit(3)
                if phase == "running" {
                    let progress = model.cleanupProgress[record.id]
                    MimicProgressBar(value: progress.map { Double($0.completed) / Double($0.total) },
                                     color: theme.color("accent"), label: text("cleanup.progress"))
                        .accessibilityIdentifier("cleanup.progress")
                    if let progress {
                        let counts = String(format: text("cleanup.progress." + progress.unit.rawValue), progress.completed, progress.total)
                        ViewThatFits(in: .horizontal) {
                            Text(counts).fixedSize()
                            Text(String(format: text("cleanup.progress.short"), progress.completed, progress.total))
                        }.mimicFont(.caption).foregroundStyle(theme.color("muted")).accessibilityLabel(counts)
                    }
                }
            }
            Spacer(minLength: 0)
            Button { model.cancel(id: record.id) } label: {
                Text(text("cleanup.cancel")).frame(maxWidth: .infinity)
            }.buttonStyle(TileGridButtonStyle(height: 32 * textScale, horizontalPadding: 4))
                .disabled(phase == "cancelling")
                .accessibilityIdentifier("cleanup.cancel")
                .background(PanelControlRegion())
        }
    }

    // MARK: - Result

    private func outcome(_ record: TaskRecord) -> some View {
        let status = text("status." + record.status.rawValue)
        let color = theme.color(record.status == .succeeded ? "success" : record.status == .cancelled ? "muted" : "error")
        let symbol = record.status == .succeeded ? "checkmark" : record.status == .cancelled ? "minus" : "exclamationmark"
        return VStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                Label(status, systemImage: symbol).mimicFont(.workTitle).fixedSize()
                VStack(spacing: 4) {
                    Image(systemName: symbol).accessibilityHidden(true)
                    Text(status).mimicFont(.heading).multilineTextAlignment(.center)
                }
            }.foregroundStyle(color).accessibilityLabel(status)
            commandName(record.cleanupTool).mimicFont(.caption).foregroundStyle(theme.color("muted"))
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("cleanup.result")
    }

    private func commandName(_ tool: ProjectTool?) -> some View {
        ViewThatFits(in: .horizontal) {
            Text(name(tool)).fixedSize()
            Text(tool == .fullCleanup ? text("cleanup.full.short") : "Derived\u{200B}Data")
        }.accessibilityLabel(name(tool))
    }

    private func name(_ tool: ProjectTool?) -> String {
        tool == .fullCleanup ? text("tool.name.fullCleanup") : "DerivedData"
    }
}
