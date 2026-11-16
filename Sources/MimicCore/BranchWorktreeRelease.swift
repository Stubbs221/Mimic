//
//  BranchWorktreeRelease.swift
//  MimicCore
//
//  Created by Василий Маслов on 02.11.2026.
import Foundation

/// A native inspection pins the exact linked checkout. Confirmation never accepts a caller-supplied path.
public struct BranchWorktreeRelease: Codable, Equatable, Sendable {
    public let token: UUID
    public let path: String
    public let commonDirectory: String
    public let branch: String
    public let head: String
    public var blockers: [String]
    public var backupRef: String?
    public var released: Bool?
    public var archiveThreadID: String?
    public var mimicOwned: Bool?
    public var archived: Bool?

    init(path: String, commonDirectory: String, branch: String, head: String, blockers: [String]) {
        self.token = UUID(); self.path = path; self.commonDirectory = commonDirectory
        self.branch = branch; self.head = head; self.blockers = blockers
    }
}

/// Git queries fail closed, including truncated output. Ignored files survive release and block removal.
enum BranchWorktreeGit {
    private struct Entry {
        var path = ""
        var head = ""
        var branch = ""
        var locked = false
        var prunable = false
    }

    static func inspect(source: String, branch: String) throws -> BranchWorktreeRelease? {
        let entries = try inventory(source)
        let occupied = entries.filter { $0.branch == "refs/heads/" + branch }
        guard !occupied.isEmpty else { return nil }
        guard occupied.count == 1, let entry = occupied.first,
              let common = GitRepositoryIdentity.commonDirectory(for: source) else { throw BranchSwitchError.releaseChanged }
        let path = canonical(entry.path)
        var blockers: [String] = []
        if entries.first?.path == entry.path || path == canonical(source) { blockers.append("branch.release.primary") }
        if entry.locked || entry.prunable { blockers.append("branch.release.locked") }
        if GitRepositoryIdentity.commonDirectory(for: path) != common { blockers.append("branch.release.identity") }
        if blockers.isEmpty {
            guard try git(path, ["symbolic-ref", "--quiet", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines) == entry.branch,
                  try git(path, ["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines) == entry.head else { throw BranchSwitchError.releaseChanged }
            blockers += try stateBlockers(path)
        }
        return BranchWorktreeRelease(path: path, commonDirectory: common, branch: branch, head: entry.head, blockers: blockers)
    }

    static func verify(_ release: BranchWorktreeRelease, source: String) throws {
        guard let current = try inspect(source: source, branch: release.branch), current.path == release.path,
              current.commonDirectory == release.commonDirectory, current.head == release.head,
              current.blockers.isEmpty, release.blockers.isEmpty else { throw BranchSwitchError.releaseChanged }
    }

    /// The backup is durable before HEAD changes. A later switch/rebase never makes this commit unreachable.
    static func detach(_ release: BranchWorktreeRelease, source: String) throws {
        try verify(release, source: source)
        guard let backup = release.backupRef else { throw BranchSwitchError.releaseChanged }
        _ = try git(source, ["update-ref", backup, release.head, ""])
        try verify(release, source: source)
        // Detach HEAD with Git's compare-and-swap, without checking out files. A concurrent commit rejects
        // the expected old SHA instead of checking the linked directory back out at an older revision.
        _ = try git(release.path, ["-c", "core.hooksPath=/dev/null", "update-ref", "--no-deref", "HEAD", release.head, release.head])
        try verifyDetached(release, source: source)
    }

    static func verifyDetached(_ release: BranchWorktreeRelease, source: String) throws {
        guard GitRepositoryIdentity.commonDirectory(for: release.path) == release.commonDirectory,
              GitRepositoryIdentity.commonDirectory(for: source) == release.commonDirectory,
              let entry = try inventory(source).first(where: { canonical($0.path) == release.path }),
              entry.branch.isEmpty, entry.head == release.head, !entry.locked, !entry.prunable,
              try git(release.path, ["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines) == release.head,
              try stateBlockers(release.path).isEmpty,
              let backup = release.backupRef,
              try git(source, ["rev-parse", "--verify", backup]).trimmingCharacters(in: .whitespacesAndNewlines) == release.head else { throw BranchSwitchError.releaseChanged }
    }

    /// Only a separately verified native owner may call this; Codex copies use their owning chat instead.
    static func remove(_ release: BranchWorktreeRelease, source: String) throws {
        try verifyDetached(release, source: source)
        guard try git(release.path, ["ls-files", "--others", "--ignored", "--exclude-standard", "-z"]).isEmpty,
              try git(release.path, ["submodule", "status"]).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw BranchSwitchError.archiveUnsafe }
        // Embedded repositories are untracked; cleanliness above rejects them. Git retains its own final checks.
        _ = try git(source, ["worktree", "remove", "--", release.path])
        guard try !inventory(source).contains(where: { canonical($0.path) == release.path }) else { throw BranchSwitchError.review }
    }

    private static func stateBlockers(_ path: String) throws -> [String] {
        var blockers: [String] = []
        if try !git(path, ["status", "--porcelain=v1", "-z", "--untracked-files=all"]).isEmpty { blockers.append("branch.release.dirty") }
        for marker in ["MERGE_HEAD", "rebase-merge", "rebase-apply", "CHERRY_PICK_HEAD", "REVERT_HEAD", "sequencer", "BISECT_START"] {
            let location = try git(path, ["rev-parse", "--path-format=absolute", "--git-path", marker]).trimmingCharacters(in: .whitespacesAndNewlines)
            if FileManager.default.fileExists(atPath: location) { blockers.append("branch.release.operation"); break }
        }
        let directory = try git(path, ["rev-parse", "--absolute-git-dir"]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let common = GitRepositoryIdentity.commonDirectory(for: path) else { throw BranchSwitchError.releaseChanged }
        // Include ref locks in the common repository, not only this worktree's HEAD/index locks.
        for root in Set([directory, common]) {
            guard let enumerator = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil) else { throw BranchSwitchError.releaseChanged }
            var found = false
            while let entry = enumerator.nextObject() as? URL {
                if entry.deletingLastPathComponent().path == root,
                   ["objects", "logs", "hooks", "worktrees"].contains(entry.lastPathComponent) { enumerator.skipDescendants() }
                if entry.pathExtension == "lock" { found = true; break }
            }
            if found { blockers.append("branch.release.gitLock"); break }
        }
        return blockers
    }

    private static func inventory(_ path: String) throws -> [Entry] {
        let output = try git(path, ["worktree", "list", "--porcelain", "-z"])
        var result: [Entry] = [], entry = Entry()
        for field in output.components(separatedBy: "\0") {
            if field.isEmpty { if !entry.path.isEmpty { result.append(entry); entry = Entry() }; continue }
            if field.hasPrefix("worktree ") { entry.path = String(field.dropFirst(9)) }
            else if field.hasPrefix("HEAD ") { entry.head = String(field.dropFirst(5)) }
            else if field.hasPrefix("branch ") { entry.branch = String(field.dropFirst(7)) }
            else if field == "locked" || field.hasPrefix("locked ") { entry.locked = true }
            else if field == "prunable" || field.hasPrefix("prunable ") { entry.prunable = true }
        }
        guard !result.isEmpty else { throw BranchSwitchError.releaseChanged }
        return result
    }

    private static func canonical(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path }
    private static func git(_ path: String, _ arguments: [String]) throws -> String {
        var environment = ProcessInfo.processInfo.environment
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR"] { environment[key] = nil }
        environment["GIT_TERMINAL_PROMPT"] = "0"; environment["GIT_OPTIONAL_LOCKS"] = "0"
        let result = BranchGitProcess.capture("/usr/bin/git", ["-C", path] + arguments, directory: path, environment: environment, timeout: 15)
        guard result.0 == 0 else { throw BranchSwitchError.command(DiagnosticText.bounded(DiagnosticText.clean(result.1), limit: 2000).text) }
        return result.1
    }
}
