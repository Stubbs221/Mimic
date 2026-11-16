// Created by Василий Маслов on 09.10.2026.
import Foundation
import MimicCore

extension MimicIntegration {
    /// App-only actions never become model-visible tools. Every await rechecks the chat's exact context.
    func panelBuildRequest(_ request: MimicBridgeRequest) async throws -> BridgeValue {
        let p = request.parameters
        guard Set(p.keys) == ["context", "operation", "parameters", "requestID", "activityID", "productID"], let operation = p["operation"]?.string else { throw BuildError.arguments }
        let context = p["context"] ?? .null
        let project = try expected(context, threadID: request.threadID)
        if ["checkUnknown", "releaseUnknown"].contains(operation) {
            guard let id = p["activityID"]?.string.flatMap(UUID.init(uuidString:)), let record = model.builds.activity(id),
                  record.project == project, record.status == .unknown, record.parameters.backend == .xcodeMCP,
                  record.queueReleased != true else { throw BuildError.context }
            if operation == "checkUnknown" {
                _ = try await model.builds.checkUnknown(id)
                _ = try expected(context, threadID: request.threadID)
            } else {
                guard p["parameters"]?["confirmed"] == .bool(true), record.xcodeRecovery?.state == .unavailable else { throw BuildError.arguments }
                try model.builds.releaseUnknown(id, confirmed: true)
            }
            guard let current = model.builds.activity(id) else { throw BuildError.notFound }
            return BuildBridge.summary(model.builds.presentation(current))
        }
        if operation == "resources" || operation == "restoreResources" {
            guard let fields = p["parameters"]?.object, Set(fields.keys).isSubset(of: ["platform", "resourceID"]),
                  let platform = fields["platform"]?.string.flatMap(BootstrapPlatform.init(rawValue:)) else { throw BuildError.arguments }
            if operation == "restoreResources" {
                guard let id = p["requestID"]?.string.flatMap(UUID.init(uuidString:)), let resourceID = fields["resourceID"]?.string else { throw BuildError.arguments }
                _ = try await model.restoreBuildResources(project: project, platform: platform, resourceID: resourceID, requestID: id)
            }
            let resources = try await model.refreshBuildResources(project: project, platform: platform)
            _ = try expected(context, threadID: request.threadID)
            return model.buildResourceMetadata(project: project, platform: platform, state: resources)
        }
        let pinned = try await BuildDiscovery.pinned(project)
        _ = try expected(context, threadID: request.threadID)
        let developer = pinned.developerDirectory ?? ""
        if operation == "viewed" {
            guard let id = p["activityID"]?.string.flatMap(UUID.init(uuidString:)), let record = model.builds.activity(id), record.project == project else { throw BuildError.context }
            model.builds.markResultViewed(id); return .object(["viewed": .bool(true)])
        }
        if operation == "refresh" {
            await discovery.invalidate(project: pinned, profileID: context["profileID"].string, profileRevision: context["profileRevision"].string)
            _ = try expected(context, threadID: request.threadID)
            return .object(["invalidated": .bool(true)])
        }
        if operation == "get" {
            let draft = model.builds.panelDraft(project: project, developer: developer)
            let cached = await discovery.cachedCatalogue(project: pinned, scheme: draft.scheme, profileID: context["profileID"].string, profileRevision: context["profileRevision"].string)
            _ = try expected(context, threadID: request.threadID)
            let configuration: BridgeValue = try cached.map { .object(["value": try BridgeValue.encode($0.value), "loadedAt": .number($0.loadedAt.timeIntervalSince1970 * 1000), "stale": .bool(Date().timeIntervalSince($0.loadedAt) >= 600)]) } ?? .null
            return .object(["configuration": configuration, "context": context, "developerDirectory": .string(developer), "draft": try BridgeValue.encode(draft), "catalogue": model.builds.testCatalogue(project: project, parameters: draft, developer: developer).flatMap { try? BridgeValue.encode($0) } ?? .null])
        }
        if operation == "product" {
            guard let id = p["activityID"]?.string.flatMap(UUID.init(uuidString:)), let record = model.builds.records.first(where: { $0.id == id && $0.project == project }), canAccess(record.project, threadID: request.threadID), let product = p["productID"]?.string else { throw BuildError.context }
            try model.builds.chooseProduct(product, activityID: id); return BuildBridge.summary(record)
        }
        guard let fields = p["parameters"]?.object, Set(fields.keys).isSubset(of: ["operation", "backend", "scheme", "configuration", "destinationID", "platform", "testPlan", "testIdentifiers", "testTarget", "workspaceTab", "simulatorConfirmed", "developerDirectory"]), fields["simulatorConfirmed"] == nil || fields["simulatorConfirmed"] == .bool(true) || fields["simulatorConfirmed"] == .bool(false) else { throw BuildError.arguments }
        guard fields["developerDirectory"]?.string == developer else { throw BuildError.context }
        var parameters = try JSONDecoder().decode(BuildParameters.self, from: JSONEncoder().encode(p["parameters"]!))
        guard ([parameters.scheme, parameters.configuration, parameters.destinationID, parameters.workspaceTab, parameters.testPlan] + parameters.testIdentifiers).allSatisfy({ $0.utf8.count <= 1024 && !$0.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) }), parameters.testIdentifiers.count <= 100 else { throw BuildError.arguments }
        if operation == "save" { model.builds.savePanelDraft(parameters, project: project, developer: developer); return .object(["saved": .bool(true)]) }
        guard ["build", "run", "tests", "catalogue"].contains(operation), let id = p["requestID"]?.string.flatMap(UUID.init(uuidString:)) else { throw BuildError.arguments }
        // Retries retain their request ID. Another manual click cannot queue a second run during admission.
        parameters.operation = operation == "tests" ? .test : .build
        parameters.intent = operation == "run" ? .run : operation == "catalogue" ? .catalogue : nil
        if operation == "run", parameters.backend == .cli { parameters.backend = .xcodeMCP }
        if operation == "run" { parameters.workspaceTab = "" }
        if operation == "tests" {
            parameters.backend = .cli; parameters.workspaceTab = ""; parameters.testIdentifiers = []
            let catalogue = try await discovery.selectionCatalogue(project: pinned, scheme: parameters.scheme, includeTestPlans: true, profileID: context["profileID"].string, profileRevision: context["profileRevision"].string)
            _ = try expected(context, threadID: request.threadID)
            guard let target = catalogue.testTargets?.first(where: { $0.name == parameters.testTarget }) else { throw BuildError.testsRequired }
            parameters.testPlan = target.testPlan
        }
        if parameters.operation == .build { parameters.testTarget = nil; parameters.testIdentifiers = []; if operation != "catalogue" { parameters.testPlan = "" } }
        if parameters.backend == .xcodeMCP, parameters.intent != .run { parameters.scheme = ""; parameters.configuration = ""; parameters.destinationID = ""; parameters.testPlan = ""; parameters.platform = nil }
        try parameters.validate()
        let record = try await model.builds.submit(id: id, project: project, parameters: parameters, source: "Codex · вручную", simulatorConfirmed: operation == "run" || fields["simulatorConfirmed"] == .bool(true), owner: request.threadID ?? "desktop")
        _ = try expected(context, threadID: request.threadID)
        return BuildBridge.summary(record)
    }
}
