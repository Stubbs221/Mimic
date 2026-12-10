//
//  AgentMacroIntegration.swift
//  Mimic
//
//  Created by Василий Маслов on 17.11.2026.
import Foundation
import MimicCore

/// A native review uses the same revision, checkout and run identity as the requesting chat.
struct MacroAgentLaunchReview {
    let id: UUID
    let entry: MacroPreviewModel.Entry
    let source: ProjectContext
    let authorize: @MainActor () -> Bool
    let onDismiss: @MainActor () -> Void
}

extension MimicIntegration {
    // MARK: - Read-only macro catalogue

    func macroRead(_ request: MimicBridgeRequest) throws -> BridgeValue {
        let parameters = request.parameters
        try WorkflowContract.validate(parameters, method: request.method)
        guard let thread = request.threadID, !thread.isEmpty, let checkout = project(thread) else {
            return .object(["status": .string("blocked"), "code": .string("needsBinding")])
        }

        let catalogue = model.agentMacroCatalogue(for: checkout)
        var fields: [String: BridgeValue] = [
            "checkoutId": .string(checkout.path),
            "profileID": catalogue.map { .string($0.profileID) } ?? .null,
            "available": .bool(catalogue != nil),
            "catalogueRevision": .string(model.macroCatalogueMarker),
            "recoveryOnly": .bool(catalogue?.recoveryOnly == true),
            "historyAvailable": .bool(catalogue?.historyAvailable == true)
        ]
        if catalogue == nil { fields["reason"] = .string("pilotUnavailable") }

        if request.method == WorkflowContract.listMacros {
            let page = try paginate(catalogue?.macros ?? [], cursor: parameters["cursor"], limit: parameters["limit"], id: \.id)
            fields["items"] = .array(page.items.map { macroSummary($0, includeSteps: false) })
            fields["nextCursor"] = page.next.map(BridgeValue.string) ?? .null
        } else if let catalogue, let id = parameters["macroID"]?.string {
            guard var macro = catalogue.macros.first(where: { $0.id == id }) else {
                return .object(["status": .string("blocked"), "code": .string("macroNotFound")])
            }
            if let runID = parameters["runID"]?.string.flatMap(UUID.init(uuidString:)) {
                guard let run = model.agentMacroRun(runID, macroID: id, checkout: checkout) else {
                    return macroBlocked("macroRunNotFound")
                }
                macro.run = run
            }
            fields["macro"] = macroSummary(macro, includeSteps: true)
        } else {
            fields["macro"] = .null
        }
        return .object(fields)
    }

    /// Bind local evidence to one checkout and definition. No launch admission or approval is created.
    func previewAgentMacro(_ request: MimicBridgeRequest) async throws -> BridgeValue {
        try WorkflowContract.validate(request.parameters, method: request.method)
        func blocked(_ code: String) -> BridgeValue { .object(["status": .string("blocked"), "code": .string(code)]) }
        guard let thread = request.threadID, !thread.isEmpty, let checkout = project(thread) else { return blocked("needsBinding") }
        guard let catalogue = model.agentMacroCatalogue(for: checkout) else { return blocked("pilotUnavailable") }
        guard !catalogue.recoveryOnly, let profile = model.activeProfile else { return blocked("recoveryOnly") }
        guard let macro = catalogue.macros.first(where: { $0.id == request.parameters["macroID"]?.string }) else {
            return blocked("macroNotFound")
        }

        let local = await model.inspectMacroLaunch(source: checkout, snapshot: profile, steps: macro.steps)
        try Task.checkCancellation()
        guard project(thread) == checkout, model.activeProfile == profile,
              let current = model.agentMacroCatalogue(for: checkout), !current.recoveryOnly,
              current.macros.contains(where: { $0.id == macro.id && $0.revision == macro.revision && $0.steps == macro.steps })
        else { return blocked("previewContextChanged") }

        var blockers = local.blockers
        if model.admissionsClosed { blockers.append("admissionsClosed") }
        if model.branchSwitch.active?.source.path == checkout.path { blockers.append("branchSwitchInProgress") }
        if current.activeRunID != nil { blockers.append("checkoutBusy") }
        if !local.missingRebaseBases.isEmpty { blockers.append("missingRebaseBase") }

        let steps: [BridgeValue] = macro.steps.enumerated().map { index, node in
            var row = macroStep(node, index: index)
            row["requiresConfirmation"] = .bool(node.step == .push || profile.profile.macroActions.contains {
                $0.id == node.actionID && $0.isReviewedMacroCheck
            })
            if node.askAtLaunch, node.step == .jenkins { row["inputParameter"] = .string("testPlan") }
            if node.step == .rebase || node.step.usesReviewBase {
                let base = node.step == .rebase ? node.base : (node.settings ?? .init()).base
                if ProfileMacroTemplate.validRebaseBase(base) {
                    row[node.step == .rebase ? "rebaseBase" : "reviewBase"] = .string(base)
                    row["baseSHA"] = local.rebaseSHAs[base].map(BridgeValue.string) ?? .null
                    if local.missingRebaseBases.contains(base) { row["blocker"] = .string("missingRebaseBase") }
                }
            }
            return .object(row)
        }
        let readiness: String
        if !blockers.isEmpty { readiness = "blocked" }
        else if macro.steps.contains(where: \.askAtLaunch) { readiness = "needsInput" }
        else if !local.unchecked.isEmpty { readiness = "incomplete" }
        else { readiness = "noKnownBlockers" }
        return .object([
            "context": Self.context(checkout, profile: profile),
            "macroID": .string(macro.id), "title": .string(macro.title), "revision": .number(Double(macro.revision)),
            "nativeReviewRequired": .bool(needsNativeMacroReview(macro.steps)),
            "reviewBeforeLaunch": .bool(macro.steps.contains { node in
                node.askAtLaunch || node.step == .jenkins || profile.profile.macroActions.contains {
                    $0.id == node.actionID && $0.isReviewedMacroCheck
                }
            }),
            "readiness": .string(readiness), "steps": .array(steps),
            "blockers": .array(blockers.map { .object(["code": .string($0)]) }),
            "unchecked": .array(local.unchecked.map(BridgeValue.string))
        ])
    }

    // MARK: - Chat launch admission

    private struct MacroLaunchReceipt: Codable {
        let owner: String
        let macroID: String
        let revision: Int
        let context: BridgeValue
        var reviewDismissed: Bool? = nil

        func matches(_ other: Self) -> Bool {
            owner == other.owner && macroID == other.macroID && revision == other.revision && context == other.context
        }
    }

    /// Protected actions are submitted by the native review button, never by MCP parameters.
    private func needsNativeMacroReview(_ steps: [MacroPreviewModel.Node]) -> Bool {
        steps.contains { $0.askAtLaunch || [.bootstrap, .push, .jenkins, .profileAction, .agentReview].contains($0.step) }
    }

    func startAgentMacro(_ request: MimicBridgeRequest) async throws -> BridgeValue {
        let p = request.parameters
        try WorkflowContract.validate(p, method: WorkflowContract.startMacro)
        guard let thread = request.threadID, !thread.isEmpty, let checkout = project(thread) else {
            return macroBlocked("needsBinding")
        }
        guard let macroID = p["macroID"]?.string, let revision = p["revision"]?.integer,
              let id = p["requestID"]?.string.flatMap(UUID.init(uuidString:)), let context = p["context"] else {
            throw BuildError.arguments
        }
        let receipt = MacroLaunchReceipt(owner: thread, macroID: macroID, revision: revision, context: context)
        let directory = model.supportDirectory.appendingPathComponent("Agent/MacroLaunches", isDirectory: true)
        let file = directory.appendingPathComponent(id.uuidString + ".json")
        func observedReceipt() throws -> BridgeValue? {
            guard FileManager.default.fileExists(atPath: file.path) else { return nil }
            let saved = try JSONDecoder().decode(MacroLaunchReceipt.self, from: Data(contentsOf: file))
            guard saved.matches(receipt) else { return macroBlocked("requestConflict") }
            guard context["checkoutId"].string == checkout.path else { return macroBlocked("contextChanged") }
            if let run = model.agentMacroRun(id, macroID: macroID, checkout: checkout) {
                return macroLaunchResponse("observed", id: id, run: run)
            }
            if saved.reviewDismissed == true { return macroLaunchResponse("reviewDismissed", id: id) }
            return macroLaunchResponse(activeAgentMacroReviewID == id ? "reviewRequired" : "outcomeUnknown", id: id)
        }
        if let previous = try observedReceipt() { return previous }
        guard context == Self.context(checkout, profile: model.activeProfile) else { return macroBlocked("contextChanged") }

        let check = try await previewAgentMacro(.init(method: WorkflowContract.previewMacro,
                                                       parameters: ["macroID": .string(macroID)], threadID: thread))
        try Task.checkCancellation()
        if let previous = try observedReceipt() { return previous }
        if check["status"] == .string("blocked") { return check }
        guard check["context"] == context, project(thread) == checkout else { return macroBlocked("contextChanged") }
        guard check["revision"] == .number(Double(revision)) else { return macroBlocked("macroRevisionChanged") }
        if check["readiness"] == .string("blocked") { return macroBlocked("preflightBlocked", blockers: check["blockers"]) }
        guard !model.admissionsClosed, let preview = model.macroPilotPreview(for: checkout),
              !preview.state.recoveryOnly, let entry = preview.entry(macroID), entry.revision == revision else {
            return macroBlocked("macroUnavailable")
        }
        guard preview.state.run?.phase.active != true else { return macroBlocked("checkoutBusy") }
        guard !preview.hasAdmittedRun(id) else { return macroBlocked("requestConflict") }
        let requiresReview = needsNativeMacroReview(entry.nodes)
        if requiresReview, model.showAgentMacroReview == nil { return macroBlocked("nativeReviewUnavailable") }
        if requiresReview, activeAgentMacroReviewID != nil { return macroBlocked("nativeReviewBusy") }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(receipt).write(to: file, options: .atomic)
        if requiresReview {
            activeAgentMacroReviewID = id
            model.showAgentMacroReview?(preview, MacroAgentLaunchReview(id: id, entry: entry, source: checkout, authorize: { [weak self, weak preview] in
                guard let self, let preview, self.activeAgentMacroReviewID == id,
                      self.project(thread) == checkout, Self.context(checkout, profile: self.model.activeProfile) == context,
                      !self.model.admissionsClosed, !preview.state.recoveryOnly,
                      preview.entry(macroID)?.revision == revision else { return false }
                return true
            }, onDismiss: { [weak self, weak preview] in
                guard self?.activeAgentMacroReviewID == id else { return }
                self?.activeAgentMacroReviewID = nil
                guard preview?.hasAdmittedRun(id) == false else { return }
                var dismissed = receipt
                dismissed.reviewDismissed = true
                try? JSONEncoder().encode(dismissed).write(to: file, options: .atomic)
            }))
            return macroLaunchResponse("reviewRequired", id: id)
        }
        preview.apply(.init(operation: .launch, macroID: macroID, revision: UInt64(revision), runID: id), source: checkout)
        guard preview.state.run?.id == id else { return macroBlocked("launchRejected") }
        return macroLaunchResponse("started", id: id, run: model.agentMacroRun(id, macroID: macroID, checkout: checkout))
    }

    private func macroBlocked(_ code: String, blockers: BridgeValue? = nil) -> BridgeValue {
        var fields: [String: BridgeValue] = ["status": .string("blocked"), "code": .string(code)]
        if let blockers { fields["blockers"] = blockers }
        return .object(fields)
    }

    private func macroLaunchResponse(_ status: String, id: UUID, run: MacroPreviewModel.HistoryItem? = nil) -> BridgeValue {
        .object(["status": .string(status), "runID": .string(id.uuidString),
                 "run": run.map { macroRunSummary($0, includeSteps: true) } ?? .null])
    }

    /// Project an allowlisted summary. Inputs, Git handoffs and private run evidence stay in the UI.
    private func macroSummary(_ macro: MacroPreviewModel.AgentCatalogue.Macro, includeSteps: Bool) -> BridgeValue {
        var result: [String: BridgeValue] = [
            "macroID": .string(macro.id), "title": .string(macro.title), "revision": .number(Double(macro.revision)),
            "stepCount": .number(Double(macro.steps.count)),
            "run": macro.run.map { macroRunSummary($0, includeSteps: includeSteps) } ?? .null
        ]
        if includeSteps {
            result["steps"] = .array(macro.steps.enumerated().map { index, step in
                .object(macroStep(step, index: index))
            })
        }
        return .object(result)
    }

    private func macroStep(_ node: MacroPreviewModel.Node, index: Int) -> [String: BridgeValue] {
        ["index": .number(Double(index + 1)), "kind": .string(node.step.rawValue), "title": .string(node.title),
         "requiresInput": .bool(node.askAtLaunch)]
    }

    private func macroRunSummary(_ run: MacroPreviewModel.HistoryItem, includeSteps: Bool) -> BridgeValue {
        var result: [String: BridgeValue] = [
            "runID": .string(run.id.uuidString), "phase": .string(run.phase.rawValue), "isActive": .bool(run.phase.active),
            "startedAt": run.startedAt.map(BridgeValue.number) ?? .null,
            "revision": run.revision.map { .number(Double($0)) } ?? .null,
            "completedSteps": .number(Double(run.completedStages)), "totalSteps": .number(Double(run.totalStages)),
            "currentStepKind": run.phase.active ? run.step.map { .string($0.rawValue) } ?? .null : .null
        ]
        if includeSteps {
            result["steps"] = run.steps.map { steps in
                .array(steps.enumerated().map { index, step in
                    .object(["index": .number(Double(index + 1)), "kind": .string(step.step.rawValue),
                             "title": .string(step.actionTitle ?? step.step.title), "status": .string(step.status.rawValue)])
                })
            } ?? .null
        }
        return .object(result)
    }
}
