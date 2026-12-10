// Created by Василий Маслов on 07.10.2026.
import Foundation

/// Serialized Git work runs off the main actor. Only the final step touches the original working tree.
actor BranchSwitchGit {
    typealias Update = @Sendable (BranchSwitchOperation) async throws -> Void
    private let temporaryRoot: URL
    init(temporaryRoot: URL = FileManager.default.temporaryDirectory) { self.temporaryRoot = temporaryRoot }

    // MARK: - Preparation and finalization

    func prepare(_ initial: BranchSwitchOperation, update: Update) async throws -> BranchSwitchOperation {
        var op = initial
        try self.verifySource(op)
        guard op.source.branch != "(detached)", try self.optionalGit(op.source.path, ["symbolic-ref", "-q", "HEAD"]) != nil else { throw BranchSwitchError.detached }
        guard self.capture(op.source.path, ["check-ref-format", "--branch", op.target]).0 == 0 else { throw BranchSwitchError.missing }
        let localSHA = try self.optionalGit(op.source.path, ["show-ref", "--verify", "--hash", "refs/heads/" + op.target])
        var fetchedTarget = false
        if let remote = op.originRef {
            guard op.target != "HEAD",
                  try self.optionalGit(op.source.path, ["symbolic-ref", "-q", remote]) == nil else { throw BranchSwitchError.missing }
            if op.fetchFromOrigin == true, localSHA == nil {
                op.phase = .fetching; try await update(op)
                // An explicit refmap bypasses the clone's configured subset and updates only the selected remote ref.
                try self.git(op.source.path, ["fetch", "--no-tags", "--no-recurse-submodules", "--no-write-fetch-head",
                                               "--refmap=", "origin", "+refs/heads/" + op.target + ":" + remote], timeout: 120)
                try self.verifySource(op)
                fetchedTarget = true
            }
            let remoteSHA = try self.optionalGit(op.source.path, ["show-ref", "--verify", "--hash", remote])
            guard op.fetchFromOrigin == true || remoteSHA != nil, let targetSHA = localSHA ?? remoteSHA else {
                throw BranchSwitchError.missing
            }
            op.createsTrackingBranch = localSHA == nil
            op.targetSHA = targetSHA
        } else {
            guard let localSHA else { throw BranchSwitchError.missing }
            op.targetSHA = localSHA
        }
        guard op.target != op.source.branch else { op.phase = .succeeded; try await update(op); return op }
        if op.worktreeRelease?.released == true {
            guard localSHA == initial.targetSHA else { throw BranchSwitchError.releaseChanged }
            try self.verifyUnoccupied(op)
        } else if let release = try BranchWorktreeGit.inspect(source: op.source.path, branch: op.target) {
            op.worktreeRelease = release; op.phase = .awaitingWorktreeRelease
            try await update(op); return op
        }
        if try op.rebase || !self.git(op.source.path, ["status", "--porcelain=v1", "-z"]).isEmpty {
            try self.verifyIdentity(op.source.path)
        }
        try await update(op)
        if op.rebase {
            if op.target == "develop" && fetchedTarget {
                op.developSHA = op.targetSHA
            } else {
                op.phase = .fetching; try await update(op)
                try self.git(op.source.path, ["fetch", "--no-tags", "--no-recurse-submodules", "origin", "+refs/heads/develop:refs/remotes/origin/develop"], timeout: 120)
                op.developSHA = try self.git(op.source.path, ["rev-parse", "--verify", "refs/remotes/origin/develop^{commit}"])
            }
            if op.target == "develop" {
                guard try self.isAncestor(op.targetSHA!, op.developSHA!, path: op.source.path) else { throw BranchSwitchError.diverged }
                op.resultSHA = op.developSHA; try await update(op)
            } else {
                op.worktree = self.temporaryRoot.appendingPathComponent("MimicBranchSwitch-" + op.id.uuidString).path
                op.phase = .rebasing; try await update(op)
                try self.git(op.source.path, ["worktree", "add", "--detach", op.worktree!, op.targetSHA!], timeout: 60)
                let result = self.capture(op.worktree!, ["-c", "rebase.updateRefs=false", "-c", "rebase.autoStash=false", "rebase", "--no-update-refs", "--no-autostash", op.developSHA!], timeout: 120)
                if result.0 != 0 {
                    let paths = try self.conflicts(op.worktree!)
                    guard !paths.isEmpty, try self.hasOperation(op.worktree!) else { throw self.commandError(result.1) }
                    op.conflict = .rebase; op.conflictPaths = paths
                    op.stoppedCommit = try self.optionalGit(op.worktree!, ["rev-parse", "--verify", "REBASE_HEAD"])
                    op.diagnostic = self.diagnostic(result.1)
                    // Capture identities before abort, and verify abort rather than inferring it from an exit request.
                    try await update(op)
                    try self.git(op.worktree!, ["rebase", "--abort"], cancellable: false)
                    guard try !self.hasOperation(op.worktree!), try self.git(op.worktree!, ["rev-parse", "HEAD"]) == op.targetSHA,
                          try self.git(op.worktree!, ["status", "--porcelain=v1", "-z"]).isEmpty else { throw BranchSwitchError.review }
                    op.phase = .rebaseConflict; try await update(op); return op
                }
                op.resultSHA = try self.git(op.worktree!, ["rev-parse", "HEAD"]); try await update(op)
            }
        } else { op.resultSHA = op.targetSHA; try await update(op) }
        return try await self.finish(op, update: update)
    }

    func finish(_ initial: BranchSwitchOperation, update: Update) async throws -> BranchSwitchOperation {
        var op = initial
        if op.didSwitch {
            try self.verifyDestination(op)
            op.phase = .succeeded; op.error = nil; try await update(op)
            try self.removeWorktree(op); return op
        }
        try self.verifySource(op); try self.verifyUnoccupied(op)
        guard let old = op.targetSHA else { throw BranchSwitchError.context }
        let currentTarget = try self.optionalGit(op.source.path, ["show-ref", "--verify", "--hash", "refs/heads/" + op.target])
        guard op.createsTrackingBranch == true ? currentTarget == nil : currentTarget == old else { throw BranchSwitchError.context }
        if let worktree = op.worktree {
            guard try !self.hasOperation(worktree), try self.conflicts(worktree).isEmpty,
                  try self.git(worktree, ["status", "--porcelain=v1", "-z"]).isEmpty else { throw BranchSwitchError.review }
            op.resultSHA = try self.git(worktree, ["rev-parse", "HEAD"])
            guard let base = op.developSHA, try self.isAncestor(base, op.resultSHA!, path: worktree) else { throw BranchSwitchError.review }
        }
        guard let result = op.resultSHA else { throw BranchSwitchError.review }
        op.phase = .stashing; try await update(op)
        // Xcode may have asked the user to save before closing; revalidate before stashing any files.
        try self.verifySource(op)
        if try !self.git(op.source.path, ["status", "--porcelain=v1", "-z"]).isEmpty {
            try self.verifyIdentity(op.source.path)
            let name = "Mimic switch " + op.id.uuidString + " " + op.source.branch + " → " + op.target
            op.stashName = name
            try await update(op)
            try self.git(op.source.path, ["stash", "push", "--include-untracked", "--message", name], timeout: 60)
            guard let stash = try self.stash(named: name, in: op.source.path) else { throw BranchSwitchError.review }
            op.stashSHA = stash; try await update(op)
        }
        guard try self.git(op.source.path, ["status", "--porcelain=v1", "-z"]).isEmpty else { throw BranchSwitchError.review }
        try self.verifySource(op); try self.verifyUnoccupied(op)
        op.phase = .switching; try await update(op)
        // An empty old value means create-only. Git rejects a branch created since preflight.
        try self.git(op.source.path, ["update-ref", "-m", "Mimic branch switch " + op.id.uuidString, "refs/heads/" + op.target, result, op.createsTrackingBranch == true ? "" : old])
        op.refUpdated = true; try await update(op)
        if op.createsTrackingBranch == true, let remote = op.originRef {
            let track = ["branch", "--set-upstream-to=" + remote, "--", op.target]
            do { try self.git(op.source.path, track) }
            catch let error as BranchSwitchError {
                // A single-branch clone needs a mapping for the newly selected upstream.
                guard op.fetchFromOrigin == true, case .command(let output) = error,
                      output.contains("starting point") && output.contains("not a branch") else { throw error }
                try self.git(op.source.path, ["remote", "set-branches", "--add", "origin", op.target])
                try self.git(op.source.path, track)
            }
        }
        try self.git(op.source.path, ["switch", "--no-guess", "--no-overwrite-ignore", "--", op.target], timeout: 60)
        op.didSwitch = true; op.phase = .restoring; try await update(op)
        if let stash = op.stashSHA {
            let restored = self.capture(op.source.path, ["stash", "apply", "--index", stash], timeout: 60)
            if restored.0 != 0 {
                // Includes index/untracked collisions which may not create unmerged index entries.
                op.conflict = .stash; op.conflictPaths = try self.conflicts(op.source.path)
                op.diagnostic = self.diagnostic(restored.1); op.phase = op.ownerThreadID == nil ? .awaitingAgent : .resolving
                try await update(op); return op
            }
        }
        try self.verifyDestination(op)
        op.phase = .succeeded; op.error = nil; try await update(op)
        try self.removeWorktree(op); return op
    }

    // MARK: - Failure and cancellation

    func verifyPausedRebase(_ op: BranchSwitchOperation, verifySource: Bool) throws {
        guard op.hasPausedRebase, let worktree = op.worktree,
              try self.git(worktree, ["rev-parse", "HEAD"]) == op.targetSHA,
              try self.optionalGit(worktree, ["symbolic-ref", "-q", "HEAD"]) == nil,
              try self.git(worktree, ["rev-parse", "--path-format=absolute", "--git-common-dir"]) ==
                self.git(op.source.path, ["rev-parse", "--path-format=absolute", "--git-common-dir"]),
              try !self.hasOperation(worktree),
              try self.git(worktree, ["status", "--porcelain=v1", "-z"]).isEmpty else { throw BranchSwitchError.review }
        if verifySource { try self.verifySource(op) }
    }

    /// Confirmation is valid only for the exact preview. Journal intent before touching another checkout's HEAD.
    func release(_ initial: BranchSwitchOperation, token: UUID, confirmed: Bool, update: Update) async throws -> BranchSwitchOperation {
        var op = initial
        guard confirmed else { throw BranchSwitchError.releaseConfirmation }
        guard op.phase == .awaitingWorktreeRelease, var release = op.worktreeRelease,
              release.token == token, release.blockers.isEmpty, release.released != true else { throw BranchSwitchError.releaseChanged }
        try self.verifySource(op)
        guard try self.git(op.source.path, ["rev-parse", "refs/heads/" + op.target]) == op.targetSHA else { throw BranchSwitchError.releaseChanged }
        try BranchWorktreeGit.verify(release, source: op.source.path)
        release.backupRef = "refs/mimic/worktree-release/" + op.id.uuidString
        op.worktreeRelease = release; op.phase = .releasingWorktree; try await update(op)
        try BranchWorktreeGit.detach(release, source: op.source.path)
        release.released = true; op.worktreeRelease = release; try await update(op)
        return try await self.prepare(op, update: update)
    }

    func archiveReleasedWorktree(_ op: BranchSwitchOperation) throws {
        guard op.phase == .succeeded, let release = op.worktreeRelease, release.released == true,
              release.mimicOwned == true, release.archived != true else { throw BranchSwitchError.ownership }
        try BranchWorktreeGit.remove(release, source: op.source.path)
    }

    /// Never reset user files. Failed finalization restores a stash only onto a verified clean original checkout.
    func recover(_ initial: BranchSwitchOperation, cancelled: Bool, update: Update) async -> BranchSwitchOperation {
        var op = initial
        do {
            if var release = op.worktreeRelease, release.backupRef != nil, release.released != true {
                if (try? BranchWorktreeGit.verifyDetached(release, source: op.source.path)) != nil {
                    release.released = true; op.worktreeRelease = release
                } else {
                    // A lost detach reply is not permission to switch or reattach an externally changed tree.
                    try BranchWorktreeGit.verify(release, source: op.source.path)
                }
            }
            if let worktree = op.worktree, FileManager.default.fileExists(atPath: worktree) {
                if try self.hasOperation(worktree) {
                    guard op.ownerThreadID == nil else { throw BranchSwitchError.review }
                    try self.git(worktree, ["rebase", "--abort"], cancellable: false)
                }
                guard try self.conflicts(worktree).isEmpty else { throw BranchSwitchError.review }
            }
            // The journal can lag a successful switch by one filesystem write.
            let branch = try self.git(op.source.path, ["symbolic-ref", "--short", "HEAD"], cancellable: false)
            guard branch == op.source.branch, try self.git(op.source.path, ["rev-parse", "HEAD"], cancellable: false) == op.source.commit,
                  try !self.hasOperation(op.source.path), try self.conflicts(op.source.path).isEmpty else { throw BranchSwitchError.review }
            if op.stashSHA == nil, let name = op.stashName {
                op.stashSHA = try self.stash(named: name, in: op.source.path)
                if op.stashSHA == nil, try self.git(op.source.path, ["status", "--porcelain=v1", "-z"], cancellable: false).isEmpty {
                    throw BranchSwitchError.review
                }
            }
            if let stash = op.stashSHA {
                guard try self.git(op.source.path, ["status", "--porcelain=v1", "-z"], cancellable: false).isEmpty else { throw BranchSwitchError.review }
                try self.git(op.source.path, ["stash", "apply", "--index", stash], timeout: 60, cancellable: false)
            }
            // Keep a newly created branch reachable on failure; never delete its pinned/rebased result.
            if op.createsTrackingBranch != true, op.refUpdated, let old = op.targetSHA, let new = op.resultSHA, old != new,
               try self.git(op.source.path, ["rev-parse", "refs/heads/" + op.target], cancellable: false) == new {
                try self.verifyUnoccupied(op)
                try self.git(op.source.path, ["update-ref", "refs/heads/" + op.target, old, new], cancellable: false)
            }
            try self.removeRecoveryWorktree(&op)
            op.phase = cancelled ? .cancelled : .failed
        } catch { op.phase = .needsReview }
        try? await update(op); return op
    }

    /// A claimed agent must first stop its processes and leave both trees outside any Git operation.
    func cancel(_ initial: BranchSwitchOperation, update: Update) async throws -> BranchSwitchOperation {
        var op = initial
        if op.phase == .rebaseConflict {
            try self.verifyPausedRebase(op, verifySource: false)
            try self.removeWorktree(op)
            op.phase = .cancelled; try await update(op); return op
        }
        if op.phase == .awaitingWorktreeRelease {
            op.phase = .cancelled; try await update(op); return op
        }
        guard try !self.hasOperation(op.source.path), try self.conflicts(op.source.path).isEmpty else { throw BranchSwitchError.review }
        if let worktree = op.worktree, FileManager.default.fileExists(atPath: worktree) {
            guard try !self.hasOperation(worktree), try self.conflicts(worktree).isEmpty,
                  try self.git(worktree, ["status", "--porcelain=v1", "-z"]).isEmpty else { throw BranchSwitchError.review }
        }
        if op.phase == .needsReview {
            // Restart recovery requires explicit acknowledgment of actual Git state; no replay or rollback.
            try self.removeRecoveryWorktree(&op); op.phase = .cancelled; try await update(op); return op
        }
        return await self.recover(op, cancelled: true, update: update)
    }

    // MARK: - Git identities and bounded diagnostics

    /// The stash reflog is shared by all worktrees. Resolve the operation's exact message.
    private func stash(named name: String, in path: String) throws -> String? {
        let entries = try self.git(path, ["stash", "list", "--fixed-strings", "--grep-reflog=" + name, "--format=%H%x00%gs"], cancellable: false)
        let matching = entries.split(separator: "\n").compactMap { entry -> String? in
            let fields = entry.split(separator: "\0", maxSplits: 1)
            guard fields.count == 2, let separator = fields[1].range(of: ": "), fields[1][separator.upperBound...] == name else { return nil }
            return String(fields[0])
        }
        guard matching.count <= 1 else { throw BranchSwitchError.review }
        return matching.first
    }

    private func verifyIdentity(_ path: String) throws {
        for variable in ["GIT_AUTHOR_IDENT", "GIT_COMMITTER_IDENT"] {
            let value = try self.git(path, ["var", variable])
            guard let start = value.lastIndex(of: "<"), let end = value[start...].firstIndex(of: ">"),
                  !value[..<start].trimmingCharacters(in: .whitespaces).isEmpty,
                  !value[value.index(after: start)..<end].trimmingCharacters(in: .whitespaces).isEmpty else { throw BranchSwitchError.identity }
        }
    }
    private func commandError(_ output: String) -> BranchSwitchError {
        BranchSwitchError.isIdentityDiagnostic(output) ? .identity : .command(self.diagnostic(output))
    }
    private func verifySource(_ op: BranchSwitchOperation) throws {
        guard try self.git(op.source.path, ["symbolic-ref", "--short", "HEAD"]) == op.source.branch,
              try self.git(op.source.path, ["rev-parse", "HEAD"]) == op.source.commit else { throw BranchSwitchError.context }
        guard try !self.hasOperation(op.source.path), try self.conflicts(op.source.path).isEmpty else { throw BranchSwitchError.operation }
    }
    private func verifyDestination(_ op: BranchSwitchOperation) throws {
        guard try self.git(op.source.path, ["symbolic-ref", "--short", "HEAD"]) == op.target,
              try self.git(op.source.path, ["rev-parse", "HEAD"]) == op.resultSHA,
              try !self.hasOperation(op.source.path), try self.conflicts(op.source.path).isEmpty else { throw BranchSwitchError.review }
    }
    private func verifyUnoccupied(_ op: BranchSwitchOperation) throws {
        let worktrees = try self.git(op.source.path, ["worktree", "list", "--porcelain"])
        guard !worktrees.split(separator: "\n").contains(Substring("branch refs/heads/" + op.target)) else { throw BranchSwitchError.occupied }
    }
    private func hasOperation(_ path: String) throws -> Bool {
        try ["MERGE_HEAD", "rebase-merge", "rebase-apply", "CHERRY_PICK_HEAD", "REVERT_HEAD", "sequencer"].contains { marker in
            let value = try self.git(path, ["rev-parse", "--git-path", marker], cancellable: false)
            return FileManager.default.fileExists(atPath: URL(fileURLWithPath: value, relativeTo: URL(fileURLWithPath: path, isDirectory: true)).path)
        }
    }
    private func conflicts(_ path: String) throws -> [String] {
        try self.git(path, ["diff", "--name-only", "--diff-filter=U", "-z"], cancellable: false).split(separator: "\0").map(String.init)
    }
    private func isAncestor(_ ancestor: String, _ descendant: String, path: String) throws -> Bool {
        let result = self.capture(path, ["merge-base", "--is-ancestor", ancestor, descendant])
        guard result.0 == 0 || result.0 == 1 else { throw self.commandError(result.1) }
        return result.0 == 0
    }
    private func removeWorktree(_ op: BranchSwitchOperation) throws {
        guard let path = op.worktree, FileManager.default.fileExists(atPath: path) else { return }
        try self.git(op.source.path, ["worktree", "remove", path], timeout: 30, cancellable: false)
    }

    /// A completed rebase can leave its result reachable only from the detached worktree.
    private func removeRecoveryWorktree(_ op: inout BranchSwitchOperation) throws {
        guard let path = op.worktree else { return }
        let backup = "refs/mimic/rebase-recovery/" + op.id.uuidString
        if try self.optionalGit(op.source.path, ["rev-parse", "--verify", "--quiet", backup]) != nil {
            op.rebaseBackupRef = backup
        }
        guard FileManager.default.fileExists(atPath: path) else { return }
        guard let common = GitRepositoryIdentity.commonDirectory(for: op.source.path),
              GitRepositoryIdentity.commonDirectory(for: path) == common else { throw BranchSwitchError.review }
        let head = try self.git(path, ["rev-parse", "--verify", "HEAD"], cancellable: false)
        let containingRef = try self.git(op.source.path, ["for-each-ref", "--count=1", "--format=%(refname)", "--contains", head], cancellable: false)
        if containingRef.isEmpty {
            try self.git(op.source.path, ["update-ref", backup, head, ""], cancellable: false)
            op.rebaseBackupRef = backup
        }
        guard try self.git(path, ["rev-parse", "--verify", "HEAD"], cancellable: false) == head else { throw BranchSwitchError.review }
        try self.removeWorktree(op)
    }
    private func diagnostic(_ value: String) -> String { DiagnosticText.bounded(DiagnosticText.clean(value), limit: 16 * 1024).text }
    private func capture(_ path: String, _ arguments: [String], timeout: TimeInterval = 15, cancellable: Bool = true) -> (Int32, String) {
        let environment = ProcessInfo.processInfo.environment.merging(["GIT_TERMINAL_PROMPT": "0", "GIT_EDITOR": "/usr/bin/true", "GIT_SEQUENCE_EDITOR": "/usr/bin/true", "LC_ALL": "en_US.UTF-8"]) { _, new in new }
        return BranchGitProcess.capture("/usr/bin/git", ["-C", path] + arguments, directory: path, environment: environment, timeout: timeout, cancellable: cancellable)
    }
    private func optionalGit(_ path: String, _ arguments: [String]) throws -> String? {
        let result = self.capture(path, arguments)
        if result.0 == 1 || result.0 == 128 { return nil }
        guard result.0 == 0 else { throw self.commandError(result.1) }
        return result.1.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    @discardableResult private func git(_ path: String, _ arguments: [String], timeout: TimeInterval = 15, cancellable: Bool = true) throws -> String {
        let result = self.capture(path, arguments, timeout: timeout, cancellable: cancellable)
        guard result.0 == 0 else {
            if Task.isCancelled && cancellable { throw CancellationError() }
            throw self.commandError(result.1)
        }
        return result.1.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
