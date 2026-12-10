//
//  CIRepairGit.swift
//  MimicCore
//
//  Created by Василий Маслов on 29.10.2026.
import Foundation

/// Owns only detached repair worktrees. Original branches, indexes and user files are never changed.
public actor CIRepairGit {
    private let beforePush: (@Sendable () throws -> Void)?

    public init() { beforePush = nil }
    init(beforePush: @escaping @Sendable () throws -> Void) { self.beforePush = beforePush }

    private func capture(_ path: String, _ arguments: [String], timeout: TimeInterval = 30, index: String? = nil) -> (Int32, String) {
        var environment = ProcessInfo.processInfo.environment
        for key in ["GIT_DIR", "GIT_COMMON_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES"] {
            environment[key] = nil
        }
        environment["GIT_INDEX_FILE"] = index
        environment["GIT_TERMINAL_PROMPT"] = "0"; environment["GCM_INTERACTIVE"] = "never"
        return BranchGitProcess.capture("/usr/bin/git", ["--no-replace-objects", "-C", path] + arguments, directory: nil, environment: environment, timeout: timeout)
    }
    private func git(_ path: String, _ arguments: [String], timeout: TimeInterval = 30, index: String? = nil) throws -> String {
        let result = capture(path, arguments, timeout: timeout, index: index)
        guard result.0 == 0 else { throw CIRepairError.git(DiagnosticText.bounded(DiagnosticText.clean(result.1), limit: 2048).text) }
        return result.1.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private func source(_ session: CIRepairSession) throws -> (CISourceBranch, String) {
        guard session.mode == .repairAndPush, let source = session.source, let path = session.worktree,
              source.branch != "HEAD", !source.branch.contains("\0"), !source.repositoryURL.hasPrefix("-"),
              !source.repositoryURL.contains("\n"), !source.repositoryURL.contains("\0"),
              source.headSHA.range(of: "^([0-9a-f]{40}|[0-9a-f]{64})$", options: .regularExpression) != nil,
              capture(session.snapshot.project.path, ["check-ref-format", "refs/heads/" + source.branch]).0 == 0 else { throw CIRepairError.context }
        return (source, path)
    }

    public func remoteHead(_ source: CISourceBranch, checkout: String) throws -> String {
        try withPinnedRemote(checkout: checkout) { remote in try remote.head(source) }
    }

    public func prepare(_ session: CIRepairSession) throws {
        let (source, path) = try self.source(session)
        let checkout = session.snapshot.project.path
        let exists = FileManager.default.fileExists(atPath: path)
        try withPinnedRemote(checkout: checkout) { remote in
            let head = try remote.head(source)
            guard head == source.headSHA || session.commitSHA == head else { throw CIRepairError.remoteChanged }
            if !exists {
                _ = try remote.git(["fetch", "--no-tags", "--no-recurse-submodules", "--", source.repositoryURL, "refs/heads/" + source.branch], timeout: 120)
                guard try remote.git(["rev-parse", "FETCH_HEAD"]) == source.headSHA else { throw CIRepairError.remoteChanged }
            }
        }
        if exists {
            guard GitRepositoryIdentity.commonDirectory(for: path) == GitRepositoryIdentity.commonDirectory(for: session.snapshot.project.path),
                  capture(path, ["symbolic-ref", "-q", "HEAD"]).0 != 0 else { throw CIRepairError.context }
            let head = try git(path, ["rev-parse", "HEAD"])
            if head != (session.commitSHA ?? source.headSHA) {
                guard try git(path, ["rev-parse", "HEAD^"]) == source.headSHA,
                      try git(path, ["log", "-1", "--format=%B"]).contains("Mimic-CI-Repair: " + session.id.uuidString) else { throw CIRepairError.context }
            }
            return
        }
        _ = try git(session.snapshot.project.path, ["worktree", "add", "--detach", path, source.headSHA], timeout: 60)
        _ = try git(path, ["update-ref", "refs/mimic/ci-repair/" + session.id.uuidString, source.headSHA])
    }
    /// Analysis reproduces the pipeline revision and never receives publication authority.
    public func prepareAnalysis(_ session: CIRepairSession) throws {
        guard session.mode == .analyze, let path = session.worktree, let sha = session.snapshot.summary.sha,
              sha.range(of: "^[0-9a-f]{40,64}$", options: .regularExpression) != nil else { throw CIRepairError.context }
        if !FileManager.default.fileExists(atPath: path) {
            if capture(session.snapshot.project.path, ["cat-file", "-e", sha + "^{commit}"]).0 != 0 {
                _ = try git(session.snapshot.project.path, ["fetch", "--no-tags", "--no-recurse-submodules", "origin", sha], timeout: 120)
                guard try git(session.snapshot.project.path, ["rev-parse", "FETCH_HEAD"]) == sha else { throw CIRepairError.context }
            }
            _ = try git(session.snapshot.project.path, ["worktree", "add", "--detach", path, sha], timeout: 60)
        }
        guard GitRepositoryIdentity.commonDirectory(for: path) == GitRepositoryIdentity.commonDirectory(for: session.snapshot.project.path),
              capture(path, ["symbolic-ref", "-q", "HEAD"]).0 != 0, try git(path, ["rev-parse", "HEAD"]) == sha,
              try git(path, ["status", "--porcelain=v1", "-z"]).isEmpty else { throw CIRepairError.context }
    }
    public func cleanupAnalysis(_ session: CIRepairSession) throws {
        try prepareAnalysis(session)
        _ = try git(session.snapshot.project.path, ["worktree", "remove", session.worktree!], timeout: 60)
    }
    public func tree(_ session: CIRepairSession) throws -> String {
        let (_, path) = try repairWorktree(session)
        return try snapshotTree(path: path)
    }

    private func repairWorktree(_ session: CIRepairSession) throws -> (CISourceBranch, String) {
        let (source, path) = try source(session)
        guard let common = GitRepositoryIdentity.commonDirectory(for: path),
              common == GitRepositoryIdentity.commonDirectory(for: session.snapshot.project.path),
              capture(path, ["symbolic-ref", "-q", "HEAD"]).0 == 1 else { throw CIRepairError.context }
        return (source, path)
    }

    /// Build proof from a disposable index. Git applies the same clean rules as for a real commit.
    package func publicationFingerprint(_ session: CIRepairSession, mapping: CILocalJob) throws -> String {
        let (_, path) = try repairWorktree(session)
        let candidate = try snapshotTree(path: path)
        return try mapping.fingerprint(treeEntries: publicationEntries(tree: candidate, path: path))
    }

    /// Verify the immutable tree that will be committed, even if the worktree changes during publication.
    package func verifiedPublicationTree(_ session: CIRepairSession) throws -> String {
        let required = try session.selectedJobs.filter { !session.skippedJobs.contains($0.id) }.map { job in
            guard let mapping = session.mappings.first(where: { $0.name == job.name }),
                  let proof = session.verifications.first(where: { $0.jobID == job.id }),
                  let treeProof = proof.publicationFingerprint else { throw CIRepairError.verificationRequired }
            return (mapping, proof.fingerprint, treeProof)
        }
        let (_, path) = try repairWorktree(session)
        let candidate = try snapshotTree(path: path)
        let entries = try publicationEntries(tree: candidate, path: path)
        for (mapping, workingProof, treeProof) in required {
            guard try mapping.fingerprint(treeEntries: entries) == treeProof,
                  try mapping.fingerprint(path: path) == workingProof else {
                throw CIRepairError.verificationRequired
            }
        }
        return candidate
    }

    private func snapshotTree(path: String) throws -> String {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("MimicCIIndex-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        let index = scratch.appendingPathComponent("index")
        let current = try git(path, ["rev-parse", "--path-format=absolute", "--git-path", "index"])
        if FileManager.default.fileExists(atPath: current) {
            try FileManager.default.copyItem(at: URL(fileURLWithPath: current), to: index)
        } else {
            _ = try git(path, ["read-tree", "HEAD"], index: index.path)
        }
        _ = try git(path, ["add", "--all"], index: index.path)
        return try git(path, ["write-tree"], index: index.path)
    }

    private func publicationEntries(tree: String, path: String) throws -> [SourceEntry] {
        let limit = 16 * 1024 * 1024
        let result = ReadOnlyProcess.capture("/usr/bin/git", ["--no-replace-objects", "-C", path, "ls-tree", "-r", "-z", tree],
                                             environment: [:], timeout: 15, maximumBytes: limit)
        guard result.0 == 0, result.1.isEmpty || result.1.hasSuffix("\0"), result.1.utf8.count < limit else {
            throw BuildError.sourceUnavailable
        }
        let rows = result.1.split(separator: "\0")
        guard rows.count <= 100_000 else { throw BuildError.sourceUnavailable }
        return try rows.map { row in
            let parts = row.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { throw BuildError.sourceUnavailable }
            let metadata = parts[0].split(separator: " ")
            guard metadata.count == 3, let mode = Int(metadata[0]) else { throw BuildError.sourceUnavailable }
            let kind: String
            switch (mode, metadata[1]) {
            case (100644, "blob"), (100755, "blob"): kind = "file"
            case (120000, "blob"): kind = "symlink"
            case (160000, "commit"): kind = "gitlink"
            default: throw BuildError.sourceUnavailable
            }
            return SourceEntry(path: String(parts[1]), kind: kind, mode: mode, digest: String(metadata[2]))
        }.sorted { $0.path < $1.path }
    }
    public func commit(_ session: CIRepairSession) throws -> String? {
        let (source, path) = try repairWorktree(session)
        let tree = try snapshotTree(path: path)
        guard tree == session.verifiedTree else { throw CIRepairError.inputsChanged }
        let head = try git(path, ["rev-parse", "HEAD"])
        if head != source.headSHA {
            // Recover a commit created before the journal write without creating another commit.
            guard try git(path, ["rev-parse", "HEAD^"]) == source.headSHA,
                  try git(path, ["log", "-1", "--format=%B"]).contains("Mimic-CI-Repair: " + session.id.uuidString),
                  try git(path, ["rev-parse", "HEAD^{tree}"]) == tree else { throw CIRepairError.context }
            _ = try git(path, ["read-tree", tree])
            _ = try git(path, ["update-ref", "refs/mimic/ci-repair/" + session.id.uuidString, head])
            return head
        }
        if try git(path, ["rev-parse", "HEAD^{tree}"]) == tree { return nil }
        // Commit the verified object directly. A concurrent stage cannot substitute a different tree.
        let signing = capture(path, ["config", "--bool", "--get", "commit.gpgSign"])
        guard signing.0 == 0 || signing.0 == 1 else { throw CIRepairError.context }
        let signature = signing.0 == 0 && signing.1.trimmingCharacters(in: .whitespacesAndNewlines) == "true" ? ["-S"] : []
        let commit = try git(path, ["commit-tree"] + signature + [tree, "-p", head, "-m",
                             "Исправить выбранные проверки CI\n\nMimic-CI-Repair: " + session.id.uuidString], timeout: 60)
        _ = try git(path, ["update-ref", "--no-deref", "HEAD", commit, head])
        _ = try git(path, ["read-tree", tree])
        _ = try git(path, ["update-ref", "refs/mimic/ci-repair/" + session.id.uuidString, commit])
        return commit
    }
    public func push(_ session: CIRepairSession) throws {
        let (source, path) = try repairWorktree(session)
        guard let commit = session.commitSHA, try git(path, ["rev-parse", "HEAD"]) == commit,
              try git(path, ["rev-parse", "HEAD^{tree}"]) == session.verifiedTree,
              try git(path, ["rev-list", "--parents", "-n", "1", commit]) == commit + " " + source.headSHA,
              try git(path, ["status", "--porcelain=v1", "-z"]).isEmpty else { throw CIRepairError.inputsChanged }
        try withPinnedRemote(checkout: path) { remote in
            let before = try remote.head(source)
            if before == commit { return }
            guard before == source.headSHA else { throw CIRepairError.remoteChanged }
            try beforePush?()
            let result = try remote.push(source, commit: commit)
            // A timed-out reply may follow an accepted push. Observe the same endpoint before allowing a retry.
            let after = try remote.head(source)
            if after == commit { return }
            if after != source.headSHA || result.1.contains(PinnedRemote.leaseRejected) { throw CIRepairError.remoteChanged }
            throw CIRepairError.git(DiagnosticText.bounded(DiagnosticText.clean(result.1), limit: 2048).text)
        }
    }
    public func cleanup(_ session: CIRepairSession) throws {
        let (source, path) = try self.source(session)
        let commit = session.commitSHA ?? source.headSHA
        guard try git(path, ["rev-parse", "refs/mimic/ci-repair/" + session.id.uuidString]) == commit,
              try git(path, ["status", "--porcelain=v1", "-z"]).isEmpty else { throw CIRepairError.inputsChanged }
        _ = try git(session.snapshot.project.path, ["worktree", "remove", path], timeout: 60)
        let inventory = try git(session.snapshot.project.path, ["worktree", "list", "--porcelain"])
        guard !inventory.components(separatedBy: "\n").contains("worktree " + path) else { throw CIRepairError.context }
    }

    // MARK: - Pinned remote transport

    private func withPinnedRemote<T>(checkout: String, _ operation: (PinnedRemote) throws -> T) throws -> T {
        let format = try git(checkout, ["rev-parse", "--show-object-format"])
        guard let common = GitRepositoryIdentity.commonDirectory(for: checkout), ["sha1", "sha256"].contains(format) else {
            throw CIRepairError.context
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MimicCITransport-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        let initResult = BranchGitProcess.capture("/usr/bin/git", ["init", "--quiet", "--bare", "--template=", "--object-format=" + format],
                                                  directory: directory.path, environment: environment, timeout: 5)
        guard initResult.0 == 0 else { throw CIRepairError.context }

        // Reuse authentication and TLS settings without importing URL rewrites, Git hooks or push configuration.
        let settings = ReadOnlyProcess.capture("/usr/bin/git", ["-C", checkout, "config", "--null", "--includes", "--get-regexp", "^(credential|http)\\."],
                                               environment: environment, timeout: 5, maximumBytes: 64 * 1024)
        guard settings.0 == 0 || settings.0 == 1 else { throw CIRepairError.context }
        var count = 0
        if settings.0 == 0 {
            for setting in settings.1.split(separator: "\0") {
                let pair = setting.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                guard let key = pair.first, key.hasPrefix("credential.") || key.hasPrefix("http."),
                      !key.lowercased().hasSuffix(".followredirects") else { continue }
                environment["GIT_CONFIG_KEY_\(count)"] = String(key)
                environment["GIT_CONFIG_VALUE_\(count)"] = pair.count == 2 ? String(pair[1]) : "true"
                count += 1
            }
        }
        environment["GIT_CONFIG_COUNT"] = String(count)
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["GIT_OBJECT_DIRECTORY"] = URL(fileURLWithPath: common).appendingPathComponent("objects").path
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GCM_INTERACTIVE"] = "never"
        environment["GIT_ALLOW_PROTOCOL"] = "https:ssh:file"
        return try operation(.init(directory: directory, environment: environment))
    }

    private struct PinnedRemote {
        static let leaseRejected = "Mimic CI repair: unexpected advertised update."
        let directory: URL
        let environment: [String: String]

        private func capture(_ arguments: [String], timeout: TimeInterval, overrides: [String: String] = [:]) -> (Int32, String) {
            BranchGitProcess.capture("/usr/bin/git", ["-c", "http.followRedirects=false"] + arguments,
                                     directory: directory.path, environment: environment.merging(overrides) { _, value in value }, timeout: timeout)
        }

        func git(_ arguments: [String], timeout: TimeInterval = 30) throws -> String {
            let result = capture(arguments, timeout: timeout)
            guard result.0 == 0 else { throw CIRepairError.git(DiagnosticText.bounded(DiagnosticText.clean(result.1), limit: 2048).text) }
            return result.1.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func head(_ source: CISourceBranch) throws -> String {
            let ref = "refs/heads/" + source.branch
            let result = try git(["ls-remote", "--heads", "--", source.repositoryURL, ref], timeout: 60)
            let rows = result.split(separator: "\n")
            guard rows.count == 1, let row = rows.first else { throw CIRepairError.sourceBranchUnavailable }
            let parts = row.split(separator: "\t")
            guard parts.count == 2, parts[1] == ref else { throw CIRepairError.context }
            return String(parts[0])
        }

        /// The hook checks the old SHA advertised for this push. Receive-pack then compares that same
        /// old SHA atomically when updating the ref. Git's ordinary fast-forward checks still apply.
        func push(_ source: CISourceBranch, commit: String) throws -> (Int32, String) {
            let ref = "refs/heads/" + source.branch
            let hook = directory.appendingPathComponent("pre-push")
            let body = """
                #!/bin/sh
                reject() { printf '%s\\n' '\(Self.leaseRejected)' >&2; exit 1; }
                IFS=' ' read -r local_ref local_sha remote_ref remote_sha extra || exit 0
                [ "$local_sha" = "$MIMIC_CI_NEW_SHA" ] && [ "$remote_ref" = "$MIMIC_CI_REF" ] &&
                  [ "$remote_sha" = "$MIMIC_CI_OLD_SHA" ] && [ -z "$extra" ] || reject
                if IFS= read -r extra; then reject; fi
                """
            try body.write(to: hook, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook.path)
            return capture(["-c", "core.hooksPath=" + directory.path, "push", "--porcelain", "--", source.repositoryURL, commit + ":" + ref],
                           timeout: 120, overrides: ["MIMIC_CI_REF": ref, "MIMIC_CI_OLD_SHA": source.headSHA, "MIMIC_CI_NEW_SHA": commit])
        }
    }
}

public enum CIRepairError: Error, LocalizedError, Equatable, Sendable {
    case context, sourceBranchUnavailable, remoteChanged, inputsChanged, verificationRequired, busy
    case git(String)
    public var code: String {
        switch self {
        case .context: "repairContextChanged"
        case .sourceBranchUnavailable: "sourceBranchUnavailable"
        case .remoteChanged: "remoteChanged"
        case .inputsChanged: "inputsChanged"
        case .verificationRequired: "verificationRequired"
        case .busy: "busy"
        case .git: "gitFailed"
        }
    }
    public var errorDescription: String? {
        switch self {
        case .context: "Контекст исправления изменился: проверьте владельца чата, профиль, выбранные jobs и рабочую копию."
        case .sourceBranchUnavailable: "Не удалось однозначно определить открытый MR и его source branch для выбранного pipeline."
        case .remoteChanged: "Source branch обновилась на сервере. Push остановлен; коммит, рабочая копия и результаты сохранены. Автоматический rebase или force-push не выполняется."
        case .inputsChanged: "После проверки изменились исходники или содержимое коммита. Нужна повторная проверка затронутых выбранных jobs."
        case .verificationRequired: "Для публикации не хватает полного подтверждённого локального прогона выбранных jobs на актуальных исходниках."
        case .busy: "Этап ещё выполняется. Дождитесь подтверждённого завершения текущей операции."
        case let .git(message): "Git не завершил операцию: " + message
        }
    }
}
