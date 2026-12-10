//
//  MacroReleaseDiagnostics.swift
//  MimicCore
//
//  Created by Василий Маслов on 02.12.2026.
import Foundation

/// The reviewed inputs for the isolated checks that publish a report and a SwiftFormat patch.
package struct MacroReleaseDiagnostics: Codable, Equatable, Sendable {
    package let source: ProjectContext
    package let tag: String?
    private let tagObject: String?
    private let tagCommit: String?
    package var reviewBase: ReviewBase? = nil

    package struct ReviewBase: Codable, Equatable, Sendable {
        package let name: String
        package let sha: String
        package let ancestor: String
        package init(name: String, sha: String, ancestor: String) {
            self.name = name
            self.sha = sha
            self.ancestor = ancestor
        }
    }

    package var tagRef: String? { tag.map { "refs/tags/" + $0 } }
    package var isReviewCheck: Bool { reviewBase != nil }
    package static let reviewBaseRef = "refs/mimic/review-base"

    private static let driver = "BuildTools/Utils/ReleaseDiagnostics/release_diagnostics.sh"
    private static let reviewDriver = "BuildTools/Utils/review_checks.py"
    private static let nebula = "Frameworks/NebulaGenerated/Sources/NebulaGenerated/Generated"
    private static let uiTestsConfiguration = "Config/DefaultUITestsConfiguration.xcconfig"
    private static let steps = ["l10n", "format", "warnings", "memory-ios", "tsan-ios", "asan-ios",
                                "memory-tvos", "tsan-tvos", "asan-tvos", "report"]
    private static let stepTitles = [
        "l10n": "Локализация", "format": "SwiftFormat", "warnings": "Анализ предупреждений",
        "memory-ios": "Память · iOS", "tsan-ios": "Thread Sanitizer · iOS", "asan-ios": "Address Sanitizer · iOS",
        "memory-tvos": "Память · tvOS", "tsan-tvos": "Thread Sanitizer · tvOS", "asan-tvos": "Address Sanitizer · tvOS",
        "report": "Формирование отчёта"
    ]
    private static let reviewSteps = ["l10n", "format", "report"]
    private static let gitEnvironment = [
        "PATH": "/usr/bin:/bin", "LC_ALL": "C", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
        "GIT_ALLOW_PROTOCOL": "file", "GIT_NO_LAZY_FETCH": "1", "GIT_TERMINAL_PROMPT": "0", "GIT_LFS_SKIP_SMUDGE": "1"
    ]

    package enum Failure: LocalizedError {
        case sourceChanged, scriptMissing, tagMissing, tagChanged, nebulaMissing, nebulaCopy, outputUnavailable, reviewRequired
        case reviewScriptMissing, reviewBaseMissing, reviewBaseChanged, reviewNoAncestor, reviewDirtyCheckout

        package var errorDescription: String? {
            switch self {
            case .sourceChanged: "Ветка или SHA изменились. Откройте обзор запуска заново."
            case .scriptMissing: "На выбранной ветке нет команды --release-diagnostics."
            case .tagMissing: "Предыдущий релизный тег отсутствует в локальной истории выбранной ветки."
            case .tagChanged: "Релизный тег изменился. Откройте обзор запуска заново."
            case .nebulaMissing: "В checkout нет подготовленного репозитория Nebula. Подготовьте его вручную."
            case .nebulaCopy: "Не удалось подготовить изолированную копию Nebula."
            case .outputUnavailable: "Mimic не смог подтвердить сохранение отчёта диагностики."
            case .reviewRequired: "Подтвердите запуск диагностики iOS и tvOS в обзоре макроса."
            case .reviewScriptMissing: "На выбранной ветке нет команды --review-checks."
            case .reviewBaseMissing: "Выберите локально доступную ссылку на удалённую ветку."
            case .reviewBaseChanged: "SHA базы изменился. Проверьте базу в обзоре заново."
            case .reviewNoAncestor: "У выбранной базы и ветки нет общего предка."
            case .reviewDirtyCheckout: "Проверка работает с коммитами. Сохраните или уберите локальные изменения."
            }
        }
    }

    // MARK: - Read-only review

    /// A fresh attempt has no run.json. Match the script's Git fallback and skip a tag on HEAD.
    package static func inspect(_ source: ProjectContext) throws -> Self {
        try verifyCheckout(source)
        let flag = git(["grep", "-F", "-e", "--release-diagnostics)", "HEAD", "--", "utils.sh"], in: source.path)
        guard flag != nil, git(["cat-file", "-e", "HEAD:" + driver], in: source.path) != nil else {
            throw Failure.scriptMissing
        }
        let describe = ["describe", "--tags", "--abbrev=0", "--match", "[0-9]*.[0-9]*.[0-9]*"]
        guard var tag = git(describe + ["HEAD"], in: source.path) else { throw Failure.tagMissing }
        if git(["rev-parse", "--verify", "refs/tags/\(tag)^{commit}"], in: source.path) == source.commit {
            guard let previous = git(describe + ["refs/tags/\(tag)^"], in: source.path) else { throw Failure.tagMissing }
            tag = previous
        }
        guard let object = git(["rev-parse", "--verify", "refs/tags/" + tag], in: source.path),
              let commit = git(["rev-parse", "--verify", "refs/tags/\(tag)^{commit}"], in: source.path) else {
            throw Failure.tagMissing
        }
        _ = try nebulaRepository(in: source.path)
        try verifyCheckout(source)
        return Self(source: source, tag: tag, tagObject: object, tagCommit: commit)
    }

    package static func inspectReview(_ source: ProjectContext, base: String) throws -> Self {
        try verifyCheckout(source)
        guard let status = git(["status", "--porcelain", "--untracked-files=all"], in: source.path), status.isEmpty else {
            throw Failure.reviewDirtyCheckout
        }
        guard git(["grep", "-F", "-e", "--review-checks)", "HEAD", "--", "utils.sh"], in: source.path) != nil,
              git(["cat-file", "-e", "HEAD:" + reviewDriver], in: source.path) != nil else {
            throw Failure.reviewScriptMissing
        }
        guard ProfileMacroTemplate.validRebaseBase(base),
              let sha = git(["rev-parse", "--verify", "--end-of-options", "refs/remotes/" + base + "^{commit}"], in: source.path)
        else { throw Failure.reviewBaseMissing }
        guard let ancestor = git(["merge-base", sha, source.commit], in: source.path), !ancestor.isEmpty else {
            throw Failure.reviewNoAncestor
        }
        let input = Self(source: source, tag: nil, tagObject: nil, tagCommit: nil,
                         reviewBase: .init(name: base, sha: sha, ancestor: ancestor))
        try input.verifySource()
        return input
    }

    package func verifySource() throws {
        try Self.verifyCheckout(source)
        if let reviewBase {
            guard Self.git(["rev-parse", "--verify", "--end-of-options", "refs/remotes/" + reviewBase.name + "^{commit}"],
                           in: source.path) == reviewBase.sha else { throw Failure.reviewBaseChanged }
        } else { try verifyTag(in: source.path) }
    }

    package func verifyPreparedCheckout(_ project: ProjectContext) throws {
        guard project.branch == source.branch, project.commit == source.commit else { throw Failure.sourceChanged }
        try Self.verifyCheckout(project)
        if let reviewBase {
            guard Self.git(["rev-parse", "--verify", Self.reviewBaseRef], in: project.path) == reviewBase.sha,
                  Self.git(["merge-base", reviewBase.sha, project.commit], in: project.path) == reviewBase.ancestor
            else { throw Failure.reviewBaseChanged }
        } else { try verifyTag(in: project.path) }
    }

    private static func verifyCheckout(_ project: ProjectContext) throws {
        guard let root = git(["rev-parse", "--show-toplevel"], in: project.path),
              URL(fileURLWithPath: root).resolvingSymlinksInPath().path == URL(fileURLWithPath: project.path).resolvingSymlinksInPath().path,
              git(["symbolic-ref", "--quiet", "--short", "HEAD"], in: project.path) == project.branch,
              git(["rev-parse", "--verify", "HEAD"], in: project.path) == project.commit else {
            throw Failure.sourceChanged
        }
    }

    private func verifyTag(in path: String) throws {
        guard let tagRef, let tagObject, let tagCommit,
              Self.git(["rev-parse", "--verify", tagRef], in: path) == tagObject,
              Self.git(["rev-parse", "--verify", tagRef + "^{commit}"], in: path) == tagCommit else {
            throw Failure.tagChanged
        }
    }

    // MARK: - Isolated execution and results

    /// Clone the prepared dependency without sharing writable Git files with the source checkout.
    package func stageResources(in checkout: URL) throws {
        let origin = try Self.nebulaRepository(in: source.path)
        let destination = checkout.appendingPathComponent(Self.nebula, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: destination.path),
              try ProfileValidation.checkoutPath(Self.nebula, root: checkout.path) == destination.path else {
            throw Failure.nebulaCopy
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let remote = Self.git(["config", "--get", "remote.origin.url"], in: origin),
              !remote.isEmpty, !remote.hasPrefix("-"),
              Self.configureGit(["clone", "--quiet", "--template=", "--no-local", "--", origin, destination.path],
                                in: checkout.path, timeout: 180),
              Self.configureGit(["remote", "set-url", "origin", remote], in: destination.path, timeout: 5) else {
            throw Failure.nebulaCopy
        }
        let config = try ProfileValidation.checkoutPath(Self.uiTestsConfiguration, root: source.path)
        let target = checkout.appendingPathComponent(Self.uiTestsConfiguration)
        if FileManager.default.fileExists(atPath: config),
           !FileManager.default.fileExists(atPath: target.path),
           try ProfileValidation.checkoutPath(Self.uiTestsConfiguration, root: checkout.path) == target.path {
            try FileManager.default.copyItem(at: URL(fileURLWithPath: config), to: target)
        }
    }

    package func command(project: ProjectContext, output: URL, environment: [String: String]) -> CommandSpec {
        let arguments: [String]
        if let reviewBase {
            arguments = ["./utils.sh", "--review-checks", reviewBase.ancestor, "--base", reviewBase.sha, "--out", output.path]
        } else {
            arguments = ["./utils.sh", "--release-diagnostics", tagRef ?? "", "--platforms", "ios,tvos", "--out", output.path]
        }
        return CommandSpec(executable: "/bin/bash", arguments: arguments, directory: project.path, environment: environment)
    }

    package static func output(in history: URL, attemptID: UUID) -> URL {
        history.appendingPathComponent("ReleaseDiagnostics", isDirectory: true)
            .appendingPathComponent(attemptID.uuidString, isDirectory: true)
    }

    package enum Artifact: String, Codable, CaseIterable, Sendable {
        case report, patch, agentReview

        package var title: String {
            switch self {
            case .report: "Открыть отчёт"
            case .patch: "Открыть патч SwiftFormat"
            case .agentReview: "Открыть ИИ-ревью"
            }
        }

        private var relativePath: String {
            switch self {
            case .report: "report.md"
            case .patch: "format/format.patch"
            case .agentReview: "agent-review.md"
            }
        }

        package func file(in output: URL) -> URL? {
            guard let file = destination(in: output),
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
            return file
        }

        package func destination(in output: URL) -> URL? {
            guard let root = try? output.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  root.isDirectory == true, root.isSymbolicLink == false else { return nil }
            let canonicalRoot = output.resolvingSymlinksInPath()
            guard let path = try? ProfileValidation.checkoutPath(relativePath, root: canonicalRoot.path) else { return nil }
            return URL(fileURLWithPath: path)
        }
    }

    private struct Step: Decodable { let status: String }

    package func currentStep(in output: URL) -> String? {
        let orderedSteps = isReviewCheck ? Self.reviewSteps : Self.steps
        return orderedSteps.first { Self.stepStatus($0, in: output) == "running" }.flatMap { Self.stepTitles[$0] }
    }

    /// The diagnostic command finishes its report even when individual checks fail.
    package func incompleteSteps(in output: URL) -> [String] {
        (isReviewCheck ? Self.reviewSteps : Self.steps).filter { Self.stepStatus($0, in: output) != "ok" }
    }

    package struct ReviewSummary: Codable, Equatable, Sendable {
        package let formatFiles: Int
        package let localizationFindings: Int
        package init(formatFiles: Int, localizationFindings: Int) {
            self.formatFiles = formatFiles
            self.localizationFindings = localizationFindings
        }

        package var outcome: ReviewOutcome {
            formatFiles == 0 && localizationFindings == 0 ? .clean : .findings
        }
    }

    package enum ReviewOutcome: String, Codable, Sendable {
        case clean, findings, failed

        package var title: String {
            switch self {
            case .clean: "Замечаний нет"
            case .findings: "Есть замечания"
            case .failed: "Ошибка проверки"
            }
        }
    }

    package func reviewSummary(in output: URL) -> ReviewSummary? {
        guard isReviewCheck, let data = Self.outputData("result.json", in: output),
              let result = try? JSONDecoder().decode(ReviewSummary.self, from: data),
              result.formatFiles >= 0, result.localizationFindings >= 0 else { return nil }
        return result
    }

    private static func stepStatus(_ step: String, in output: URL) -> String? {
        guard let data = outputData("steps/\(step).json", in: output) else { return nil }
        return (try? JSONDecoder().decode(Step.self, from: data))?.status
    }

    private static func outputData(_ relative: String, in output: URL) -> Data? {
        let root = output.resolvingSymlinksInPath()
        guard (try? output.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              let path = try? ProfileValidation.checkoutPath(relative, root: root.path),
              (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: 8192)
    }

    private static func nebulaRepository(in root: String) throws -> String {
        let path = try ProfileValidation.checkoutPath(nebula, root: root)
        let gitDirectory = URL(fileURLWithPath: path).appendingPathComponent(".git")
        guard let values = try? gitDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink == false else { throw Failure.nebulaMissing }
        return path
    }

    private static let gitOptions = ["--no-optional-locks", "-c", "core.hooksPath=/dev/null"]

    private static func git(_ arguments: [String], in path: String) -> String? {
        let (code, output) = EnvironmentInspector.boundedCapture("/usr/bin/git", gitOptions + arguments,
            directory: path, environment: gitEnvironment, timeout: 5, maximumBytes: 8192)
        return code == 0 ? output.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    private static func configureGit(_ arguments: [String], in path: String, timeout: TimeInterval) -> Bool {
        BranchGitProcess.capture("/usr/bin/git", gitOptions + arguments, directory: path,
                                 environment: gitEnvironment, timeout: timeout, maximumBytes: 8192).0 == 0
    }
}
