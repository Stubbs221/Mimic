//
//  MacroPreviewFixture.swift
//  Mimic
//
//  Created by Василий Маслов on 15.11.2026.

import Foundation
import MimicCore

/// A local repository pair kept across app restarts while its preview run can be recovered.
actor MacroPreviewFixture {
    struct PushReview: Codable, Sendable {
        let oldSHA: String
        let newSHA: String
    }

    enum RebaseResult {
        case completed
        case demoConflict
        case conflict(baseSHA: String)
    }

    enum Failure: LocalizedError {
        case git(String)
        case invalidRebase
        case localChanged
        case remoteChanged(PushReview)
        case remoteMissing
        case missingFixture
        case sourceChanged
        case invalidRemote
        case remoteBeforeJenkins

        var errorDescription: String? {
            switch self {
            case .git(let detail): "Ошибка тестового Git: " + detail
            case .invalidRebase: "Не удалось проверить результат rebase."
            case .localChanged: "Локальный SHA изменился. Push отменён."
            case .remoteChanged: "Удалённая ветка изменилась. Подтвердите push заново."
            case .remoteMissing: "Удалённая ветка удалена. Push отменён."
            case .missingFixture: "Тестовые репозитории этого запуска недоступны."
            case .sourceChanged: "Для запуска нужна чистая рабочая ветка с локальной ссылкой origin/develop. Обновите checkout и откройте обзор снова."
            case .invalidRemote: "Push требует origin, связанный с GitLab-проектом доверенного профиля."
            case .remoteBeforeJenkins: "Удалённый SHA отличается от SHA макроса. Задание Jenkins не отправлено."
            }
        }
    }

    static let branch = "feature/ui-smoke"
    static let simulatedJenkinsURL = URL(string: "https://jenkins.example.invalid/job/ios-ui-tests/42/")
    static let conflictFile = "shared.txt"
    let checkout: URL
    private let branch: String
    private var featureRef: String { "refs/heads/" + self.branch }
    private let root: URL
    private let remote: URL
    let publishingRemote: String?
    private var upstream: String?
    private var pushedSHA: String?
    private var synthetic = false

    init(root: URL, branch: String = MacroPreviewFixture.branch, pushedSHA: String? = nil, publishingRemote: String? = nil) {
        self.root = root
        self.checkout = root.appendingPathComponent("checkout", isDirectory: true)
        self.remote = root.appendingPathComponent("origin.git", isDirectory: true)
        self.branch = branch
        self.pushedSHA = pushedSHA
        self.publishingRemote = publishingRemote
    }

    func discard() { try? FileManager.default.removeItem(at: self.root) }

    /// The only network destination a macro can publish to is the profile's GitLab project.
    nonisolated static func profileRemote(source: ProjectContext, services: ProfileServices?) throws -> String {
        guard let services, let address = services.gitLabURL, let server = URL(string: address),
              let host = server.host?.lowercased(), let project = services.gitLabProject else { throw Failure.invalidRemote }
        let (code, output) = BranchGitProcess.capture("/usr/bin/git", ["remote", "get-url", "--push", "--all", "origin"],
                                                       directory: source.path, environment: nil, timeout: 2)
        let remotes = output.split(whereSeparator: \.isNewline)
        guard code == 0, remotes.count == 1, let first = remotes.first else { throw Failure.invalidRemote }
        let remote = String(first)
        guard !remote.contains(where: \.isWhitespace) else { throw Failure.invalidRemote }
        let path: String
        if remote.hasPrefix("git@" + host + ":") {
            path = String(remote.dropFirst(host.count + 5))
        } else {
            guard let url = URLComponents(string: remote), url.host?.lowercased() == host,
                  url.query == nil, url.fragment == nil, url.password == nil else { throw Failure.invalidRemote }
            switch url.scheme {
            case "https":
                guard url.user == nil, (url.port ?? 443) == (server.port ?? 443) else { throw Failure.invalidRemote }
            case "ssh":
                guard url.user == "git" else { throw Failure.invalidRemote }
            default: throw Failure.invalidRemote
            }
            path = url.path
        }
        let repo = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard repo == project || repo == project + ".git" else { throw Failure.invalidRemote }
        return remote
    }

    // MARK: - Repository setup and rebase

    func prepare(conflict: Bool, source: ProjectContext? = nil) throws {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try self.git(["init", "--template=", "--bare", "--initial-branch=develop", self.remote.path])
        try self.git(["init", "--template=", "--initial-branch=develop", self.checkout.path])
        try self.git(["remote", "add", "origin", self.remote.path], atCheckout: true)
        if let source {
            try self.prepareSource(source)
            return
        }
        self.synthetic = true
        try self.commit("Базовый коммит", file: Self.conflictFile, contents: "base\n")
        try self.git(["switch", "-c", self.branch], atCheckout: true)
        try self.commit("Изменение в рабочей ветке", file: Self.conflictFile, contents: "feature\n")
        try self.git(["push", self.remote.path, "HEAD:" + self.featureRef], atCheckout: true)
        try self.git(["switch", "develop"], atCheckout: true)
        try self.commit("Изменение в develop", file: conflict ? Self.conflictFile : "develop.txt", contents: "develop\n")
        try self.git(["push", self.remote.path, "HEAD:refs/heads/develop"], atCheckout: true)
        try self.git(["switch", self.branch], atCheckout: true)
        try self.git(["fetch", "--no-tags", self.remote.path, "refs/heads/develop:refs/remotes/origin/develop"], atCheckout: true)
    }

    /// Copy reviewed commits from the project without contacting its remote or writing to its checkout.
    private func prepareSource(_ source: ProjectContext) throws {
        let prefix = ["-C", source.path]
        let topLevel = try self.git(prefix + ["rev-parse", "--show-toplevel"])
        guard source.branch != "develop",
              try self.git(["check-ref-format", self.featureRef]) == "",
              Self.sameDirectory(topLevel, source.path),
              try self.git(prefix + ["symbolic-ref", "--short", "HEAD"]) == source.branch,
              try self.git(prefix + ["rev-parse", "HEAD"]) == source.commit,
              try self.git(prefix + ["--no-optional-locks", "status", "--porcelain"]).isEmpty,
              let base = try? self.git(prefix + ["rev-parse", "--verify", "refs/remotes/origin/develop^{commit}"]) else {
            throw Failure.sourceChanged
        }
        try self.git(["fetch", "--no-tags", "--no-recurse-submodules", "--", source.path,
                      source.commit + ":" + self.featureRef,
                      base + ":refs/remotes/origin/develop"], atCheckout: true)
        try self.git(["switch", "--", self.branch], atCheckout: true)
        try self.git(["push", self.remote.path, self.featureRef + ":" + self.featureRef,
                      "refs/remotes/origin/develop:refs/heads/develop"], atCheckout: true)
    }

    /// Git and Foundation can spell the same inode differently, for example /tmp and /private/tmp.
    private static func sameDirectory(_ first: String, _ second: String) -> Bool {
        let manager = FileManager.default
        guard let left = try? manager.attributesOfItem(atPath: first),
              let right = try? manager.attributesOfItem(atPath: second),
              let device = left[.systemNumber] as? NSNumber,
              let inode = left[.systemFileNumber] as? NSNumber else { return false }
        return device == right[.systemNumber] as? NSNumber && inode == right[.systemFileNumber] as? NSNumber
    }

    /// A conflict pauses only when Git still owns a rebase with unmerged paths.
    func rebase() throws -> RebaseResult {
        guard try self.git(["status", "--porcelain"], atCheckout: true).isEmpty else { throw Failure.invalidRebase }
        let base = try self.git(["rev-parse", "--verify", "refs/remotes/origin/develop"], atCheckout: true)
        self.upstream = base
        do {
            try self.git(["rebase", "--no-autostash", "--no-update-refs", base], atCheckout: true)
        } catch let error as Failure {
            guard Self.hasRebase(at: checkout),
                  try !self.git(["diff", "--name-only", "--diff-filter=U"], atCheckout: true).isEmpty else { throw error }
            return self.synthetic ? .demoConflict : .conflict(baseSHA: base)
        }
        try self.verifyRebase()
        return .completed
    }

    /// Stands in for an agent's edit on this fixture. Git, not the selected agent label, proves completion.
    func resolveDemoConflict() throws {
        guard self.synthetic,
              try self.git(["diff", "--name-only", "--diff-filter=U"], atCheckout: true) == Self.conflictFile else {
            throw Failure.invalidRebase
        }
        try self.write("develop\nfeature\n", to: self.checkout.appendingPathComponent(Self.conflictFile))
        try self.git(["add", "--", Self.conflictFile], atCheckout: true)
        try self.git(["rebase", "--continue"], atCheckout: true)
        try self.verifyRebase()
    }

    nonisolated static func hasRebase(at checkout: URL) -> Bool {
        let git = checkout.appendingPathComponent(".git")
        return ["rebase-merge", "rebase-apply"].contains {
            FileManager.default.fileExists(atPath: git.appendingPathComponent($0).path)
        }
    }

    /// External edits never authorize Bootstrap until Git has finished on the original branch and base.
    func checkConflictResolution(baseSHA: String) throws -> Bool {
        try self.validateRepositories()
        guard !Self.hasRebase(at: checkout) else { return false }
        self.upstream = baseSHA
        try self.verifyRebase()
        return true
    }

    private func verifyRebase() throws {
        guard let upstream = self.upstream,
              try self.git(["symbolic-ref", "--short", "HEAD"], atCheckout: true) == self.branch,
              try self.git(["status", "--porcelain"], atCheckout: true).isEmpty else { throw Failure.invalidRebase }
        try self.git(["merge-base", "--is-ancestor", upstream, "HEAD"], atCheckout: true)
    }

    // MARK: - Simulated services and compare-and-swap push

    func bootstrap() throws {
        let sha = try self.head()
        try self.write(sha + "\n", to: self.root.appendingPathComponent("bootstrap.receipt"))
    }

    func bootstrapProject(source: ProjectContext) throws -> ProjectContext {
        try self.validateRepositories()
        guard try self.git(["symbolic-ref", "--short", "HEAD"], atCheckout: true) == self.branch else { throw Failure.localChanged }
        return ProjectContext(path: self.checkout.path, branch: self.branch, commit: try self.head(),
                              developerDirectory: source.developerDirectory, appleTarget: source.appleTarget)
    }

    func reviewPush() throws -> PushReview {
        PushReview(oldSHA: try self.remoteSHA(), newSHA: try self.head())
    }

    func verifyRemoteForJenkins() throws {
        try self.validateRepositories()
        let local = try self.head()
        guard self.pushedSHA == nil || self.pushedSHA == local, try self.remoteSHA() == local else { throw Failure.remoteBeforeJenkins }
    }

    /// A recorded intent never authorizes a retry. It only allows an observed matching ref to complete the step.
    func reconcilePush(_ previous: PushReview, wasSent: Bool) throws -> PushReview? {
        try self.validateRepositories()
        guard try self.head() == previous.newSHA else { throw Failure.localChanged }
        let actual = try self.remoteSHA()
        if wasSent, actual == previous.newSHA {
            self.pushedSHA = actual
            return nil
        }
        return PushReview(oldSHA: actual, newSHA: previous.newSHA)
    }

    /// Sends exactly the reviewed commit; the remote's atomic lease is authoritative even if it changes during push.
    func push(_ review: PushReview) throws {
        guard try self.head() == review.newSHA else { throw Failure.localChanged }
        let oldSHA = try self.remoteSHA()
        guard oldSHA == review.oldSHA else {
            throw Failure.remoteChanged(PushReview(oldSHA: oldSHA, newSHA: review.newSHA))
        }
        do {
            let args = ["push", "--force-with-lease=" + self.featureRef + ":" + review.oldSHA,
                        "--", self.publishingRemote ?? self.remote.path, review.newSHA + ":" + self.featureRef]
            if self.publishingRemote != nil { try self.remoteGit(args, timeout: 120) }
            else { try self.git(args, atCheckout: true) }
        } catch let error as Failure {
            let now = try self.remoteSHA()
            if now == review.newSHA { self.pushedSHA = now; return }
            if now != review.oldSHA {
                throw Failure.remoteChanged(PushReview(oldSHA: now, newSHA: review.newSHA))
            }
            throw error
        }
        self.pushedSHA = review.newSHA
    }

    func jenkins(plan: String, step: Int) throws {
        try self.validateRepositories()
        let sha = try self.pushedSHA ?? self.head()
        let url = self.root.appendingPathComponent("jenkins.receipt")
        let receipt = ["job": "ios-ui-tests", "plan": plan, "sha": sha, "step": String(step)]
        if FileManager.default.fileExists(atPath: url.path),
           try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url)) == receipt {
            return
        }
        if let pushedSHA {
            let now = try self.remoteSHA()
            guard now == pushedSHA else {
                throw Failure.remoteChanged(PushReview(oldSHA: now, newSHA: pushedSHA))
            }
        }
        try Task.checkCancellation()
        try JSONEncoder().encode(receipt).write(to: url, options: .atomic)
    }

    // MARK: - Fixture-only Git commands

    private func validateRepositories() throws {
        for url in [self.root, self.checkout, self.checkout.appendingPathComponent(".git"), self.remote, self.remote.appendingPathComponent("objects")] {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true else { throw Failure.missingFixture }
        }
    }

    private func commit(_ title: String, file: String, contents: String) throws {
        try self.write(contents, to: self.checkout.appendingPathComponent(file))
        try self.git(["add", "--", file], atCheckout: true)
        try self.git(["commit", "-m", title], atCheckout: true)
    }

    private func write(_ value: String, to url: URL) throws {
        try Task.checkCancellation()
        try value.write(to: url, atomically: true, encoding: .utf8)
    }

    private func head() throws -> String {
        try self.git(["rev-parse", "--verify", "HEAD"], atCheckout: true)
    }

    private func remoteSHA() throws -> String {
        let args = ["ls-remote", "--refs", "--", self.publishingRemote ?? self.remote.path, self.featureRef]
        let output = try self.publishingRemote == nil ? self.git(args, atCheckout: true) : self.remoteGit(args, timeout: 60)
        if output.isEmpty, self.publishingRemote != nil { return "" }
        let fields = output.split(whereSeparator: \.isWhitespace)
        guard fields.count == 2, fields[1] == self.featureRef,
              fields[0].range(of: "^([0-9a-f]{40}|[0-9a-f]{64})$", options: .regularExpression) != nil else { throw Failure.remoteMissing }
        return String(fields[0])
    }

    @discardableResult private func remoteGit(_ arguments: [String], timeout: TimeInterval) throws -> String {
        try Task.checkCancellation()
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GCM_INTERACTIVE"] = "never"
        environment["GIT_ALLOW_PROTOCOL"] = "https:ssh:file"
        let (code, output) = BranchGitProcess.capture("/usr/bin/git", ["-c", "core.hooksPath=/dev/null", "-c", "http.followRedirects=false"] + arguments,
                                                       directory: self.checkout.path, environment: environment, timeout: timeout)
        try Task.checkCancellation()
        guard code == 0 else { throw Failure.git("GitLab отклонил запрос или не ответил. Проверьте подключение к origin.") }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    private func git(_ arguments: [String], atCheckout: Bool = false) throws -> String {
        try Task.checkCancellation()
        let invocation = UUID().uuidString
        let output = self.root.appendingPathComponent(invocation + ".stdout")
        let diagnostics = self.root.appendingPathComponent(invocation + ".stderr")
        defer {
            try? FileManager.default.removeItem(at: output)
            try? FileManager.default.removeItem(at: diagnostics)
        }
        try Data().write(to: output)
        try Data().write(to: diagnostics)
        let writer = try FileHandle(forWritingTo: output)
        defer { try? writer.close() }
        let errorWriter = try FileHandle(forWritingTo: diagnostics)
        defer { try? errorWriter.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "core.hooksPath=/dev/null", "-c", "commit.gpgSign=false"] + arguments
        process.currentDirectoryURL = atCheckout ? self.checkout : self.root
        process.environment = [
            "PATH": "/usr/bin:/bin", "LC_ALL": "C", "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": "/dev/null", "XDG_CONFIG_HOME": self.root.path,
            "GIT_ALLOW_PROTOCOL": "file", "GIT_TERMINAL_PROMPT": "0",
            "GIT_EDITOR": "true", "GIT_SEQUENCE_EDITOR": "true",
            "GIT_AUTHOR_NAME": "Mimic Preview", "GIT_AUTHOR_EMAIL": "preview@example.invalid",
            "GIT_COMMITTER_NAME": "Mimic Preview", "GIT_COMMITTER_EMAIL": "preview@example.invalid"
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = writer
        process.standardError = errorWriter
        try process.run()
        process.waitUntilExit()
        try Task.checkCancellation()
        guard process.terminationStatus == 0 else {
            let detail = try String(contentsOf: diagnostics, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure.git(String(detail.prefix(400)))
        }
        return try String(contentsOf: output, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
