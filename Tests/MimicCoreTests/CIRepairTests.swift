//
//  CIRepairTests.swift
//  MimicCoreTests
//
//  Created by Василий Маслов on 29.10.2026.
import Foundation
import Testing
@testable import MimicCore

private struct RepairGitFixture {
    let root: URL
    let checkout: String
    let remote: String
    let head: String
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("CIRepairTests-" + UUID().uuidString)
        checkout = root.appendingPathComponent("checkout").path; remote = root.appendingPathComponent("remote.git").path
        try FileManager.default.createDirectory(atPath: checkout, withIntermediateDirectories: true)
        _ = try Self.git(["init", "--bare", remote])
        _ = try Self.git(["-C", checkout, "init", "-b", "feature/source"])
        _ = try Self.git(["-C", checkout, "config", "user.name", "Fixture"])
        _ = try Self.git(["-C", checkout, "config", "user.email", "fixture@example.invalid"])
        _ = try Self.git(["-C", checkout, "commit", "--allow-empty", "-m", "base"])
        for name in ["Chat", "Fedor"] { try FileManager.default.createDirectory(atPath: checkout + "/" + name, withIntermediateDirectories: true); try "initial\n".write(toFile: checkout + "/" + name + "/test.swift", atomically: true, encoding: .utf8) }
        try "configuration\n".write(toFile: checkout + "/ci.yml", atomically: true, encoding: .utf8)
        try "{}".write(toFile: checkout + "/tests.xctestplan", atomically: true, encoding: .utf8)
        _ = try Self.git(["-C", checkout, "add", "."]); _ = try Self.git(["-C", checkout, "commit", "-m", "initial"])
        head = try Self.git(["-C", checkout, "rev-parse", "HEAD"])
        _ = try Self.git(["-C", checkout, "push", remote, "HEAD:refs/heads/feature/source"])
    }
    static func git(_ arguments: [String]) throws -> String {
        let response = BranchGitProcess.capture("/usr/bin/git", arguments, directory: nil, environment: nil, timeout: 15)
        guard response.0 == 0 else { throw CIRepairError.git(response.1) }
        return response.1.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func session(mode: CIRequestMode = .repairAndPush) -> CIRepairSession {
        let context = CIContext(project: ProjectContext(path: checkout, branch: "feature/source", commit: head), connection: .init(baseURL: URL(string: "https://ci.example.invalid")!, projectID: 1, projectPath: "fixture/app"))
        let pipeline = CIPipeline(id: 7, status: "failed", sha: String(repeating: "b", count: 40), ref: "refs/merge-requests/1/merge", webURL: URL(string: "https://ci.example.invalid/pipelines/7")!, createdAt: nil, projectID: 1)
        let summary = CICompactSummary(entry: .init(pipeline: pipeline), context: context, accountID: 1, checks: nil, updatedAt: nil, stale: false)
        let jobs = [CIFailedCheck(id: 1, name: "Chat", url: URL(string: "https://ci.example.invalid/jobs/1")!), CIFailedCheck(id: 2, name: "Fedor", url: URL(string: "https://ci.example.invalid/jobs/2")!)]
        var snapshot = CIAnalysisSnapshot(summary: summary, connection: context.connection, mode: mode); snapshot.selectedJobIDs = jobs.map(\.id)
        var session = CIRepairSession(snapshot: snapshot, mode: mode, jobs: jobs, profileRevision: "fixture", owner: "thread-A")
        session.source = .init(projectID: 1, branch: "feature/source", headSHA: head, repositoryURL: remote)
        session.worktree = root.appendingPathComponent("repair").path
        return session
    }

    func preparedCommit(using git: CIRepairGit) async throws -> CIRepairSession {
        var session = session()
        try await git.prepare(session)
        let path = try #require(session.worktree)
        try "fix\n".write(toFile: path + "/Fedor/test.swift", atomically: true, encoding: .utf8)
        session.verifiedTree = try await git.tree(session)
        session.commitSHA = try await git.commit(session)
        return session
    }
}

struct CIRepairTests {
    @Test func detachedRepairPublishesOneCommitPreservesDirtyOccupiedBranchAndCleansOwnWorktree() async throws {
        let f = try RepairGitFixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        try "user changes".write(toFile: f.checkout + "/user.txt", atomically: true, encoding: .utf8)
        let git = CIRepairGit(); var session = f.session(); try await git.prepare(session)
        let worktree = try #require(session.worktree)
        try "import UnitTestsFoundation\n".write(toFile: worktree + "/Fedor/test.swift", atomically: true, encoding: .utf8)
        session.verifiedTree = try await git.tree(session)
        let originalSession = session
        session.commitSHA = try await git.commit(session)
        #expect(session.commitSHA != f.head)
        // Recover the narrow crash window after git commit and before the journal was saved.
        #expect(try await git.commit(originalSession) == session.commitSHA)
        try await git.push(session); try await git.push(session)
        #expect(try RepairGitFixture.git(["--git-dir", f.remote, "rev-parse", "refs/heads/feature/source"]) == session.commitSHA)
        #expect(try RepairGitFixture.git(["-C", f.checkout, "rev-parse", "HEAD"]) == f.head)
        #expect(try String(contentsOfFile: f.checkout + "/user.txt", encoding: .utf8) == "user changes")
        #expect(try RepairGitFixture.git(["-C", worktree, "rev-list", "--count", f.head + "..HEAD"]) == "1")
        try await git.cleanup(session)
        #expect(!FileManager.default.fileExists(atPath: worktree))
        #expect(try RepairGitFixture.git(["-C", f.checkout, "worktree", "list", "--porcelain"]).contains("branch refs/heads/feature/source"))
    }

    @Test func remoteDriftStopsPushAndPreservesRepairCommit() async throws {
        let f = try RepairGitFixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        let git = CIRepairGit(); var session = f.session(); try await git.prepare(session)
        try "fix".write(toFile: session.worktree! + "/Fedor/test.swift", atomically: true, encoding: .utf8)
        session.verifiedTree = try await git.tree(session); session.commitSHA = try await git.commit(session)
        _ = try RepairGitFixture.git(["-C", f.checkout, "commit", "--allow-empty", "-m", "remote advance"])
        _ = try RepairGitFixture.git(["-C", f.checkout, "push", f.remote, "HEAD:refs/heads/feature/source"])
        await #expect(throws: CIRepairError.self) { try await git.push(session) }
        #expect(FileManager.default.fileExists(atPath: session.worktree!))
        #expect(try RepairGitFixture.git(["--git-dir", f.remote, "rev-parse", "refs/heads/feature/source"]) != session.commitSHA)
    }

    @Test(arguments: ["pushInsteadOf", "insteadOf"])
    func localURLRewriteCannotRedirectRepairPush(_ rule: String) async throws {
        let f = try RepairGitFixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        let git = CIRepairGit()
        let session = try await f.preparedCommit(using: git)
        let redirected = f.root.appendingPathComponent("redirected.git").path
        let ref = "refs/heads/feature/source"
        _ = try RepairGitFixture.git(["init", "--bare", redirected])
        _ = try RepairGitFixture.git(["-C", f.checkout, "push", redirected, "HEAD:" + ref])
        _ = try RepairGitFixture.git(["-C", f.checkout, "remote", "add", "fixture", f.remote])
        _ = try RepairGitFixture.git(["-C", f.checkout, "config", "url." + redirected + "." + rule, f.remote])
        #expect(try RepairGitFixture.git(["-C", f.checkout, "remote", "get-url", "--push", "--all", "fixture"]) == redirected)
        try await git.push(session)
        #expect(try RepairGitFixture.git(["--git-dir", f.remote, "rev-parse", ref]) == session.commitSHA)
        #expect(try RepairGitFixture.git(["--git-dir", redirected, "rev-parse", ref]) == f.head)
    }

    @Test(arguments: [false, true])
    func rewindBetweenObservationAndPushCannotAdvanceRemote(afterAdvertisement: Bool) async throws {
        let f = try RepairGitFixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        let ref = "refs/heads/feature/source"
        let older = try RepairGitFixture.git(["-C", f.checkout, "rev-parse", "HEAD^"])
        let git = CIRepairGit(beforePush: {
            if !afterAdvertisement {
                _ = try RepairGitFixture.git(["--git-dir", f.remote, "update-ref", ref, older, f.head])
            }
        })
        let session = try await f.preparedCommit(using: git)
        if afterAdvertisement {
            // The server hook runs after Git advertises the old ref but before it locks the update.
            let hooks = URL(fileURLWithPath: f.remote).appendingPathComponent("hooks")
            _ = try RepairGitFixture.git(["--git-dir", f.remote, "config", "core.hooksPath", hooks.path])
            let hook = hooks.appendingPathComponent("pre-receive")
            let body = """
                #!/bin/sh
                unset GIT_QUARANTINE_PATH GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
                /usr/bin/git update-ref \(ref) \(older) \(f.head)
                """
            try body.write(to: hook, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook.path)
        }
        await #expect(throws: CIRepairError.remoteChanged) { try await git.push(session) }
        #expect(try RepairGitFixture.git(["--git-dir", f.remote, "rev-parse", ref]) == older)
        #expect(try RepairGitFixture.git(["-C", session.worktree!, "rev-parse", "HEAD"]) == session.commitSHA)
    }

    @Test func changedMappingAndLateEditCannotReusePublicationProof() async throws {
        let f = try RepairGitFixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        let git = CIRepairGit()
        var session = f.session()
        session.skippedJobs = [2]
        try await git.prepare(session)
        let path = try #require(session.worktree)
        let source = try #require(session.source)
        let original = CILocalJob(name: "Chat", platform: .ios, workspace: "App.xcworkspace", scheme: "Chat", configuration: "Debug",
                                  testPlan: "tests.xctestplan", configurationPaths: ["ci.yml"])
        session.mappings = [original]
        let old = try original.fingerprint(path: path)
        let publication = try await git.publicationFingerprint(session, mapping: original)
        session.verifications = [.init(jobID: 1, activityIDs: [UUID()], fingerprint: old, publicationFingerprint: publication,
                                       developer: "/Xcode", destinationID: UUID().uuidString, passed: 1)]

        var changed = original
        changed.scheme = "Other"; changed.configuration = "Release"; changed.testPlan = "Other.xctestplan"
        #expect(try changed.fingerprint(path: path) != old)
        var remapped = session
        remapped.mappings = [changed] // Also verify the publication boundary against stale saved evidence.
        await #expect(throws: CIRepairError.verificationRequired) { _ = try await git.verifiedPublicationTree(remapped) }
        session.replaceMappings([changed])
        #expect(session.verifications.isEmpty)

        session.mappings = [original]
        session.verifications = remapped.verifications
        #expect(try await git.remoteHead(source, checkout: path) == f.head)
        let file = path + "/Chat/test.swift"
        let initial = try Data(contentsOf: URL(fileURLWithPath: file))
        try "late edit\n".write(toFile: file, atomically: true, encoding: .utf8)
        await #expect(throws: CIRepairError.verificationRequired) { _ = try await git.verifiedPublicationTree(session) }
        #expect(try RepairGitFixture.git(["-C", path, "diff", "--cached", "--name-only"]).isEmpty)
        try initial.write(to: URL(fileURLWithPath: file))

        session.verifiedTree = try await git.verifiedPublicationTree(session)
        #expect(try await git.remoteHead(source, checkout: path) == f.head)
        try "edit after the tree was verified\n".write(toFile: file, atomically: true, encoding: .utf8)
        await #expect(throws: CIRepairError.inputsChanged) { _ = try await git.commit(session) }
        #expect(try RepairGitFixture.git(["-C", path, "rev-parse", "HEAD"]) == f.head)
    }

    @Test func publicationProofSupportsGitLineEndingNormalization() async throws {
        let f = try RepairGitFixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        let git = CIRepairGit()
        var session = f.session()
        session.skippedJobs = [2]
        try await git.prepare(session)
        let path = try #require(session.worktree)
        _ = try RepairGitFixture.git(["-C", path, "config", "core.autocrlf", "true"])
        try Data("first\r\nsecond\r\n".utf8).write(to: URL(fileURLWithPath: path + "/Chat/test.swift"))
        let mapping = CILocalJob(name: "Chat", platform: .ios, workspace: "App.xcworkspace", scheme: "Chat", configuration: "Debug",
                                 testPlan: "tests.xctestplan", configurationPaths: ["ci.yml"])
        session.mappings = [mapping]
        session.verifications = [.init(jobID: 1, activityIDs: [UUID()], fingerprint: try mapping.fingerprint(path: path),
                                       publicationFingerprint: try await git.publicationFingerprint(session, mapping: mapping),
                                       developer: "/Xcode", destinationID: UUID().uuidString, passed: 1)]
        session.verifiedTree = try await git.verifiedPublicationTree(session)
        session.commitSHA = try await git.commit(session)
        try await git.push(session)
        #expect(try RepairGitFixture.git(["--git-dir", f.remote, "show", "refs/heads/feature/source:Chat/test.swift"]) == "first\nsecond")
    }

    @Test func dependencyFingerprintPreservesChatWhenOnlyFedorTestsChangeAndInvalidatesSharedConfig() throws {
        let f = try RepairGitFixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        let chat = CILocalJob(name: "Chat", platform: .ios, workspace: "App.xcworkspace", scheme: "Chat", configuration: "Debug", testPlan: "tests.xctestplan", configurationPaths: ["ci.yml"], inputPaths: ["Chat"])
        let before = try chat.fingerprint(path: f.checkout)
        try "import UnitTestsFoundation".write(toFile: f.checkout + "/Fedor/test.swift", atomically: true, encoding: .utf8)
        #expect(try chat.fingerprint(path: f.checkout) == before)
        try "changed".write(toFile: f.checkout + "/ci.yml", atomically: true, encoding: .utf8)
        #expect(try chat.fingerprint(path: f.checkout) != before)
    }

    @Test @MainActor func durableDeliveryHasOneOwnerDoesNotResendUnknownAndRestoresInterruptedProgress() throws {
        let f = try RepairGitFixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        let coordinator = CIRepairCoordinator(root: f.root); var session = f.session(); session.stage = "verification"
        session.verifications = [.init(jobID: 1, activityIDs: [UUID()], fingerprint: "chat", developer: "/Xcode", destinationID: UUID().uuidString, passed: 537)]
        try coordinator.save(session)
        #expect(try coordinator.reserveDelivery(thread: "thread-B", checkout: session.snapshot.project.path) == nil)
        #expect(try coordinator.reserveDelivery(thread: "thread-A", checkout: "/other") == nil)
        #expect(try coordinator.reserveDelivery(thread: "thread-A", checkout: session.snapshot.project.path)?.id == session.id)
        #expect(try coordinator.reserveDelivery(thread: "thread-A", checkout: session.snapshot.project.path) == nil)
        try coordinator.deliveryResult(id: session.id, thread: "thread-A", sent: false)
        let failed = try #require(coordinator.sessions.first)
        #expect(failed.canResume && failed.blockerCode == "delivery" && failed.verifications.count == 1)
        #expect(try coordinator.reserveDelivery(thread: "thread-A", checkout: session.snapshot.project.path) == nil)
        let restored = CIRepairCoordinator(root: f.root)
        let saved = try #require(restored.sessions.first)
        #expect(saved.stage == "interrupted" && saved.delivery == "unknown")
        #expect(saved.verifications.first?.passed == 537)
        #expect(saved.snapshot.summary.sha != saved.source?.headSHA)
        #expect(saved.selectedJobs.count == 2)
        #expect(throws: CIRepairError.self) { try restored.deliveryResult(id: session.id, thread: "thread-A", sent: true) }
    }

    @Test func analysisAndUnknownRequestFieldsCannotAuthorizePublication() async throws {
        let f = try RepairGitFixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        let git = CIRepairGit()
        await #expect(throws: CIRepairError.self) { try await git.prepare(f.session(mode: .analyze)) }
        #expect(throws: (any Error).self) { try CIRepairContract.validate(["sessionID": .string(UUID().uuidString), "force": .bool(true)], method: "publish_ci_repair") }
        #expect(!f.session(mode: .analyze).prompt.contains("обычный push через publish_ci_repair"))
        #expect(f.session().prompt.contains("tvOS"))
    }

    @Test func buildForTestingUsesUUIDAndDoesNotRequireOrInventTestIdentifiers() throws {
        let id = UUID().uuidString
        var project = ProjectContext(path: "/fixture", branch: "source", commit: "sha")
        project.appleTarget = .init(path: "App.xcworkspace")
        project.developerDirectory = "/Xcode"
        let p = BuildParameters(operation: .buildForTesting, scheme: "Fedor-AllTests", destinationID: id, platform: .ios, testPlan: "fedor-all-tests")
        let command = try p.command(project: project)
        #expect(command.arguments.contains("platform=iOS Simulator,id=" + id))
        #expect(command.arguments.last == "build-for-testing")
        #expect(!command.arguments.contains { $0.hasPrefix("-only-testing:") || $0.contains("iPhone 18 Pro") })
    }
}
