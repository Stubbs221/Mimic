//
//  BranchWorktreeReleaseTests.swift
//  MimicCoreTests
//
//  Created by Василий Маслов on 02.11.2026.
import Foundation
import Testing
@testable import MimicCore

private struct ReleaseFixture {
    let root: URL
    var repo: URL { root.appendingPathComponent("repo") }
    var linked: URL { root.appendingPathComponent("Рабочая копия с пробелом\nIOS-21329") }
    var project: ProjectContext { get throws { .init(path: repo.path, branch: "source", commit: try git(["rev-parse", "source"])) } }
    init(conflict: Bool = false) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MimicReleaseTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git(["init", "-b", "source"])
        try git(["config", "user.name", "Fixture"]); try git(["config", "user.email", "fixture@example.invalid"])
        try Data("cache/\n".utf8).write(to: repo.appendingPathComponent(".gitignore"))
        try Data("base\n".utf8).write(to: repo.appendingPathComponent("base.txt"))
        try git(["add", "."]); try git(["commit", "-m", "base"])
        try git(["switch", "-c", "feature/target-$value"])
        try Data("feature\n".utf8).write(to: repo.appendingPathComponent(conflict ? "base.txt" : "feature.txt"))
        try git(["add", "."]); try git(["commit", "-m", "feature"])
        try git(["switch", "-c", "develop", "source"])
        try Data("develop\n".utf8).write(to: repo.appendingPathComponent(conflict ? "base.txt" : "develop.txt"))
        try git(["add", "."]); try git(["commit", "-m", "develop"])
        try git(["init", "--bare", root.appendingPathComponent("remote.git").path])
        try git(["remote", "add", "origin", root.appendingPathComponent("remote.git").path])
        try git(["push", "origin", "develop"]); try git(["switch", "source"])
        try git(["worktree", "add", linked.path, "feature/target-$value"])
    }
    @discardableResult func git(_ arguments: [String], path: String? = nil) throws -> String {
        let result = BranchGitProcess.capture("/usr/bin/git", ["-C", path ?? repo.path] + arguments, directory: nil, environment: nil, timeout: 15)
        guard result.0 == 0 else { throw BranchSwitchError.command(result.1) }
        return result.1.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func operation(rebase: Bool = false) throws -> BranchSwitchOperation {
        .init(id: UUID(), source: try project, target: "feature/target-$value", rebase: rebase)
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

private actor ReleaseJournal {
    var operation: BranchSwitchOperation?
    func save(_ operation: BranchSwitchOperation) { self.operation = operation }
}

struct BranchWorktreeReleaseTests {
    @Test(arguments: [false, true]) func releasePreservesFilesAndReachabilityThenSwitches(rebase: Bool) async throws {
        let f = try ReleaseFixture(); defer { f.remove() }
        let git = BranchSwitchGit(temporaryRoot: f.root)
        let preview = try await git.prepare(f.operation(rebase: rebase)) { _ in }
        let release = try #require(preview.worktreeRelease)
        #expect(preview.phase == .awaitingWorktreeRelease && !preview.phase.holdsCheckout)
        #expect(release.path == f.linked.resolvingSymlinksInPath().path && release.blockers.isEmpty)
        #expect(try f.git(["branch", "--show-current"]) == "source")
        let file = try Data(contentsOf: f.linked.appendingPathComponent("feature.txt"))
        let result = try await git.release(preview, token: release.token, confirmed: true) { _ in }
        #expect(result.phase == .succeeded && result.worktreeRelease?.released == true)
        #expect(try f.git(["branch", "--show-current"]) == release.branch)
        #expect(try f.git(["branch", "--show-current"], path: f.linked.path).isEmpty)
        #expect(try f.git(["rev-parse", "HEAD"], path: f.linked.path) == release.head)
        #expect(try f.git(["rev-parse", #require(result.worktreeRelease?.backupRef)]) == release.head)
        #expect(try Data(contentsOf: f.linked.appendingPathComponent("feature.txt")) == file)
        if rebase { #expect(result.resultSHA != release.head) }
    }

    @Test(arguments: ["tracked", "untracked", "conflict", "operation", "lock", "locked"])
    func unsafeLinkedTreesRemainAttached(kind: String) async throws {
        let f = try ReleaseFixture(); defer { f.remove() }
        if kind == "tracked" { try Data("edit".utf8).write(to: f.linked.appendingPathComponent("base.txt")) }
        if kind == "untracked" { try Data("edit".utf8).write(to: f.linked.appendingPathComponent("new.txt")) }
        let metadata = try f.git(["rev-parse", "--absolute-git-dir"], path: f.linked.path)
        if kind == "operation" { try Data("pending".utf8).write(to: URL(fileURLWithPath: metadata).appendingPathComponent("MERGE_HEAD")) }
        if kind == "lock" { try Data().write(to: URL(fileURLWithPath: metadata).appendingPathComponent("index.lock")) }
        if kind == "locked" { try f.git(["worktree", "lock", f.linked.path]) }
        if kind == "conflict" {
            let head = try f.git(["rev-parse", "HEAD"], path: f.linked.path)
            let blob = try f.git(["rev-parse", "HEAD:base.txt"], path: f.linked.path)
            let index = URL(fileURLWithPath: metadata).appendingPathComponent("index")
            // Use Git's index-info stdin through a file, never shell interpolation of the linked path.
            try f.git(["update-index", "--force-remove", "base.txt"], path: f.linked.path)
            let entry = "100644 \(blob) 1\tbase.txt\n100644 \(blob) 2\tbase.txt\n"
            let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/git"); process.arguments = ["-C", f.linked.path, "update-index", "--index-info"]
            let input = Pipe(); process.standardInput = input; try process.run(); input.fileHandleForWriting.write(Data(entry.utf8)); try input.fileHandleForWriting.close(); process.waitUntilExit()
            #expect(process.terminationStatus == 0 && !head.isEmpty && FileManager.default.fileExists(atPath: index.path))
        }
        let preview = try await BranchSwitchGit().prepare(f.operation()) { _ in }
        #expect(preview.worktreeRelease?.blockers.isEmpty == false)
        await #expect(throws: (any Error).self) { try await BranchSwitchGit().release(preview, token: #require(preview.worktreeRelease?.token), confirmed: true) { _ in } }
        #expect(try f.git(["branch", "--show-current"], path: f.linked.path) == "feature/target-$value")
    }

    @Test(arguments: ["head", "branch", "path", "dirty", "token", "confirmation"])
    func changedPreviewNeverDetaches(kind: String) async throws {
        let f = try ReleaseFixture(); defer { f.remove() }
        let git = BranchSwitchGit(), preview = try await git.prepare(f.operation()) { _ in }
        let release = try #require(preview.worktreeRelease)
        if kind == "head" { try f.git(["commit", "--allow-empty", "-m", "later"], path: f.linked.path) }
        if kind == "branch" { try f.git(["switch", "-c", "other"], path: f.linked.path) }
        if kind == "path" { try f.git(["worktree", "move", f.linked.path, f.root.appendingPathComponent("moved").path]) }
        if kind == "dirty" { try Data("late edit".utf8).write(to: f.linked.appendingPathComponent("late.txt")) }
        await #expect(throws: (any Error).self) {
            try await git.release(preview, token: kind == "token" ? UUID() : release.token, confirmed: kind != "confirmation") { _ in }
        }
        #expect(try f.git(["branch", "--show-current"]) == "source")
        #expect(try f.git(["for-each-ref", "refs/mimic/worktree-release"]).isEmpty)
    }

    @Test func primaryWorktreeCannotBeReleased() throws {
        let f = try ReleaseFixture(); defer { f.remove() }
        let release = try #require(try BranchWorktreeGit.inspect(source: f.linked.path, branch: "source"))
        #expect(release.blockers.contains("branch.release.primary"))
    }

    @Test func rebaseConflictKeepsReleasedTreeAndBackup() async throws {
        let f = try ReleaseFixture(conflict: true); defer { f.remove() }
        let git = BranchSwitchGit(temporaryRoot: f.root), preview = try await git.prepare(f.operation(rebase: true)) { _ in }
        let result = try await git.release(preview, token: #require(preview.worktreeRelease?.token), confirmed: true) { _ in }
        #expect(result.phase == .rebaseConflict && result.worktreeRelease?.released == true)
        #expect(try f.git(["rev-parse", #require(result.worktreeRelease?.backupRef)]) == preview.worktreeRelease?.head)
        #expect(try f.git(["branch", "--show-current"], path: f.linked.path).isEmpty)
        #expect(try f.git(["branch", "--show-current"]) == "source")
    }

    @Test func cleanupRejectsIgnoredDataAndUnknownOwnership() async throws {
        let f = try ReleaseFixture(); defer { f.remove() }
        let git = BranchSwitchGit(), preview = try await git.prepare(f.operation()) { _ in }
        var result = try await git.release(preview, token: #require(preview.worktreeRelease?.token), confirmed: true) { _ in }
        await #expect(throws: BranchSwitchError.ownership) { try await git.archiveReleasedWorktree(result) }
        result.worktreeRelease?.mimicOwned = true
        let cache = f.linked.appendingPathComponent("cache"); try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data("preserve".utf8).write(to: cache.appendingPathComponent("local"))
        await #expect(throws: BranchSwitchError.archiveUnsafe) { try await git.archiveReleasedWorktree(result) }
        #expect(FileManager.default.fileExists(atPath: cache.appendingPathComponent("local").path))
        try FileManager.default.removeItem(at: cache)
        try await git.archiveReleasedWorktree(result)
        #expect(!FileManager.default.fileExists(atPath: f.linked.path))
        #expect(try f.git(["rev-parse", #require(result.worktreeRelease?.backupRef)]) == result.worktreeRelease?.head)
    }

    @MainActor @Test func journalRestartAndDuplicateConfirmationDoNotReplayDetach() async throws {
        let f = try ReleaseFixture(); defer { f.remove() }
        let suite = "ReleaseJournal-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = BranchSwitchCoordinator(defaults: defaults, temporaryRoot: f.root)
        let op = try coordinator.start(id: UUID(), project: f.project, target: "feature/target-$value")
        try await wait(coordinator)
        let preview = try coordinator.operation(op.id), release = try #require(preview.worktreeRelease)
        #expect(!coordinator.hasPending)
        #expect(throws: BranchSwitchError.releaseConfirmation) { try coordinator.releaseWorktree(op.id, token: release.token, confirmed: false) }
        _ = try coordinator.releaseWorktree(op.id, token: release.token, confirmed: true)
        #expect(try coordinator.releaseWorktree(op.id, token: release.token, confirmed: true).id == op.id)
        try await wait(coordinator)
        _ = try coordinator.releaseWorktree(op.id, token: release.token, confirmed: true)
        let result = try coordinator.operation(op.id)
        #expect(result.phase == .succeeded)
        var interrupted = result; interrupted.phase = .releasingWorktree; interrupted.worktreeRelease?.released = nil
        defaults.set(try JSONEncoder().encode([interrupted]), forKey: "branchSwitchOperations")
        let restored = BranchSwitchCoordinator(defaults: defaults, temporaryRoot: f.root)
        #expect(try restored.operation(op.id).phase == .needsReview && !restored.isExecuting)
        #expect(try f.git(["branch", "--show-current"], path: f.linked.path).isEmpty)
    }

    @Test func lostDetachResponseRecoveryObservesInsteadOfReattaching() async throws {
        let f = try ReleaseFixture(); defer { f.remove() }
        let git = BranchSwitchGit(), preview = try await git.prepare(f.operation()) { _ in }
        let journal = ReleaseJournal()
        await #expect(throws: BranchSwitchError.review) {
            _ = try await git.release(preview, token: #require(preview.worktreeRelease?.token), confirmed: true) { op in
                await journal.save(op)
                if op.worktreeRelease?.released == true { throw BranchSwitchError.review }
            }
        }
        var pending = try #require(await journal.operation); pending.worktreeRelease?.released = nil
        let recovered = await git.recover(pending, cancelled: true) { _ in }
        #expect(recovered.worktreeRelease?.released == true && recovered.phase == .cancelled)
        #expect(try f.git(["branch", "--show-current"], path: f.linked.path).isEmpty)
        #expect(try f.git(["branch", "--show-current"]) == "source")
    }

    @MainActor @Test func cancellingOldPreviewCannotCancelAnotherSwitch() async throws {
        let f = try ReleaseFixture(); defer { f.remove() }
        let suite = "ReleaseCancel-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = BranchSwitchCoordinator(defaults: defaults, temporaryRoot: f.root)
        let preview = try coordinator.start(id: UUID(), project: f.project, target: "feature/target-$value")
        try await wait(coordinator)
        coordinator.prepareCheckout = { _ in try await Task.sleep(for: .milliseconds(200)) }
        let other = try coordinator.start(id: UUID(), project: f.project, target: "develop")
        let deadline = ContinuousClock.now + .seconds(10)
        while try coordinator.operation(other.id).phase != .stashing && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        _ = try await coordinator.cancel(preview.id)
        try await wait(coordinator)
        #expect(try coordinator.operation(other.id).phase == .succeeded)
        #expect(try f.git(["branch", "--show-current"]) == "develop")
        #expect(try f.git(["branch", "--show-current"], path: f.linked.path) == "feature/target-$value")
    }

    @MainActor private func wait(_ coordinator: BranchSwitchCoordinator) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while coordinator.isExecuting && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!coordinator.isExecuting)
    }
}
