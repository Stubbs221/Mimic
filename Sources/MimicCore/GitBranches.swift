//
//  GitBranches.swift
//  MimicCore
//
//  Created by Василий Маслов on 02.10.2026.
import Foundation

/// A fresh checkout snapshot, including operations that make ordinary switching unsafe.
public struct GitCheckoutState: Sendable {
    public let project: ProjectContext
    public let summary: GitSummary
    public let hasOperation: Bool
    public var isClean: Bool { self.summary.changed == 0 && self.summary.untracked == 0 }
    public init(project: ProjectContext, summary: GitSummary, hasOperation: Bool) {
        self.project = project; self.summary = summary; self.hasOperation = hasOperation
    }
}

/// A picker entry. Advertised branches request a fetch, while cached refs can be selected offline.
public struct LocalBranch: Identifiable, Equatable, Sendable {
    package static let advertisedOriginPrefix = "origin:"
    public var id: String {
        if self.isAdvertised { return Self.advertisedOriginPrefix + self.name }
        return self.isRemote ? "refs/remotes/origin/" + self.name : self.name
    }
    public let name: String
    public let isRemote: Bool
    package let isAdvertised: Bool
    public var displayName: String { self.isRemote ? "origin/" + self.name : self.name }
    public init(name: String, isRemote: Bool = false) {
        self.name = name; self.isRemote = isRemote; self.isAdvertised = false
    }

    fileprivate init(advertisedName: String) {
        self.name = advertisedName; self.isRemote = true; self.isAdvertised = true
    }

    /// A successful origin query replaces cached remote choices and keeps local branches first.
    package static func merging(_ local: [Self], with advertised: [Self]) -> [Self] {
        let local = local.filter { !$0.isRemote }
        let names = Set(local.map(\.name))
        return local + advertised.filter { !names.contains($0.name) }
    }
}

public enum BranchError: Error, Equatable {
    case dirty
    case operation
    case missing
    case timeout
    case command(String)
}

/// Branch queries and a guarded ordinary switch for local and cached choices.
public protocol GitBranchService: Sendable {
    func inspect(_ project: ProjectContext) async throws -> GitCheckoutState
    func branches(_ project: ProjectContext) async throws -> [LocalBranch]
    /// Lists the heads advertised by origin without downloading objects or updating refs.
    func originBranches(_ project: ProjectContext) async throws -> [LocalBranch]
    /// Switches without a fetch. Advertised choices use the journaled branch switch coordinator.
    func switchBranch(_ name: String, project: ProjectContext) async throws -> GitCheckoutState
}

public extension GitBranchService {
    func originBranches(_ project: ProjectContext) async throws -> [LocalBranch] {
        try await self.branches(project).filter(\.isRemote)
    }
}

public struct LocalGitBranchService: GitBranchService {
    public init() { }
    public func inspect(_ project: ProjectContext) async throws -> GitCheckoutState {
        try await Task.detached { try Self.snapshot(project) }.value
    }

    public func branches(_ project: ProjectContext) async throws -> [LocalBranch] {
        try await Task.detached { try Self.availableBranches(project) }.value
    }

    public func originBranches(_ project: ProjectContext) async throws -> [LocalBranch] {
        let query = Task.detached {
            let remotes = try Self.git(project, ["remote"]).split(separator: "\n")
            guard remotes.contains("origin") else { return [LocalBranch]() }
            let prefix = "refs/heads/"
            let output = try Self.git(project, ["ls-remote", "--heads", "origin"], timeout: 12)
            return output.split(separator: "\n").compactMap { line in
                let fields = line.split(separator: "\t", maxSplits: 1)
                guard fields.count == 2, fields[1].hasPrefix(prefix) else { return nil }
                let name = fields[1].dropFirst(prefix.count)
                guard !name.isEmpty, name != "HEAD" else { return nil }
                return LocalBranch(advertisedName: String(name))
            }
        }
        return try await withTaskCancellationHandler { try await query.value } onCancel: { query.cancel() }
    }

    public func switchBranch(_ name: String, project: ProjectContext) async throws -> GitCheckoutState {
        try await Task.detached {
            try Task.checkCancellation()
            let state = try Self.snapshot(project)
            guard state.isClean else { throw BranchError.dirty }
            guard !state.hasOperation else { throw BranchError.operation }
            let branches = try Self.availableBranches(project)
            guard let selected = branches.first(where: { $0.id == name }) else { throw BranchError.missing }
            if selected.isRemote && !branches.contains(where: { !$0.isRemote && $0.name == selected.name }) {
                try Self.git(project, ["switch", "--no-overwrite-ignore", "--track=direct", "-c", selected.name, selected.id], timeout: 60)
            } else {
                try Self.git(project, ["switch", "--no-guess", "--no-overwrite-ignore", "--", selected.name], timeout: 60)
            }
            return try Self.snapshot(project)
        }.value
    }

    private static func snapshot(_ project: ProjectContext) throws -> GitCheckoutState {
        let context = try EnvironmentInspector.project(path: project.path, developerDirectory: project.developerDirectory, appleTarget: project.appleTarget)
        let status = try self.git(context, ["status", "--porcelain=v1", "-z"], trim: false)
        let markers = ["MERGE_HEAD", "rebase-merge", "rebase-apply", "CHERRY_PICK_HEAD", "REVERT_HEAD", "sequencer"]
        let operation = try markers.contains { marker in
            let path = try self.git(context, ["rev-parse", "--git-path", marker])
            let url = URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: context.path, isDirectory: true))
            return FileManager.default.fileExists(atPath: url.path)
        }
        return GitCheckoutState(project: context, summary: GitSummary(porcelain: status), hasOperation: operation)
    }

    /// Uses the fetched origin snapshot without network access; symbolic origin/HEAD is never a choice.
    private static func availableBranches(_ project: ProjectContext) throws -> [LocalBranch] {
        try self.git(project, ["for-each-ref", "--sort=-committerdate", "--format=%(refname)%09%(symref)", "refs/heads/", "refs/remotes/origin/"], trim: false)
            .split(separator: "\n").compactMap { line in
                let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard fields.count == 2, fields[1].isEmpty else { return nil }
                let ref = String(fields[0])
                if ref.hasPrefix("refs/heads/") { return LocalBranch(name: String(ref.dropFirst("refs/heads/".count))) }
                let name = String(ref.dropFirst("refs/remotes/origin/".count))
                guard name != "HEAD" else { return nil }
                return LocalBranch(name: name, isRemote: true)
            }
    }

    /// Own the entire process group: a stalled fsmonitor/helper cannot retain
    /// the pipe forever after the Git leader exits or ignores termination.
    @discardableResult
    private static func git(_ project: ProjectContext, _ arguments: [String], trim: Bool = true, timeout: TimeInterval = 8) throws -> String {
        let environment = ProcessInfo.processInfo.environment.merging(["GIT_TERMINAL_PROMPT": "0"]) { _, new in new }
        let result = BranchGitProcess.capture("/usr/bin/git", ["-C", project.path] + arguments, directory: project.path,
                                              environment: environment, timeout: timeout, maximumBytes: 8 * 1024 * 1024)
        try Task.checkCancellation()
        if result.0 == BranchGitProcess.timeoutExitCode { throw BranchError.timeout }
        let output = result.1
        guard result.0 == 0 else { throw BranchError.command(String(output.prefix(2000))) }
        return trim ? output.trimmingCharacters(in: .whitespacesAndNewlines) : output
    }
}

/// Covers both queued records and the admission interval before a record exists.
@MainActor
public final class CheckoutMutationGate {
    public private(set) var isSwitching = false
    public private(set) var admissions = 0
    public init() { }
    public func admitTask() -> Bool {
        guard !self.isSwitching else { return false }
        self.admissions += 1; return true
    }

    public func finishAdmission() { self.admissions = max(0, self.admissions - 1) }
    public func canSwitch(records: [TaskRecord], preparing: Bool) -> Bool {
        !self.isSwitching && self.admissions == 0 && !preparing && !records.contains { $0.status == .queued || $0.status == .running }
    }

    public func beginSwitch(records: [TaskRecord], preparing: Bool) -> Bool {
        guard self.canSwitch(records: records, preparing: preparing) else { return false }
        self.isSwitching = true; return true
    }

    public func finishSwitch() { self.isSwitching = false }
}
