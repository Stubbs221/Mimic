//
//  PanelNoticeSources.swift
//  Mimic
//
//  Created by Василий Маслов on 15.11.2026.
//
import AppKit
import Combine
import MimicCore

extension TaskCoordinator {
    // MARK: - Conditions and operation transitions

    func observePanelNotices() {
        let openedAt = Date()
        observeNotice($message.removeDuplicates()) { model, value in model.updateGeneralNotice(value) }
        observeNotice($branchError) { model, value in
            model.panelCondition("branch", "panel.notice.branch", value, project: model.project)
        }
        observeNotice(builds.$message) { model, value in
            model.panelCondition("build.connection", "panel.notice.buildConnection", value, project: model.project)
        }
        observeNotice(builds.xcode.$message) { model, value in
            model.panelCondition("xcode.connection", "panel.notice.xcodeConnection", value, project: model.builds.xcode.project ?? model.project)
        }
        observeNotice(toolsPreferences.$message) { model, value in
            model.panelCondition("tools.preferences", "panel.notice.toolsSettings", value)
        }
        observeNotice($quickBootstrapActivity) { model, activity in
            model.panelCondition("bootstrap.admission", "panel.notice.bootstrapPreparation", activity?.error ?? "",
                                 project: activity?.request.project ?? model.project)
        }
        observeNotice($launchState.removeDuplicates()) { model, state in
            let owner = model.panelNotices.entries.first(where: { $0.key == "bootstrap.xcode" })?.project
            if case let .blockedByXcode(id) = state, let record = model.records.first(where: { $0.id == id }) {
                if let owner, owner.path != record.project.path {
                    model.panelCondition("bootstrap.xcode", "panel.notice.bootstrapXcode", "", project: owner)
                }
                model.panelCondition("bootstrap.xcode", "panel.notice.bootstrapXcode", id.uuidString,
                                     project: record.project, blocking: true, evidence: .task(id))
            } else if let owner {
                model.panelCondition("bootstrap.xcode", "panel.notice.bootstrapXcode", "", project: owner)
            }
        }
        observeNotice($updater.map { updater in
            updater?.$state.removeDuplicates().eraseToAnyPublisher() ?? Just(MimicUpdater.State.unavailable).eraseToAnyPublisher()
        }.switchToLatest()) { model, state in
            model.panelCondition("update", "panel.notice.update", state == .failed ? "failed" : "", severity: .error)
        }

        observeNotice(ciMonitor.$desktopState.map { [weak self] state in
            guard let selected = state ?? self?.ciFallback else {
                return Empty<(String?, [CIError?]), Never>().eraseToAnyPublisher()
            }
            return Publishers.CombineLatest3(selected.$error, selected.$searchError, selected.$detailError)
                .map { [weak selected] feed, search, detail in
                    selected.map { ($0.context?.checkout, [feed, search, detail]) }
                }
                .compactMap { $0 }.eraseToAnyPublisher()
        }.switchToLatest()) { model, sample in
            let (checkout, errors) = sample
            guard let project = model.projects.first(where: { $0.path == checkout }) ?? model.project else { return }
            for (index, error) in errors.enumerated() {
                let key = "ci." + String(index)
                let blocking = error == .credential || error == .authentication || error == .invalidConfiguration
                let message = index == 0 && blocking ? "panel.notice.ciAccess" : ["panel.notice.ciFeed", "panel.notice.ciSearch", "panel.notice.ciDetails"][index]
                model.panelCondition(key, message, error?.localizationKey ?? "", project: project,
                                     blocking: index == 0 && blocking, evidence: error.map { .summary(text($0.localizationKey)) })
            }
        }

        observeNoticeTransitions($records, status: { $0.status.rawValue }) { record in
            guard record.status == .failed || record.status == .interrupted else { return nil }
            let message: String
            switch record.action {
            case .bootstrap: message = "panel.notice.bootstrap"
            case .simulatorBoot, .simulatorShutdown: message = "panel.notice.simulatorOperation"
            default: message = "panel.notice.tool"
            }
            return .init("task", project: record.project, messageKey: message, evidence: .task(record.id))
        }
        observeNoticeTransitions(builds.$records, status: { $0.status.rawValue }) { record in
            guard [.failed, .interrupted, .unknown].contains(record.status) else { return nil }
            let message = record.status == .unknown ? "panel.notice.buildTracking" :
                (record.parameters.operation == .test ? "panel.notice.tests" : "panel.notice.build")
            return .init("build", project: record.project, messageKey: message, evidence: .build(record.id))
        }
        observeNoticeTransitions(simulatorScreen.$localRecords, status: { $0.status.rawValue }) { record in
            guard [.failed, .interrupted, .unknown].contains(record.status) else { return nil }
            return .init("simulator.activity", project: record.project, messageKey: "panel.notice.simulatorOperation",
                         evidence: record.errorCode.map { .summary($0) })
        }
        observeNoticeTransitions(profileRemote.$runs, status: { $0.status }) { run in
            Self.remoteNotice(status: run.status, project: run.checkout)
        }
        observeNoticeTransitions(remoteTests.$runs, status: { $0.status }) { run in
            Self.remoteNotice(status: run.status, project: run.checkout)
        }
        let pipelineUpdates = ciMonitor.$desktopState.map { [weak self] state -> AnyPublisher<[PanelNoticePipeline], Never> in
            guard let state = state ?? self?.ciFallback else { return Just([]).eraseToAnyPublisher() }
            return state.$pipelines.map { [weak self, weak state] pipelines in
                guard let self, let context = state?.context,
                      let project = self.projects.first(where: { $0.path == context.checkout }) else { return [] }
                let linked = Set(self.profileRemote.runs.filter { $0.checkout.path == project.path }.compactMap(\.pipelineID))
                    .union(self.remoteTests.runs.filter { $0.checkout.path == project.path }.compactMap(\.pipelineID))
                return pipelines.filter { ($0.ref == context.branch || $0.sha == context.commit) && !linked.contains($0.id) }
                    .map { PanelNoticePipeline(project: project, connection: context.connection.id, pipeline: $0) }
            }.eraseToAnyPublisher()
        }.switchToLatest()
        observeNoticeTransitions(pipelineUpdates, status: { $0.pipeline.status }) { item in
            guard item.pipeline.status == "failed", (item.pipeline.createdAt ?? .distantPast) >= openedAt else { return nil }
            return .init("ci.pipeline", project: item.project, messageKey: "panel.notice.ciRun",
                         evidence: .summary("GitLab pipeline #\(item.pipeline.id), SHA: \(item.pipeline.sha)"))
        }
        observeNotice(ciLaunch.$message) { model, value in
            model.panelCondition("ci.launch", "panel.notice.ciLaunch", value ?? "", project: model.project)
        }
        observeNotice($generationError.removeDuplicates()) { model, value in
            let isLocalValidation = value == text("profile.action.required")
            model.panelCondition("tools.generator", "panel.notice.profileAction", isLocalValidation ? value : "", project: model.project)
        }
    }

    func panelCondition(_ key: String, _ message: String, _ signature: String, project: ProjectContext? = nil,
                        severity: PanelNotice.Severity = .warning, blocking: Bool = false, evidence: PanelNotice.Evidence? = nil) {
        panelNotices.setCondition(.init(key, project: project, severity: severity, messageKey: message,
                                      blocking: blocking, evidence: evidence),
                                  signature: signature.isEmpty ? nil : signature)
    }

    private func updateGeneralNotice(_ value: String) {
        guard !value.isEmpty else { return }
        let categories = [
            ("history.error", "panel.notice.history"), ("log.error", "panel.notice.log"),
            ("profile.import.error", "panel.notice.profile"), ("profile.action.required", "panel.notice.profileAction"),
            ("xcode.invalid", "panel.notice.xcode"), ("project.invalid", "panel.notice.project"),
            ("queue.full", "panel.notice.queue"), ("tools.missing", "panel.notice.toolsMissing"),
            ("build.resources.recoveryFailed", "panel.notice.build"), ("update.quit.deferred", "panel.notice.updateDeferred"),
            ("simulators.changed", "panel.notice.simulatorOperation"), ("terminal.input.rejected", "panel.notice.terminal")
        ]
        let category = categories.first { value.hasPrefix(text($0.0)) }
        let global = ["history.error", "log.error", "profile.import.error", "update.quit.deferred"]
        let project = category.map { global.contains($0.0) } == true ? nil : self.project
        panelNotices.insert(.init("general", project: project, severity: .warning,
                                  messageKey: category?.1 ?? "panel.notice.operation",
                                  evidence: category.map { .summary(text($0.1)) }))
    }

    private static func remoteNotice(status: String, project: ProjectContext) -> PanelNotice? {
        guard ["failed", "submissionFailed", "unknown", "unlinked"].contains(status) else { return nil }
        return .init("ci.run", project: project, messageKey: status == "unknown" ? "panel.notice.ciTracking" : "panel.notice.ciRun",
                     evidence: .summary("CI: " + status))
    }

    private func observeNotice<P: Publisher>(_ publisher: P, receive: @escaping (TaskCoordinator, P.Output) -> Void) where P.Failure == Never {
        publisher.sink { [weak self] value in
            guard let self else { return }
            receive(self, value)
        }.store(in: &panelNoticeSubscriptions)
    }

    /// Seed from restored history, then emit only when an observed activity first enters a failure state.
    private func observeNoticeTransitions<P: Publisher, Item: Identifiable>(_ publisher: P, status: @escaping (Item) -> String,
                                                                             notice: @escaping (Item) -> PanelNotice?)
        where P.Output == [Item], P.Failure == Never {
        var previous: [Item.ID: String]?
        var unresolved: [Item.ID: UUID] = [:]
        observeNotice(publisher) { model, values in
            let current = values.reduce(into: [Item.ID: String]()) { $0[$1.id] = status($1) }
            if let previous {
                for value in values where previous[value.id] != current[value.id] {
                    if let event = notice(value) {
                        guard unresolved[value.id] == nil else { continue }
                        unresolved[value.id] = event.id
                        model.panelNotices.insert(event)
                    } else if let id = unresolved.removeValue(forKey: value.id) {
                        model.panelNotices.resolve(id)
                    }
                }
            }
            // A checkout change or bounded history page may temporarily omit an unresolved run.
            previous = current
        }
    }

    // MARK: - Manual agent handoff

    func openPanelNoticeDraft(_ notice: PanelNotice) {
        guard let evidence = notice.evidence else { return }
        let summary = text(notice.messageKey)
        let fragment: String
        switch evidence {
        case let .summary(value):
            fragment = value
        case let .task(id):
            if let record = records.first(where: { $0.id == id && $0.project == notice.project }),
               !record.metadataOnly, record.hasPrivateInput != true {
                let snapshot = diagnosticSnapshot(for: record)
                fragment = [snapshot.error, snapshot.text].filter { !$0.isEmpty }.joined(separator: "\n")
            } else { fragment = "" }
        case let .build(id):
            if let record = builds.records.first(where: { $0.id == id && $0.project == notice.project }), record.hasPrivateInput != true {
                fragment = [record.errorCode ?? "", String(decoding: builds.output(id), as: UTF8.self)].joined(separator: "\n")
            } else { fragment = "" }
        }
        let draft = PanelNoticeDraft(summary: summary, project: notice.project, fragment: fragment)
        let provider = aiSettings.settings.provider
        let workspace = NSWorkspace.shared
        let result = draft.open(provider: provider, openURL: workspace.open) { value in
            NSPasteboard.general.clearContents()
            return NSPasteboard.general.setString(value, forType: .string)
        } openApplication: { bundleID in
            guard let app = workspace.urlForApplication(withBundleIdentifier: bundleID) else { return false }
            workspace.openApplication(at: app, configuration: .init()) { [weak self] _, error in
                guard error != nil else { return }
                Task { @MainActor [weak self] in
                    self?.panelNotices.insert(.init("agent", project: notice.project, severity: .warning, messageKey: "panel.notice.agentUnavailable"))
                }
            }
            return true
        }
        if result != .opened {
            panelNotices.insert(.init("agent", project: notice.project, severity: .warning,
                                      messageKey: result == .copied ? "panel.notice.agentUnavailable" : "panel.notice.copyFailed"))
        }
    }
}

private struct PanelNoticePipeline: Identifiable {
    let project: ProjectContext
    let connection: UUID
    let pipeline: CIPipeline
    var id: String { "\(project.path):\(connection):\(pipeline.id)" }
}

struct PanelNoticeDraft {
    enum HandoffResult { case opened, copied, unavailable }
    let summary: String
    let project: ProjectContext?
    let fragment: String

    var prompt: String {
        var lines = [text("panel.notice.draftInstruction"), DiagnosticText.clean(summary)]
        if let project {
            lines.append("Checkout: " + DiagnosticText.clean(project.path))
            lines.append("Branch: " + DiagnosticText.clean(project.branch))
            lines.append("SHA: " + DiagnosticText.clean(project.commit))
        }
        let evidence = DiagnosticText.bounded(fragment, limit: 2500).text
        if !evidence.isEmpty {
            lines += ["<diagnostic-data>", evidence.replacingOccurrences(of: "<", with: "&lt;"), "</diagnostic-data>"]
        }
        return lines.joined(separator: "\n")
    }

    var codexURL: URL? {
        guard let project, project.path.hasPrefix("/") else { return nil }
        var url = URLComponents()
        url.scheme = "codex"; url.host = "new"
        url.queryItems = [.init(name: "path", value: project.path), .init(name: "mode", value: "codex"), .init(name: "prompt", value: prompt)]
        return url.url
    }

    /// The only handoff operations are opening an editor and copying a reviewed-size draft.
    func open(provider: AIProvider, openURL: (URL) -> Bool, copy: (String) -> Bool,
              openApplication: (String) -> Bool) -> HandoffResult {
        if provider == .codex, let codexURL, openURL(codexURL) { return .opened }
        guard copy(prompt) else { return .unavailable }
        let bundleID = switch provider {
        case .codex: "com.openai.codex"
        case .claude: "com.anthropic.claudefordesktop"
        case .glm: "ai.opencode.desktop"
        }
        return openApplication(bundleID) ? .opened : .copied
    }
}
