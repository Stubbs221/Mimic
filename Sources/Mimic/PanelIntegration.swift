// Created by Василий Маслов on 06.10.2026.
import AppKit
import SwiftUI
import UserNotifications
import MimicCore

extension MimicIntegration {
    /// Private UI operations do not expose drafts or terminal traffic to model-visible results.
    func panelRequest(_ request: MimicBridgeRequest) async throws -> BridgeValue {
        guard let threadID = request.threadID else { throw failure("context") }
        if request.method == PanelBridge.refreshAIUsageTool {
            guard Set(request.parameters.keys) == ["providers", "manual"],
                  case let .bool(manual) = request.parameters["manual"],
                  let ids = request.parameters["providers"]?.array, !ids.isEmpty, ids.count <= AIProvider.allCases.count,
                  self.layoutStore.load(OpenCodeMimic.panelSurface(threadID: threadID)).blocks.contains(.ai) else {
                throw failure("arguments")
            }
            let providers = ids.compactMap { $0.string.flatMap(AIProvider.init(rawValue:)) }
            guard Set(providers).count == ids.count else { throw failure("arguments") }
            if manual { self.model.aiUsage.refreshUsage(providers: providers) }
            else { for provider in providers { self.model.aiUsage.refreshIfNeeded(provider) } }
            return .object(["accepted": .bool(true)])
        }
        if request.method == "panel_macro_preview" {
            let keys = Set(request.parameters.keys)
            guard !threadID.hasPrefix(OpenCodeMimic.threadPrefix),
                  keys == ["command"] || keys == ["command", "profileID", "checkout", "branch"],
                  let value = request.parameters["command"]?.object else {
                throw failure("arguments")
            }
            let source = self.project(threadID)
            let preview: MacroPreviewModel
            if keys == ["command"] {
                guard model.macroPilotPreview(for: source) == nil, let demo = model.macroPreview else { throw failure("context") }
                preview = demo
            } else {
                guard let source, source.path == request.parameters["checkout"]?.string,
                      source.branch == request.parameters["branch"]?.string,
                      let pilot = model.macroPilotPreview(for: source),
                      pilot.pilotProfileID == request.parameters["profileID"]?.string else { throw failure("context") }
                preview = pilot
            }
            let bytes = try JSONEncoder().encode(BridgeValue.object(value))
            guard bytes.count <= 8192 else { throw failure("arguments") }
            let command = try JSONDecoder().decode(MacroPreviewModel.Command.self, from: bytes)
            // Earlier panels describe these controls as simulations, even when the native catalogue is live.
            if preview.state.live, [.launch, .confirmPush, .resume].contains(command.operation), command.live != true {
                var snapshot = preview.state
                snapshot.message = "Переподключите Mimic в Codex, чтобы открыть обзор реального запуска."
                return try snapshot.panelPayload()
            }
            if [.launch, .alwaysOn].contains(command.operation), command.macroID == MacroPreviewModel.profileMacroID,
               preview.state.profileBootstrap, source == nil { throw failure("context") }
            preview.apply(command, source: source)
            return try preview.state.panelPayload()
        }
        if ["panel_prepare_ci_request", "panel_ci_delivery", "panel_ci_delivery_result", "panel_ci_control"].contains(request.method) { return try await panelCIRequest(request) }
        if request.method == "panel_profile_control" {
            guard Set(request.parameters.keys) == Set(["actionID", "parameters", "context", "requestID"]),
                  model.activeProfile?.profile.panel(forAction: request.parameters["actionID"]?.string ?? "") != nil else { throw failure("arguments") }
            return try await local(request.parameters, threadID: threadID)
        }
        if PanelBridge.buildTools.contains(request.method) { return try await panelBuildRequest(request) }
        let p = request.parameters
        let keys: [String: Set<String>] = [
            "panel_set_appearance": ["appearance", "expectedRevision"],
            "panel_run_tool": ["actionID", "parameters", "context", "requestID"],
            "panel_save_tools_preferences": ["favorites", "expectedRevision"],
            "panel_get_tool_configuration": ["actionID", "parameters", "context"],
            "panel_get_ci_details": ["identity", "refresh"],
            "panel_get_ci_feed": ["limit", "operation"],
            "panel_get_workspace": [], "panel_save_workspace": ["workspace"], "panel_save_layout": ["layout", "expectedRevision"],
            "panel_setup": ["operation"], "panel_branches": ["origin"], "panel_switch_branch": ["branch", "context", "requestID"],
            "panel_preview_generator": ["actionID", "parameters", "context", "requestID"], "panel_generate": ["actionID", "parameters", "context", "requestID"], "panel_get_preview": ["taskID"],
            "panel_terminal_open": ["taskID", "publicKey"], "panel_terminal_poll": ["channelID"], "panel_terminal_send": ["channelID", "packet"], "panel_terminal_close": ["channelID"], "panel_secret_input": ["taskID"], "panel_bootstrap_control": ["taskID", "operation"], "panel_repeat_bootstrap": ["taskID", "context", "requestID"], "panel_cleanup_control": ["taskID", "operation"]]
        guard let allowed = keys[request.method], Set(p.keys) == allowed || request.method == "panel_branches" && p.isEmpty else { throw failure("arguments") }
        switch request.method {
        case "panel_set_appearance":
            guard let raw = p["appearance"]?.string, let appearance = CodexPanelAppearance(rawValue: raw),
                  let revision = p["expectedRevision"]?.integer, revision >= 0 else { throw failure("arguments") }
            guard let native = PanelAppearance(rawValue: appearance.rawValue), NativeRetro.missingFonts(native).isEmpty else { throw failure("appearanceFontsMissing") }
            do { return .object(["codexAppearance": try BridgeValue.encode(model.codexAppearance.select(appearance, expectedRevision: revision))]) }
            catch CodexAppearanceError.conflict { throw failure("appearanceConflict") }
            catch { throw failure("appearanceSave") }
        case "panel_run_tool": return try await local(p, threadID: threadID, preventToolRepeat: true)
        case "panel_save_tools_preferences":
            guard let revision = p["expectedRevision"]?.integer, let favorites = p["favorites"]?.array else { throw failure("arguments") }
            let tools = try favorites.map { item -> ProjectTool in
                guard let raw = item.string, let tool = ProjectTool(rawValue: raw) else { throw failure("arguments") }; return tool
            }
            guard (try? ToolsPreferences(favorites: tools).validate()) != nil else { throw failure("arguments") }
            do { return try BridgeValue.encode(model.toolsPreferences.save(tools, expectedRevision: revision)) }
            catch PanelLayoutError.conflict { throw failure("toolsConflict") }
        case "panel_get_tool_configuration":
            let current = try expected(p["context"] ?? .null, threadID: threadID)
            guard let snapshot = model.activeProfile, let id = p["actionID"]?.string,
                  let action = snapshot.profile.actions.first(where: { $0.id == id && $0.allowsMCP && $0.remote == nil }),
                  snapshot.profile.interface?.bindings.contains(where: { $0.actionID == id && ProjectTool.allCases.flatMap(\.roles).contains($0.role) }) == true,
                  let values = p["parameters"]?.object, values.values.allSatisfy({ $0.string != nil }),
                  Set(values.keys).isSubset(of: Set(action.parameters.map(\.id))) else { throw failure("arguments") }
            let execution = ProfileExecution(snapshot: snapshot, actionID: id, parameters: values.mapValues { $0.string! }, preview: action.presentation == .generator)
            var missing = execution.missingTools(project: current)
            for path in snapshot.profile.requiredFiles + action.requiredFiles {
                if (try? ProfileValidation.checkoutPath(path, root: current.path)).map({ FileManager.default.fileExists(atPath: $0) }) != true { missing.append(path) }
            }
            let commands = try? execution.commands(project: current)
            let tool = ProjectTool.allCases.first { $0.roles.contains(execution.binding!.role) }!
            return .object(["effectsKey": .string(tool.effectsKey(execution: execution)), "missing": try BridgeValue.encode(missing), "command": commands.map { .string($0.map(\.display).joined(separator: "\n")) } ?? .null])
        case "panel_get_ci_details": return try self.panelCIDetails(threadID: threadID, parameters: p)
        case "panel_get_ci_feed": return try self.panelCIFeed(threadID: threadID, parameters: p)
        case "panel_get_workspace": return try BridgeValue.encode(workspaceStore.load(threadID))
        case "panel_save_workspace":
            var workspace = try JSONDecoder().decode(PanelWorkspace.self, from: JSONEncoder().encode(p["workspace"]!))
            let saved = workspaceStore.load(threadID)
            workspace.checkout = saved.checkout
            workspace.openCodeDirectory = saved.openCodeDirectory
            // Only named non-secret profile fields and build form fields may be persisted.
            let permitted = Dictionary(uniqueKeysWithValues: (model.activeProfile?.profile.actions ?? []).map { ($0.id, Set($0.parameters.map(\.id))) })
            for (action, fields) in workspace.drafts {
                let allowed = action == "builds" ? Set(["backend", "scheme", "configuration", "destinationID", "workspaceTab", "testPlan", "testIdentifiers", "simulatorConfirmed"]) : permitted[action] ?? []
                guard Set(fields.keys).isSubset(of: allowed), fields.values.allSatisfy({ DiagnosticText.clean($0) == $0 }) else { throw failure("arguments") }
            }
            try workspaceStore.save(workspace, for: threadID); return .object(["saved": .bool(true)])
        case "panel_save_layout":
            guard let revision = p["expectedRevision"]?.integer else { throw failure("arguments") }
            let layout = try JSONDecoder().decode(PanelLayout.self, from: JSONEncoder().encode(p["layout"]!))
            let surface = OpenCodeMimic.panelSurface(threadID: threadID)
            if layout.blocks.contains(.macros), !layoutStore.load(surface).blocks.contains(.macros),
               model.macroPilotPreview(for: project(threadID)) == nil { throw failure("context") }
            do { return try BridgeValue.encode(layoutStore.save(layout, for: surface, expectedRevision: revision)) }
            catch PanelLayoutError.conflict { throw failure("layoutConflict") }
        case "panel_setup":
            guard let operation = p["operation"]?.string else { throw failure("arguments") }
            if operation == "notifications" {
                let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                defaults.set(granted, forKey: "setupNotifications")
                return .object(["done": .bool(granted)])
            }
            if ["credentials", "ciGitLab", "ciJenkins"].contains(operation) {
                guard let project = project(threadID), !model.admissionsClosed else { throw failure("context") }
                let service = operation == "ciGitLab" ? "gitlab" : operation == "ciJenkins" ? "jenkins" : nil
                try panelCredentials(project: project, service: service)
                return .object(["done": .bool(true)])
            }
            try await model.panelSetup(operation, project: project(threadID)); return .object(["done": .bool(true)])
        case "panel_repeat_bootstrap":
            guard let id = p["taskID"]?.string.flatMap(UUID.init(uuidString:)), let current = project(threadID),
                  let source = model.records.first(where: { $0.id == id && $0.project.path == current.path }),
                  let execution = self.bootstrapRepeatExecution(for: source) else { throw failure("notFound") }
            // Reuse the ordinary request ledger with the selected history record's captured options.
            return try await local(["actionID": .string(execution.actionID), "parameters": .object(execution.parameters.mapValues(BridgeValue.string)),
                                    "context": p["context"] ?? .null, "requestID": p["requestID"] ?? .null],
                                   threadID: threadID, repeatedBootstrap: source)
        case "panel_bootstrap_control", "panel_cleanup_control":
            guard let id = p["taskID"]?.string.flatMap(UUID.init(uuidString:)), let current = project(threadID),
                  let record = model.records.first(where: { $0.id == id && $0.project.path == current.path }),
                  request.method == "panel_bootstrap_control" ? record.action == .bootstrap : record.cleanupTool != nil,
                  record.status == .queued, model.launchState == .blockedByXcode(id) else { throw failure("notFound") }
            switch p["operation"]?.string {
            case "retry": model.retryBootstrap(id: id)
            case "activateXcode": model.activateBlockingXcode()
            default: throw failure("arguments")
            }
            return .object(["accepted": .bool(true)])
        case "panel_branches":
            guard let current = project(threadID) else { throw failure("context") }
            guard case let .bool(origin) = p["origin"] ?? .bool(false) else { throw failure("arguments") }
            let branches = try await model.panelBranches(current, origin: origin)
            return .object(["branches": .array(branches.map { .string($0.id) }),
                            "branchChoices": .array(branches.map { .object(["id": .string($0.id), "name": .string($0.name), "isRemote": .bool($0.isRemote)]) })])
        case "panel_switch_branch":
            guard let branch = p["branch"]?.string, !branch.isEmpty, branch.utf8.count <= 1024 else { throw failure("arguments") }
            guard let id = p["requestID"]?.string.flatMap(UUID.init(uuidString:)) else { throw failure("arguments") }
            // A lost reply can be retried after checkout has changed the current context.
            if let old = try? model.branchSwitch.operation(id) {
                guard old.sourceThreadID == threadID, old.selectionID == branch,
                      project(threadID)?.path == old.source.path,
                      p["context"]?["checkoutId"].string == old.source.path,
                      p["context"]?["branch"].string == old.source.branch,
                      p["context"]?["sha"].string == old.source.commit else { throw failure("context") }
                return Self.branchMetadata(old)
            }
            let current = try expected(p["context"] ?? .null, threadID: threadID)
            if branch == current.branch { return .object(["unchanged": .bool(true)]) }
            if !model.builds.queueHistoryReady {
                try await model.builds.recoverQueueHistory()
                try Task.checkCancellation()
                guard try expected(p["context"] ?? .null, threadID: threadID) == current else { throw failure("context") }
            }
            let op = try model.startBranchSwitch(branch, project: current, requestID: id, threadID: threadID)
            return Self.branchMetadata(op)
        case "panel_preview_generator", "panel_generate":
            guard let actionID = p["actionID"]?.string, model.activeProfile?.profile.actions.contains(where: { $0.id == actionID && $0.presentation == .generator && $0.allowsMCP }) == true else { throw failure("arguments") }
            return try await local(p, threadID: threadID, preview: request.method == "panel_preview_generator", allowGenerator: true, preventToolRepeat: true)
        case "panel_get_preview":
            guard let id = p["taskID"]?.string.flatMap(UUID.init(uuidString:)), let record = model.records.first(where: { $0.id == id && $0.project.path == project(threadID)?.path }),
                  let execution = record.profileExecution, execution.preview else { throw failure("notFound") }
            guard record.status == .succeeded, let reviewed = model.profilePreviews[ProfilePreview.cacheKey(project: record.project, execution: execution)], reviewed.execution == execution else { return .object(["status": .string(record.status.rawValue)]) }
            return .object(["status": .string("succeeded"), "plan": try BridgeValue.encode(reviewed.plan)])
        default: return try await terminalRequest(request, threadID: threadID)
        }
    }

    /// The panel receives only display states and keeps the credential entry in macOS.
    func ciConnectionPresentation(gitlab: GitLabConnection?) -> BridgeValue {
        func status(_ id: UUID?, in session: CICredentialSession) -> BridgeValue {
            guard let id else { return .object(["configured": .bool(false)]) }
            return .object(["configured": .bool(true),
                            "error": session.failures[id].map { .string(text($0.localizationKey)) } ?? .null])
        }
        return .object(["gitlab": status(gitlab?.id, in: model.ciSettings.credentialSession),
                        "jenkins": status(model.jenkinsSettings.connection?.id, in: model.jenkinsSettings.credentialSession)])
    }

    /// Credentials enter Keychain directly from secure native fields.
    private func panelCredentials(project: ProjectContext, service: String?) throws {
        if credentialsWindow?.isVisible == true {
            guard credentialCheckout == project.path else { throw failure("busy") }
            credentialsWindow?.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        guard credentialSettings?.checking != true else { throw failure("busy") }
        let settings = CISettingsModel(store: DefaultsCIConfigurationStore(defaults: defaults), credentialSession: model.ciSettings.credentialSession)
        self.credentialSettings = settings
        self.credentialCheckout = project.path
        settings.selectCheckout(project.path)
        settings.onConnectionChange = model.ciSettings.onConnectionChange
        settings.address = model.activeProfile?.profile.services?.gitLabURL ?? settings.address
        settings.projectPath = model.activeProfile?.profile.services?.gitLabProject ?? settings.projectPath
        let content = ScrollViewReader { scroll in
            ScrollView {
                CIConnectionSettings(gitlab: settings, jenkins: self.model.jenkinsSettings, hasCheckout: true)
                    .padding(MimicMetrics.documentInset)
            }.onAppear { if let service { scroll.scrollTo(service, anchor: .top) } }
        }.frame(width: 408, height: 600)
            .mimicFont(.body).buttonStyle(MimicAuxiliaryButtonStyle()).mimicWindowChrome()
            .modifier(MimicAppearanceRoot(store: model.appearance))
        let window = NSWindow(contentViewController: NSHostingController(rootView: content))
        window.title = text("panel.credentials.title"); window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false; window.center(); window.makeKeyAndOrderFront(nil); NSApp.activate()
        credentialsWindow = window
    }
}
