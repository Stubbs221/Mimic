//
//  BuildResourceIntegration.swift
//  Mimic
//
//  Created by Василий Маслов on 27.10.2026.
import Foundation
import MimicCore

extension TaskCoordinator {
    // MARK: - Readiness

    /// Cache identity includes the entire checkout context and immutable profile revision.
    func buildResourceKey(project: ProjectContext, platform: BootstrapPlatform) -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return ((try? encoder.encode(project).base64EncodedString()) ?? project.path) + "|" + platform.rawValue + "|" + (activeProfile?.revision ?? "")
    }

    func cachedBuildResources(project: ProjectContext, platform: BootstrapPlatform) -> BuildResourceState {
        if let cached = buildResourceStates[buildResourceKey(project: project, platform: platform)] { return cached }
        return .init(checks: (activeProfile?.profile.buildResources ?? []).filter { $0.platform == platform }.map {
            .init(id: $0.id, title: $0.title, platform: platform, status: .unknown, expectedVersion: nil)
        })
    }

    /// Admission and execution always use fresh evidence, independently of a visible card's cache.
    @discardableResult func refreshBuildResources(project: ProjectContext, platform: BootstrapPlatform, activityID: UUID? = nil) async throws -> BuildResourceState {
        guard let snapshot = activeProfile else { return .init() }
        let requirements = snapshot.profile.buildResources ?? []
        guard requirements.contains(where: { $0.platform == platform }) else { return .init() }
        try verifyServiceProfile(snapshot)
        let key = buildResourceKey(project: project, platform: platform)
        let state = await Task.detached { BuildResourceInspector.inspect(requirements, project: project, platform: platform) }.value
        // An isolated macro checkout is admitted only for the build attempt reserved by its run.
        let acceptedMacro = activityID.map { builds.acceptsMacroBuild($0, project) } ?? false
        guard activeProfile == snapshot, projects.contains(project) || acceptedMacro, !Task.isCancelled else { throw BuildError.context }
        if buildResourceStates.count > 100 { buildResourceStates.removeAll() }
        if buildResourceStates[key] != state { buildResourceStates[key] = state }
        return state
    }

    func buildResourceActivity(project: ProjectContext, platform: BootstrapPlatform) -> TaskRecord? {
        guard let snapshot = activeProfile else { return nil }
        let matching = records.reversed().filter {
            $0.project == project && $0.profileExecution?.snapshot == snapshot && $0.buildResourceRequirement?.platform == platform
        }
        return matching.first(where: { [.queued, .running].contains($0.status) || agentMetadataPending.contains($0.id) }) ?? matching.first
    }

    // MARK: - Explicit recovery

    /// Coalesces repeated request IDs before profile admission. Different cards cannot race two repairs.
    func restoreBuildResources(project: ProjectContext, platform: BootstrapPlatform, resourceID: String, requestID: UUID,
                               agent: BuildResourceRecovery? = nil, isContextCurrent: (() -> Bool)? = nil) async throws -> UUID {
        guard let snapshot = activeProfile, let requirement = snapshot.profile.buildResources?.first(where: { $0.id == resourceID && $0.platform == platform }),
              projects.contains(project), !admissionsClosed, !switchingBranch else { throw BuildError.context }
        let key = buildResourceKey(project: project, platform: platform)
        let identity = key + "|" + requirement.id
        let execution = ProfileExecution(snapshot: snapshot, actionID: requirement.recoveryActionID, parameters: requirement.recoveryParameters)
        guard agent == nil || requirement.allowsAgentRecovery(in: snapshot.profile) else { throw BuildError.unsupported }
        if let request = resourceRecoveryRequests[requestID] {
            guard request.identity == identity, request.agent == agent else { throw BuildError.duplicate }
            return try await request.task.value
        }
        if let record = records.first(where: { $0.id == requestID }) {
            guard record.project == project, record.profileExecution == execution, record.buildResourceRequirement?.id == resourceID,
                  record.resourceRecovery?.owner == agent?.owner else { throw BuildError.duplicate }
            return record.id
        }
        guard !resourceRecoveryAdmissions.contains(key), buildResourceActivity(project: project, platform: platform).map({ [.queued, .running].contains($0.status) || agentMetadataPending.contains($0.id) }) != true else { throw BuildError.busy }
        resourceRecoveryAdmissions.insert(key)
        let task = Task { @MainActor [weak self] () throws -> UUID in
            guard let self else { throw BuildError.unavailable }
            defer { resourceRecoveryAdmissions.remove(key) }
            let state = try await refreshBuildResources(project: project, platform: platform)
            guard let check = state.checks.first(where: { $0.id == resourceID }), check.canRecover else { throw BuildError.resourcesRequired }
            guard agent == nil || agent?.expectedVersion == check.expectedVersion,
                  activeProfile == snapshot, projects.contains(project), !admissionsClosed, !switchingBranch,
                  isContextCurrent?() != false else { throw BuildError.context }
            let recovery = agent ?? BuildResourceRecovery(resourceID: resourceID, expectedVersion: check.expectedVersion, owner: nil)
            return try await withCheckedThrowingContinuation { continuation in
                requestProfile(execution: execution, expected: project, recordID: requestID, reveal: false, navigate: false,
                               resourceRecovery: (recovery, isContextCurrent)) { record in
                    if let record { continuation.resume(returning: record.id) }
                    else if self.resourceRecoveryRequests[requestID]?.task.isCancelled == true { continuation.resume(throwing: BuildError.stopped) }
                    else if self.activeProfile != snapshot || isContextCurrent?() == false { continuation.resume(throwing: BuildError.context) }
                    else { continuation.resume(throwing: BuildError.unavailable) }
                }
            }
        }
        resourceRecoveryRequests[requestID] = (identity, agent, task)
        defer { resourceRecoveryRequests[requestID] = nil }
        return try await task.value
    }

    /// A successful shell exit is insufficient: adapters may swallow a failed download.
    func finishBuildResourceRecovery(_ record: TaskRecord) async {
        guard let execution = record.profileExecution, let requirement = record.buildResourceRequirement else { return }
        let state = await Task.detached { BuildResourceInspector.inspect(execution.snapshot.profile.buildResources ?? [], project: record.project, platform: requirement.platform) }.value
        if record.status == .succeeded, let index = records.firstIndex(where: { $0.id == record.id }) {
            let check = state.checks.first(where: { $0.id == requirement.id })
            if let check, check.status == .ready, record.resourceRecovery == nil || record.resourceRecovery?.expectedVersion == check.expectedVersion {
                records[index].resourceRecovery?.verified = true
            } else {
                records[index].status = .failed
                records[index].error = text("build.resources.verificationFailed")
                unreadFailure = true
            }
        }
        if activeProfile == execution.snapshot, projects.contains(record.project) {
            buildResourceStates[buildResourceKey(project: record.project, platform: requirement.platform)] = state
        }
    }

    /// Panel and agent receive safe action references, never commands or service addresses.
    func buildResourceMetadata(project: ProjectContext, platform: BootstrapPlatform, state: BuildResourceState, includeAgentRecovery: Bool = false) -> BridgeValue {
        let check = state.blocker
        let activity = buildResourceActivity(project: project, platform: platform)
        let pending = activity.map { [.queued, .running].contains($0.status) || agentMetadataPending.contains($0.id) } == true
        var fields: [String: BridgeValue] = ["blocking": .bool(state.blocking), "status": .string(check?.status.rawValue ?? "ready"), "title": .string(check?.title ?? ""),
            "resourceID": check.map { .string($0.id) } ?? .null, "platform": .string(platform.rawValue), "expectedVersion": check?.expectedVersion.map(BridgeValue.string) ?? .null,
            "canRecover": .bool(check?.canRecover == true && !pending && !resourceRecoveryAdmissions.contains(buildResourceKey(project: project, platform: platform))),
            "admitting": .bool(resourceRecoveryAdmissions.contains(buildResourceKey(project: project, platform: platform)))]
        if let check, let requirement = activeProfile?.profile.buildResources?.first(where: { $0.id == check.id }) {
            fields["nextStep"] = .object(["code": .string("restoreBuildResources"), "actionID": .string(requirement.recoveryActionID), "parameters": (try? .encode(requirement.recoveryParameters)) ?? .null])
            if includeAgentRecovery, let profile = activeProfile?.profile {
                let available = fields["canRecover"] == .bool(true) && requirement.allowsAgentRecovery(in: profile)
                    && !admissionsClosed && !switchingBranch
                fields["agentRecovery"] = .object(["available": .bool(available), "tool": .string(WorkflowContract.restoreBuildResources)])
            }
        }
        if let activity, pending || state.blocking {
            fields["activity"] = .object(["id": .string(activity.id.uuidString), "status": .string(pending && activity.status == .succeeded ? "verifying" : activity.status.rawValue),
                "phase": .string(profileProgress[activity.id] ?? text("build.resources.restoring")), "canCancel": .bool([.queued, .running].contains(activity.status)),
                "startedAt": .number((activity.startedAt ?? activity.createdAt).timeIntervalSince1970 * 1000), "finishedAt": activity.finishedAt.map { .number($0.timeIntervalSince1970 * 1000) } ?? .null,
                "error": activity.error.map(BridgeValue.string) ?? .null])
        }
        return .object(fields)
    }
}
