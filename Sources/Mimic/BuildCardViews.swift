// Created by Василий Маслов on 09.10.2026.
import SwiftUI
import MimicCore

/// The grid supplies the icon/title once. Every compact size owns its launch and cancellation controls.
struct BuildCardView: View {
    @ObservedObject var model: TaskCoordinator
    @ObservedObject var builds: BuildCoordinator
    var full = false
    var extended = false
    private var theme = MimicTheme()
    @Environment(\.mimicTextScale) private var textScale
    @State private var popup = ""
    @State private var action = "run"
    @State private var search = ""
    @State private var dismissedSuccessID: UUID?
    private struct SuccessStatus: Hashable {
        let id: UUID
        let expiresAt: Date
    }
    private var successStatus: SuccessStatus? {
        guard !extended, let record = builds.panelActivity, record.status == .succeeded else { return nil }
        return SuccessStatus(id: record.id, expiresAt: (record.finishedAt ?? record.createdAt).addingTimeInterval(5))
    }
    /// Only compact feedback expires; the activity and its detailed result remain available.
    private var statusActivity: BuildActivity? {
        guard let record = builds.panelActivity else { return nil }
        if let success = successStatus, success.id == dismissedSuccessID || success.expiresAt <= .now { return nil }
        return record
    }
    private var resourcePlatform: BootstrapPlatform { builds.catalogue.destinations.first { $0.id == builds.draft.destinationID }?.platform ?? builds.draft.platform ?? .ios }
    private var resources: BuildResourceState { model.project.map { model.cachedBuildResources(project: $0, platform: resourcePlatform) } ?? .init() }
    private var resourceActivity: TaskRecord? { model.project.flatMap { model.buildResourceActivity(project: $0, platform: resourcePlatform) } }
    private var resourceBusy: Bool {
        guard let project = model.project else { return false }
        return model.resourceRecoveryAdmissions.contains(model.buildResourceKey(project: project, platform: resourcePlatform))
            || resourceActivity.map { [.queued, .running].contains($0.status) || model.agentMetadataPending.contains($0.id) } == true
    }
    private var resourceFailure: Bool { resources.blocking && resourceActivity?.status == .failed }
    private var presented: Binding<Bool> { Binding(get: { !popup.isEmpty }, set: { if !$0 { popup = "" } }) }
    private struct ContextKey: Hashable {
        let path: String?, branch: String?, commit: String?, developer: String?, target: String?, configuration: String?, profile: String?, revision: String?, platform: String
    }
    private var contextKey: ContextKey {
        ContextKey(path: model.project?.path, branch: model.project?.branch, commit: model.project?.commit,
                   developer: model.project?.developerDirectory, target: model.project?.appleTarget?.path,
                   configuration: model.project?.appleTarget?.configurationProject, profile: model.activeProfile?.id, revision: model.activeProfile?.revision, platform: resourcePlatform.rawValue)
    }

    private var targets: [BuildTestTarget] { builds.panelTestTargets }
    private var destination: String { builds.catalogue.destinations.first { $0.id == builds.draft.destinationID }?.name ?? text("build.chooseDevice") }
    private var targetSelection: Binding<String> {
        Binding(get: { builds.draft.testTarget ?? "" }, set: { value in
            builds.draft.testTarget = value.isEmpty ? nil : value
            builds.draft.testIdentifiers = []
            builds.draft.testPlan = targets.first { $0.name == value }?.testPlan ?? ""
        })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: extended ? 12 : 4) {
            if (resourceBusy || resourceFailure), let project = model.project {
                BuildResourceRecoveryView(model: model, project: project, platform: resourcePlatform, state: resources, record: resourceActivity, compact: !extended)
            } else if extended {
                Picker(text("build.action"), selection: $action) {
                    Text(text("build.tab.build")).tag("build"); Text(text("build.tab.run")).tag("run"); Text(text("build.tab.tests")).tag("tests")
                }.pickerStyle(.segmented).mimicSegments(selection: $action, options: [.init(text("build.tab.build"), "build"), .init(text("build.tab.run"), "run"), .init(text("build.tab.tests"), "tests")]).accessibilityIdentifier("build.tabs")
                settings
                if let check = resources.blocker, let project = model.project {
                    BuildResourceReason(check: check)
                    BuildResourceRestoreButton(model: model, project: project, platform: resourcePlatform, check: check)
                } else {
                    if action == "tests" { targetSection }
                    launch(action, primary: true)
                }
            } else if !extended, builds.loading, builds.panelActivity?.status.isPending != true, let progress = builds.catalogueProgress {
                BuildCatalogueProgressView(progress: progress)
            } else if let record = statusActivity, !extended {
                BuildInlineStatus(builds: builds, record: record, compact: true, full: full, chooseProduct: { popup = "products" })
            } else if !extended {
                compactControls
            }
            if extended, let record = statusActivity {
                BuildInlineStatus(builds: builds, record: record, chooseProduct: { popup = "products" })
            }

            if !builds.message.isEmpty, !resources.blocking, !resourceBusy { Text(builds.message).mimicFont(.caption).mimicForeground(.warning).lineLimit(extended ? nil : 1).mimicHelp(builds.message) }
        }.frame(maxWidth: .infinity, maxHeight: extended ? nil : .infinity, alignment: .topLeading)
            .background(PanelControlRegion())
            .mimicPopover(isPresented: presented) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack { Text(text(popup == "products" ? "build.chooseProduct" : "build.parameters.title")).mimicFont(.heading); Spacer(); Button(text("close")) { popup = "" }.buttonStyle(.plain) }
                    if popup == "products" { products } else { settings }
                }.padding(16).frame(width: 400).fixedSize(horizontal: false, vertical: true)
            }
            .task(id: contextKey) {
                guard let project = model.project else { return }
                await builds.restoreDraft(project: project)
                guard model.activeProfile?.profile.buildResources?.contains(where: { $0.platform == resourcePlatform }) == true else { return }
                while !Task.isCancelled {
                    _ = try? await model.refreshBuildResources(project: project, platform: resourcePlatform)
                    do { try await Task.sleep(for: .seconds(10)) } catch { return }
                }
            }
            .onChange(of: builds.draft) { _, _ in if let project = model.project { builds.saveDraft(project: project) } }
            .task(id: successStatus) {
                guard let success = successStatus else { return }
                let remaining = success.expiresAt.timeIntervalSinceNow
                if remaining > 0 {
                    do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                }
                guard !Task.isCancelled else { return }
                dismissedSuccessID = success.id
            }
            .onChange(of: builds.panelActivity?.stage) { _, stage in if stage == .products, builds.panelActivity?.products?.count ?? 0 > 1 { popup = "products" } }
            .onChange(of: builds.panelActivity?.products) { _, value in if builds.panelActivity?.stage == .products, value?.count ?? 0 > 1 { popup = "products" } }
            .onChange(of: builds.panelActivity?.status) { _, value in if popup == "products", value?.isPending != true { popup = "" } }
            .onChange(of: contextKey) { _, _ in popup = "" }
            .accessibilityIdentifier(extended ? "build.extended" : full ? "build.full" : "build.mini")
    }

    // MARK: - Compact launch controls

    @ViewBuilder private var compactControls: some View {
        if full {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(spacing: 12) { selections.labelsHidden(); targetPicker.labelsHidden() }.frame(maxWidth: .infinity)
                VStack(spacing: resources.blocking ? 8 : 12) { compactActions }.frame(maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity, alignment: .bottomLeading)
        } else {
            VStack(alignment: .leading, spacing: 5) {
                VStack(spacing: 2) {
                    Button { popup = "settings" } label: {
                        HStack(spacing: 6) {
                            Text(parameterSummary).mimicFont(.caption, weight: .medium)
                                .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.down").font(.system(size: 9)).accessibilityHidden(true)
                        }
                    }.buttonStyle(MimicAuxiliaryButtonStyle(height: compactControlHeight, horizontalPadding: 8))
                        .accessibilityIdentifier("build.parameters").mimicHelp(parameterSummary)
                    targetPicker.labelsHidden()
                }
                VStack(spacing: resources.blocking ? 8 : 2) { compactActions }
            }.frame(maxHeight: .infinity, alignment: .bottomLeading)
        }
    }
    private var parameterSummary: String {
        (builds.draft.scheme.isEmpty ? text("build.chooseScheme") : builds.draft.scheme) + " · " + destination
    }
    private var compactControlHeight: CGFloat { theme.retro ? 24 : full ? 28 : 26 }
    @ViewBuilder private var compactActions: some View {
        if let check = resources.blocker, let project = model.project {
            BuildResourceReason(check: check, compact: true)
            BuildResourceRestoreButton(model: model, project: project, platform: resourcePlatform, check: check, height: compactControlHeight)
        } else {
            launch("tests", primary: true)
            launch("run")
        }
    }
    private func launch(_ value: String, primary: Bool = false) -> some View {
        Button {
            if value == "tests" { builds.perform(.test) }
            else if !builds.draftCompatible { popup = "settings" }
            else { builds.perform(intent: value == "run" ? .run : nil) }
        } label: {
            Text(text(value == "tests" ? "build.tests.runTarget" : value == "run" && !extended ? "build.action.run.compact" : "build.action." + value))
                .mimicFont(extended ? .body : .caption, weight: .medium)
                .multilineTextAlignment(.center)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
        }
            .buttonStyle(MimicAuxiliaryButtonStyle(primary: primary, height: (extended ? 32 : compactControlHeight) * textScale, horizontalPadding: 8))
            .disabled(builds.panelBusy || model.project == nil || resources.blocking || resourceBusy || value == "tests" && !builds.testsCompatible)
            .accessibilityIdentifier("build.action." + value)
    }
    private var selections: some View {
        VStack(alignment: .leading, spacing: extended ? 8 : 12) {
            selection(text("build.scheme"), binding: parameter(\.scheme), values: builds.catalogue.schemes.map { .init($0, $0) })
                .accessibilityIdentifier("build.scheme")
            selection(text("build.destination"), binding: parameter(\.destinationID), values: builds.catalogue.destinations.map { .init($0.name, $0.id) })
                .accessibilityIdentifier("build.destination")
        }.disabled(builds.panelBusy)
    }
    private func selection(_ label: String, binding: Binding<String>, values: [MimicSelectionOption<String>]) -> some View {
        let empty = text(label == text("build.tests.target") && values.isEmpty && !builds.loading ? "build.tests.noTargets.short" : "build.choose")
        let options = [MimicSelectionOption(empty, "")] + values
        let height: CGFloat = extended || !popup.isEmpty ? 32 : compactControlHeight
        return VStack(alignment: .leading, spacing: 4) {
            if (extended || !popup.isEmpty) && label != text("build.tests.target") {
                Text(label).mimicFont(.caption).mimicForeground(theme.retro ? .ink : .muted)
            }
            BuildSelectionPopup(title: label, selection: binding, options: options, height: height)
                .padding(.horizontal, theme.retro ? 0 : 6)
                .mimicSelection(label, selection: binding, options: options, labelsHidden: true)
                .accessibilityLabel(label)
                .frame(maxWidth: .infinity)
                .frame(height: height * textScale)
                .background {
                    if !theme.retro {
                        RoundedRectangle(cornerRadius: MimicTheme.metric(.controlRadius))
                            .fill(theme.color(.raised))
                            .overlay { RoundedRectangle(cornerRadius: MimicTheme.metric(.controlRadius)).strokeBorder(theme.color(.line)) }
                    }
                }
        }
    }
    private var targetPicker: some View {
        selection(text("build.tests.target"), binding: targetSelection, values: targets.map { .init($0.name, $0.name) })
            .disabled(builds.panelBusy || builds.loading || targets.isEmpty).accessibilityIdentifier("build.tests.target")
    }
    private var targetSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider(); Text(text("build.tests.target")).mimicFont(.heading)
            targetPicker
            if targets.isEmpty, !builds.loading { Text(text("build.tests.noTargets")).mimicFont(.caption).foregroundStyle(.secondary) }
        }
    }
    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text("build.environment")).mimicFont(.heading)
            selections
            DisclosureGroup(text("build.moreSettings")) {
                selection(text("build.configuration"), binding: parameter(\.configuration), values: builds.catalogue.configurations.map { .init($0, $0) })
            }.disabled(builds.panelBusy)
            Button(text("build.refreshSettings")) { Task { if let project = model.project { await builds.refreshCatalogue(project: project, includeTestPlans: true, force: true) } } }
                .buttonStyle(MimicAuxiliaryButtonStyle()).disabled(builds.loading || builds.panelBusy)
            if builds.loading, let progress = builds.catalogueProgress { BuildCatalogueProgressView(progress: progress) }
            if !builds.message.isEmpty { Text(builds.message).mimicFont(.caption).mimicForeground(.warning) }
        }
    }
    private var products: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let record = builds.panelActivity {
                ForEach(record.products ?? []) { product in Button(product.name) { try? builds.chooseProduct(product.id, activityID: record.id); popup = "" } }
                Button(text("build.stop")) { builds.cancel(record.id); popup = "" }
            }
        }
    }
    private func parameter(_ keyPath: WritableKeyPath<BuildParameters, String>) -> Binding<String> {
        Binding(get: { builds.draft[keyPath: keyPath] }, set: { value in
            builds.draft[keyPath: keyPath] = value; builds.draft.testIdentifiers = []
            if keyPath == \.scheme, let project = model.project { Task { await builds.refreshCatalogue(project: project, scheme: value, includeTestPlans: true) } }
        })
    }
}

struct BuildCatalogueProgressView: View {
    let progress: BuildCatalogueProgress
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(text("build.catalogue.progress." + progress.phase.rawValue)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                if progress.total > 0 { Text("\(progress.step)/\(progress.total)").monospacedDigit().fixedSize() }
                MimicActivityClock(running: true) { now in
                    let seconds = max(0, Int(now.timeIntervalSince(progress.startedAt)))
                    Text(String(format: "%02d:%02d", seconds / 60, seconds % 60)).monospacedDigit().fixedSize()
                }
            }.mimicFont(.caption).foregroundStyle(.secondary)
            MimicProgressBar(value: progress.fraction, color: .accentColor, label: text("build.catalogue.progress.label"))
                .accessibilityValue(progress.total > 0 ? String(format: text("build.catalogue.progress.completed"), progress.completed, progress.total) : text("build.catalogue.progress." + progress.phase.rawValue))
        }.mimicHelp(text("build.catalogue.progress." + progress.phase.rawValue))
            .accessibilityIdentifier("build.catalogue.progress")
    }
}

/// Full divides the available content width equally; only its left column contains the progress bar.
struct BuildInlineStatus: View {
    @ObservedObject var builds: BuildCoordinator
    let record: BuildActivity
    var compact = false
    var full = false
    var chooseProduct: (() -> Void)?
    private var presented: BuildActivity { builds.presentation(record) }
    private var identity: String {
        [text(record.actionKey), record.parameters.scheme, record.selectedTestCount.map { String(format: text("build.workflow.methods"), $0) }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
    private var context: String {
        var fields = [record.project.commit.isEmpty ? nil : String(record.project.commit.prefix(7)), record.source.isEmpty ? nil : record.source].compactMap { $0 }
        if let position = presented.queuePosition { fields.append(String(format: text("build.workflow.queuePosition"), position)) }
        else if let count = presented.workflowPendingCount, count > 0 { fields.append(String(format: text("build.workflow.pending"), count)) }
        return fields.joined(separator: " · ")
    }
    private var caseCoverage: String? {
        guard let summary = record.verificationSummary else { return nil }
        return text(summary.caseCoverage == "unknown" ? "build.workflow.casesUnknown" : summary.caseCoverage == "incomplete" ? "build.workflow.casesIncomplete" : "build.workflow.casesComplete")
    }
    var body: some View {
        Group {
            if compact && full {
                HStack(alignment: .center, spacing: 12) {
                    progress.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    actions.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(alignment: .leading, spacing: 4) { progress; actions }
            }
        }.accessibilityElement(children: .contain)
    }
    private var progress: some View {
        VStack(alignment: .leading, spacing: compact ? 3 : 6) {
            Text(identity).mimicFont(.caption).lineLimit(compact ? 1 : nil).truncationMode(.middle).mimicHelp(identity)
            if !context.isEmpty { Text(context).mimicFont(.caption).foregroundStyle(.secondary).lineLimit(compact ? 1 : nil).truncationMode(.middle).mimicHelp(context).accessibilityIdentifier("build.workflow.context") }
            Text(record.errorCode.map { text("build.error." + $0) } ?? text(record.phase)).mimicFont(.caption).foregroundStyle(buildColor(record)).fixedSize(horizontal: false, vertical: true)
            if let diagnostic = record.runDiagnostic, !diagnostic.message.isEmpty {
                Text(text("build.diagnostic.source") + diagnostic.message).mimicFont(.caption).foregroundStyle(.secondary).lineLimit(compact ? 3 : nil).mimicHelp(diagnostic.message)
            }
            BuildProgressView(record: record)
            BuildXcodeRecoveryView(builds: builds, record: record)
        }
    }
    private var actions: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let caseCoverage, !record.status.isPending {
                Text(caseCoverage).mimicFont(.caption).foregroundStyle(.secondary).lineLimit(compact ? 1 : nil).mimicHelp(caseCoverage + " · " + buildDuration(record)).accessibilityIdentifier("build.workflow.caseCoverage")
            } else {
                MimicActivityClock(running: record.status.isPending) { _ in Text(buildDuration(record)).monospacedDigit() }.mimicFont(.caption)
            }
            if record.stage == .products, record.status.isPending, record.products?.count ?? 0 > 1 {
                Button(text("build.chooseProduct")) { chooseProduct?() }.buttonStyle(MimicAuxiliaryButtonStyle(height: 28, horizontalPadding: 8))
            }
            if record.canCancel {
                Button(text(buildStopLabel(record))) { builds.cancel(record.id) }.buttonStyle(MimicAuxiliaryButtonStyle(height: 28)).accessibilityIdentifier("build.cancel")
            } else {
                Button(text("build.output")) { builds.showResult(record.id) }.buttonStyle(MimicAuxiliaryButtonStyle(height: 28)).accessibilityIdentifier("build.error.open")
                if record.status != .unknown { Button(text("build.recovery.dismiss")) { builds.markResultViewed(record.id) }.buttonStyle(MimicAuxiliaryButtonStyle(height: 28)) }
            }
            Button(text("build.overlay.show")) { builds.showOverlay(record.id) }.buttonStyle(MimicAuxiliaryButtonStyle(height: 28))
        }
    }
}

struct BuildProgressView: View {
    private var theme = MimicTheme()
    let record: BuildActivity
    var body: some View {
        Group {
            if record.status == .unknown {
                Text(record.completedStages.map { $0 > 0 ? String(format: text("build.progress.confirmedStages"), $0) : text("build.progress.noStages") } ?? text("build.progress.noStages"))
                    .mimicFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            else if let value = record.progressFraction { MimicProgressBar(value: value, color: buildColor(record), label: text("build.progress")) }
            else if record.status.isPending && theme.retro { MimicProgressBar(value: nil, color: buildColor(record), label: text("build.progress.active")) }
            else if record.status.isPending { ProgressView().progressViewStyle(.linear).tint(.accentColor).frame(height: 6).accessibilityLabel(text("build.progress.active")) }
            else { MimicProgressBar(value: 0, color: buildColor(record), label: text("build.progress")) }
        }.accessibilityIdentifier("build.progress")
    }
}
