//
//  CIRepairGit.swift
//  MimicCore
//
//  Created by Василий Маслов on 29.10.2026.
import Foundation

/// Owns only detached repair worktrees. Original branches, indexes and user files are never changed.
public actor CIRepairGit {
    public init() { }
    private func capture(_ path: String, _ arguments: [String], timeout: TimeInterval = 30) -> (Int32, String) {
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_TERMINAL_PROMPT"] = "0"; environment["GCM_INTERACTIVE"] = "never"
        return BranchGitProcess.capture("/usr/bin/git", ["-C", path] + arguments, directory: nil, environment: environment, timeout: timeout)
    }
    private func git(_ path: String, _ arguments: [String], timeout: TimeInterval = 30) throws -> String {
        let result = capture(path, arguments, timeout: timeout)
        guard result.0 == 0 else { throw CIRepairError.git(DiagnosticText.bounded(DiagnosticText.clean(result.1), limit: 2048).text) }
        return result.1.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private func source(_ session: CIRepairSession) throws -> (CISourceBranch, String) {
        guard session.mode == .repairAndPush, let source = session.source, let path = session.worktree,
              source.branch != "HEAD", !source.repositoryURL.hasPrefix("-"), !source.repositoryURL.contains("\n"),
              source.headSHA.range(of: "^[0-9a-f]{40,64}$", options: .regularExpression) != nil,
              capture(session.snapshot.project.path, ["check-ref-format", "refs/heads/" + source.branch]).0 == 0 else { throw CIRepairError.context }
        return (source, path)
    }
    public func remoteHead(_ source: CISourceBranch, checkout: String) throws -> String {
        let result = try git(checkout, ["ls-remote", "--heads", "--", source.repositoryURL, "refs/heads/" + source.branch], timeout: 60)
        let rows = result.split(separator: "\n").filter { !$0.isEmpty }
        guard rows.count == 1, let row = rows.first else { throw CIRepairError.sourceBranchUnavailable }
        let parts = row.split(separator: "\t")
        guard parts.count == 2, parts[1] == "refs/heads/" + source.branch else { throw CIRepairError.context }
        return String(parts[0])
    }
    public func prepare(_ session: CIRepairSession) throws {
        let (source, path) = try self.source(session)
        let remote = try remoteHead(source, checkout: session.snapshot.project.path)
        guard remote == source.headSHA || session.commitSHA == remote else { throw CIRepairError.remoteChanged }
        if FileManager.default.fileExists(atPath: path) {
            guard GitRepositoryIdentity.commonDirectory(for: path) == GitRepositoryIdentity.commonDirectory(for: session.snapshot.project.path),
                  capture(path, ["symbolic-ref", "-q", "HEAD"]).0 != 0 else { throw CIRepairError.context }
            let head = try git(path, ["rev-parse", "HEAD"])
            if head != (session.commitSHA ?? source.headSHA) {
                guard try git(path, ["rev-parse", "HEAD^"]) == source.headSHA,
                      try git(path, ["log", "-1", "--format=%B"]).contains("Mimic-CI-Repair: " + session.id.uuidString) else { throw CIRepairError.context }
            }
            return
        }
        _ = try git(session.snapshot.project.path, ["fetch", "--no-tags", "--no-recurse-submodules", "--", source.repositoryURL, "refs/heads/" + source.branch], timeout: 120)
        guard try git(session.snapshot.project.path, ["rev-parse", "FETCH_HEAD"]) == source.headSHA else { throw CIRepairError.remoteChanged }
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
        let (_, path) = try source(session)
        guard GitRepositoryIdentity.commonDirectory(for: path) == GitRepositoryIdentity.commonDirectory(for: session.snapshot.project.path), capture(path, ["symbolic-ref", "-q", "HEAD"]).0 != 0 else { throw CIRepairError.context }
        _ = try git(path, ["add", "--all"])
        return try git(path, ["write-tree"])
    }
    public func commit(_ session: CIRepairSession) throws -> String? {
        let (source, path) = try self.source(session)
        let tree = try self.tree(session)
        guard tree == session.verifiedTree else { throw CIRepairError.inputsChanged }
        let head = try git(path, ["rev-parse", "HEAD"])
        if head != source.headSHA {
            // Recover a commit created before the journal write without creating another commit.
            guard try git(path, ["rev-parse", "HEAD^"]) == source.headSHA,
                  try git(path, ["log", "-1", "--format=%B"]).contains("Mimic-CI-Repair: " + session.id.uuidString),
                  try git(path, ["rev-parse", "HEAD^{tree}"]) == tree else { throw CIRepairError.context }
            _ = try git(path, ["update-ref", "refs/mimic/ci-repair/" + session.id.uuidString, head])
            return head
        }
        if try git(path, ["rev-parse", "HEAD^{tree}"]) == tree { return nil }
        _ = try git(path, ["commit", "-m", "Fix selected CI checks\n\nMimic-CI-Repair: " + session.id.uuidString], timeout: 60)
        let commit = try git(path, ["rev-parse", "HEAD"])
        guard try git(path, ["rev-parse", "HEAD^{tree}"]) == tree, try git(path, ["rev-parse", "HEAD^"]) == source.headSHA,
              try git(path, ["status", "--porcelain=v1", "-z"]).isEmpty else { throw CIRepairError.inputsChanged }
        _ = try git(path, ["update-ref", "refs/mimic/ci-repair/" + session.id.uuidString, commit])
        return commit
    }
    public func push(_ session: CIRepairSession) throws {
        let (source, path) = try self.source(session)
        guard let commit = session.commitSHA, try git(path, ["rev-parse", "HEAD"]) == commit,
              try git(path, ["rev-parse", "HEAD^{tree}"]) == session.verifiedTree,
              try git(path, ["status", "--porcelain=v1", "-z"]).isEmpty else { throw CIRepairError.inputsChanged }
        let before = try remoteHead(source, checkout: path)
        if before == commit { return }
        guard before == source.headSHA else { throw CIRepairError.remoteChanged }
        let result = capture(path, ["push", "--porcelain", "--", source.repositoryURL, commit + ":refs/heads/" + source.branch], timeout: 120)
        // Even a timed-out reply may follow an accepted push. Always observe before any retry.
        if try remoteHead(source, checkout: path) == commit { return }
        throw CIRepairError.git(DiagnosticText.bounded(DiagnosticText.clean(result.1), limit: 2048).text)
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
}

public enum CIRepairError: Error, LocalizedError, Sendable {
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
