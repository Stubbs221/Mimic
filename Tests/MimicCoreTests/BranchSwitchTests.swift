// Created by Василий Маслов on 07.10.2026.
import Foundation
import Testing
@testable import MimicCore

private struct SwitchFixture: Sendable {
    let root: URL
    var repo: URL { self.root.appendingPathComponent("repo") }
    var upstream: URL { self.root.appendingPathComponent("upstream") }
    var project: ProjectContext { get throws { ProjectContext(path: self.repo.path, branch: "source", commit: try self.git(["rev-parse", "source"])) } }
    init(conflict: Bool = false) throws {
        self.root = FileManager.default.temporaryDirectory.appendingPathComponent("MimicSwitchTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: self.repo, withIntermediateDirectories: true)
        try self.git(["init", "-b", "source"])
        try self.git(["config", "user.name", "Fixture"]); try self.git(["config", "user.email", "fixture@example.invalid"])
        for name in ["conflict.txt", "staged.txt", "unstaged.txt"] { try self.write(name, "base\n") }
        try self.git(["add", "."]); try self.git(["commit", "-m", "base"])
        try self.git(["branch", "develop"]); try self.git(["switch", "-c", "feature/quoted-$value"])
        try self.write(conflict ? "conflict.txt" : "feature.txt", "feature\n")
        try self.git(["add", "."]); try self.git(["commit", "-m", "feature"]); try self.git(["switch", "source"])
        try self.git(["init", "--bare", root.appendingPathComponent("remote.git").path])
        try self.git(["remote", "add", "origin", root.appendingPathComponent("remote.git").path]); try self.git(["push", "origin", "develop"])
        try self.git(["clone", "--branch", "develop", root.appendingPathComponent("remote.git").path, self.upstream.path])
        try self.git(["config", "user.name", "Fixture"], path: self.upstream.path); try self.git(["config", "user.email", "fixture@example.invalid"], path: self.upstream.path)
        try self.write(conflict ? "conflict.txt" : "develop.txt", "upstream\n", directory: self.upstream)
        try self.git(["add", "."], path: self.upstream.path); try self.git(["commit", "-m", "develop update"], path: self.upstream.path)
        try self.git(["push", "origin", "develop"], path: self.upstream.path)
    }
    func write(_ name: String, _ contents: String, directory: URL? = nil) throws { try Data(contents.utf8).write(to: (directory ?? self.repo).appendingPathComponent(name)) }
    @discardableResult func git(_ args: [String], path: String? = nil) throws -> String {
        let result = BranchGitProcess.capture("/usr/bin/git", ["-C", path ?? self.repo.path] + args, directory: nil, environment: nil, timeout: 15)
        guard result.0 == 0 else { throw BranchSwitchError.command(result.1) }
        return result.1.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func remove() { try? FileManager.default.removeItem(at: self.root) }
    func operation(rebase: Bool = true, target: String = "feature/quoted-$value") throws -> BranchSwitchOperation {
        BranchSwitchOperation(id: UUID(), source: try self.project, target: target, rebase: rebase)
    }
}

private actor SwitchJournal {
    var latest: BranchSwitchOperation?
    func add(_ op: BranchSwitchOperation) { self.latest = op }
}

struct BranchSwitchTests {
    @MainActor @Test func historicalIdentityErrorsAreLocalizedAndPresentationRecoveryHoldsOwnership() async throws {
        let suite = "BranchIdentityRecovery-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var record = BranchSwitchOperation(id: UUID(), source: .init(path: "/fixture", branch: "source", commit: "original"), target: "target", rebase: false)
        record.phase = .failed; record.error = "Author identity unknown\n*** Please tell me who you are."
        defaults.set(try JSONEncoder().encode([record]), forKey: "branchSwitchOperations")
        let coordinator = BranchSwitchCoordinator(defaults: defaults)
        #expect(try coordinator.operation(record.id).error == "branch.error.identity")
        var restored = false
        coordinator.restoreCheckout = { _ in
            restored = true
            #expect(coordinator.isExecuting)
            #expect(throws: BranchSwitchError.blocked) {
                try coordinator.start(id: UUID(), project: record.source, target: "other")
            }
        }
        await coordinator.restoreCompletedPresentation()
        #expect(restored && !coordinator.isExecuting)
    }

    @Test(arguments: ["user.name", "user.email"])
    func missingIdentityFailsBeforeAnyStashOrRebaseWrite(key: String) async throws {
        let f = try SwitchFixture(); defer { f.remove() }
        try f.git(["config", key, ""])
        try f.write("unstaged.txt", "keep edits\n")
        let original = try f.git(["status", "--porcelain=v1", "-z"])
        for rebase in [false, true] {
            await #expect(throws: BranchSwitchError.identity) {
                try await BranchSwitchGit(temporaryRoot: f.root).prepare(f.operation(rebase: rebase)) { _ in }
            }
        }
        #expect(try f.git(["branch", "--show-current"]) == "source")
        #expect(try f.git(["status", "--porcelain=v1", "-z"]) == original)
        #expect(try f.git(["stash", "list"]).isEmpty)
        #expect(try f.git(["worktree", "list", "--porcelain"]).components(separatedBy: "worktree ").count == 2)
    }

    @MainActor @Test func checkoutPreparationRunsBeforeStashAndRestoresAfterTerminalState() async throws {
        let f = try SwitchFixture(); defer { f.remove() }
        let suite = "WorkspaceHooks-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try f.write("unstaged.txt", "keep edits\n")
        let coordinator = BranchSwitchCoordinator(defaults: defaults, temporaryRoot: f.root)
        var prepared = 0, restored = 0
        coordinator.prepareCheckout = { op async throws in
            prepared += 1
            #expect(op.stashSHA == nil && !op.didSwitch && coordinator.isExecuting)
            #expect(try f.git(["stash", "list"]).isEmpty)
            #expect(try f.git(["branch", "--show-current"]) == "source")
        }
        coordinator.restoreCheckout = { op async throws in
            restored += 1
            #expect(op.phase == .succeeded && coordinator.isExecuting)
            #expect(try f.git(["branch", "--show-current"]) == op.target)
            #expect(try String(contentsOf: f.repo.appendingPathComponent("unstaged.txt"), encoding: .utf8) == "keep edits\n")
        }
        _ = try coordinator.start(id: UUID(), project: f.project, target: "feature/quoted-$value")
        let deadline = ContinuousClock.now + .seconds(15)
        while coordinator.isExecuting && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!coordinator.isExecuting)
        #expect(prepared == 1 && restored == 1)
    }

    @MainActor @Test func rejectedWorkspacePreparationKeepsChangesAndReleasesOwnership() async throws {
        let f = try SwitchFixture(); defer { f.remove() }
        let suite = "WorkspaceReject-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = BranchSwitchCoordinator(defaults: defaults, temporaryRoot: f.root)
        try f.write("unstaged.txt", "keep edits\n")
        coordinator.prepareCheckout = { _ in throw BranchSwitchError.xcodeClose }
        var restored = false
        coordinator.restoreCheckout = { op async throws in restored = true; #expect(op.phase == .failed) }
        let id = UUID()
        _ = try coordinator.start(id: id, project: f.project, target: "feature/quoted-$value")
        let deadline = ContinuousClock.now + .seconds(15)
        while coordinator.isExecuting && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!coordinator.isExecuting)
        #expect(restored && !coordinator.hasPending)
        #expect(try coordinator.operation(id).error == "branch.error.xcodeClose")
        #expect(try f.git(["stash", "list"]).isEmpty)
        #expect(try f.git(["branch", "--show-current"]) == "source")
        #expect(try String(contentsOf: f.repo.appendingPathComponent("unstaged.txt"), encoding: .utf8) == "keep edits\n")
    }

    /// Only fixture remotes are contacted; the original tree stays on source until finalization.
    @Test(arguments: [false, true]) func originSelectionCreatesTrackingBranchAfterPreparation(rebase: Bool) async throws {
        let f = try SwitchFixture(); defer { f.remove() }
        try f.git(["push", "origin", "feature/quoted-$value:feature/remote-$value"])
        try f.write("unstaged.txt", "keep edits\n")
        let engine = BranchSwitchGit(temporaryRoot: f.root)
        let op = try await engine.prepare(f.operation(rebase: rebase, target: "refs/remotes/origin/feature/remote-$value")) { step in
            if [.checking, .fetching, .rebasing, .stashing].contains(step.phase) {
                let refs = try f.git(["for-each-ref", "--format=%(refname)", "refs/heads/feature/remote-$value"])
                #expect(refs.isEmpty)
            }
        }
        #expect(op.phase == .succeeded && op.createsTrackingBranch == true)
        #expect(op.target == "feature/remote-$value")
        #expect(op.selectionID == "refs/remotes/origin/feature/remote-$value")
        #expect(try f.git(["branch", "--show-current"]) == op.target)
        #expect(try f.git(["rev-parse", "--symbolic-full-name", "@{upstream}"]) == op.selectionID)
        #expect(try String(contentsOf: f.repo.appendingPathComponent("unstaged.txt"), encoding: .utf8) == "keep edits\n")
        #expect(try f.git(["worktree", "list", "--porcelain"]).components(separatedBy: "worktree ").count == 2)
        let restored = try JSONDecoder().decode(BranchSwitchOperation.self, from: JSONEncoder().encode(op))
        #expect(restored.selectionID == op.selectionID && restored.createsTrackingBranch == true)
    }

    @Test func originSelectionReusesExistingLocalWithoutResettingOrChangingTracking() async throws {
        let f = try SwitchFixture(); defer { f.remove() }
        try f.git(["push", "origin", "source:feature/quoted-$value"])
        let localSHA = try f.git(["rev-parse", "refs/heads/feature/quoted-$value"])
        try f.git(["branch", "--set-upstream-to=origin/develop", "feature/quoted-$value"])
        let op = try await BranchSwitchGit(temporaryRoot: f.root).prepare(f.operation(rebase: false, target: "refs/remotes/origin/feature/quoted-$value")) { _ in }
        #expect(op.phase == .succeeded && op.createsTrackingBranch == false)
        #expect(try f.git(["rev-parse", "HEAD"]) == localSHA)
        #expect(try f.git(["rev-parse", "--symbolic-full-name", "@{upstream}"]) == "refs/remotes/origin/develop")
    }

    @Test func advertisedOriginBranchesWorkInSingleBranchClones() async throws {
        let f = try SwitchFixture(); defer { f.remove() }
        let target = "feature/remote-$value"
        let selectedRef = "refs/remotes/origin/" + target
        let otherRef = "refs/remotes/origin/feature/other"
        let narrow = "+refs/heads/develop:refs/remotes/origin/develop"
        try f.git(["config", "--replace-all", "remote.origin.fetch", narrow])
        let otherSHA = try f.git(["rev-parse", "HEAD"], path: f.upstream.path)
        try f.git(["push", "origin", "HEAD:refs/heads/feature/other"], path: f.upstream.path)
        try f.git(["switch", "--detach", "HEAD^"], path: f.upstream.path)
        try f.git(["commit", "--allow-empty", "-m", "remote feature"], path: f.upstream.path)
        let expected = try f.git(["rev-parse", "HEAD"], path: f.upstream.path)
        try f.git(["push", "origin", "HEAD:refs/heads/" + target], path: f.upstream.path)
        let cached = try f.git(["for-each-ref", "--format=%(refname) %(objectname)", "refs/remotes/origin/"])
        let project = try f.project
        let choices = try await LocalGitBranchService().originBranches(project)
        let selected = try #require(choices.first { $0.name == target })
        #expect(choices.contains { $0.name == "feature/other" })
        #expect(try f.git(["for-each-ref", "--format=%(refname) %(objectname)", "refs/remotes/origin/"]) == cached)
        #expect(try f.git(["config", "--get-all", "remote.origin.fetch"]) == narrow)
        #expect(throws: BranchSwitchError.self) { try f.git(["cat-file", "-e", expected]) }

        // An older cached ref must not override the selected branch's current tip.
        try f.git(["update-ref", selectedRef, "source"])
        let op = try await BranchSwitchGit(temporaryRoot: f.root).prepare(f.operation(rebase: false, target: selected.id)) { _ in }
        #expect(op.phase == .succeeded && op.selectionID == selected.id && op.createsTrackingBranch == true)
        #expect(try f.git(["rev-parse", "HEAD"]) == expected)
        #expect(try f.git(["rev-parse", "--symbolic-full-name", "@{upstream}"]) == selectedRef)
        #expect(try f.git(["for-each-ref", "--format=%(refname)", otherRef]).isEmpty)
        #expect(throws: BranchSwitchError.self) { try f.git(["cat-file", "-e", otherSHA]) }
        #expect(try f.git(["config", "--get-all", "remote.origin.fetch"]) == narrow + "\n+refs/heads/" + target + ":" + selectedRef)
    }

    @Test func concurrentlyCreatedLocalBranchIsNeverOverwritten() async throws {
        let f = try SwitchFixture(); defer { f.remove() }
        try f.git(["push", "origin", "feature/quoted-$value:feature/remote"])
        let engine = BranchSwitchGit(temporaryRoot: f.root), journal = SwitchJournal()
        do {
            _ = try await engine.prepare(f.operation(rebase: false, target: "refs/remotes/origin/feature/remote")) { op in
                await journal.add(op)
                if op.phase == .switching { try f.git(["branch", "feature/remote", "source"]) }
            }
            Issue.record("A concurrent local branch was overwritten")
        } catch BranchSwitchError.command { }
        let stopped = try #require(await journal.latest)
        let recovered = await engine.recover(stopped, cancelled: false) { _ in }
        #expect(recovered.phase == .failed)
        #expect(try f.git(["rev-parse", "refs/heads/feature/remote"]) == f.project.commit)
        #expect(try f.git(["branch", "--show-current"]) == "source")
    }

    @Test func missingOriginAndCancelledPreparationCreateNoLocalBranch() async throws {
        let f = try SwitchFixture(); defer { f.remove() }
        let engine = BranchSwitchGit(temporaryRoot: f.root)
        await #expect(throws: BranchSwitchError.missing) {
            try await engine.prepare(f.operation(rebase: false, target: "refs/remotes/origin/missing")) { _ in }
        }
        try f.git(["push", "origin", "feature/quoted-$value:feature/remote"])
        await #expect(throws: CancellationError.self) {
            try await engine.prepare(f.operation(rebase: false, target: "refs/remotes/origin/feature/remote")) { op in
                if op.phase == .stashing { throw CancellationError() }
            }
        }
        #expect(try f.git(["for-each-ref", "--format=%(refname)", "refs/heads/feature/remote"]).isEmpty)
        #expect(try f.git(["branch", "--show-current"]) == "source")
    }

    @MainActor @Test(arguments: [BranchSwitchPhase.checking, .fetching, .rebasing, .stashing, .switching, .restoring, .awaitingAgent, .resolving, .needsReview, .succeeded, .failed, .cancelled])
    func restartOnlyReleasesReadOnlyPreflight(phase: BranchSwitchPhase) throws {
        let suite = "BranchRecovery-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let project = ProjectContext(path: "/fixture/checkout", branch: "source", commit: "fixture")
        var record = BranchSwitchOperation(id: UUID(), source: project, target: "develop", rebase: false)
        record.phase = phase
        defaults.set(try JSONEncoder().encode([record]), forKey: "branchSwitchOperations")
        let owner = BranchSwitchCoordinator(defaults: defaults)
        let expected = phase == .checking ? BranchSwitchPhase.cancelled : phase.holdsCheckout ? .needsReview : phase
        #expect(try owner.operation(record.id).phase == expected)
        #expect(owner.hasPending == expected.holdsCheckout && !owner.isExecuting)
        let duplicate = try owner.start(id: record.id, project: project, target: "develop")
        #expect(duplicate.phase == expected && !owner.isExecuting)
        let restored = BranchSwitchCoordinator(defaults: defaults)
        #expect(try restored.operation(record.id).phase == expected)
    }

    @MainActor @Test func inconsistentPreflightJournalStillRequiresReview() throws {
        let suite = "BranchRecoveryGuard-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let project = ProjectContext(path: "/fixture/checkout", branch: "source", commit: "fixture")
        var record = BranchSwitchOperation(id: UUID(), source: project, target: "develop", rebase: false)
        record.stashName = "existing backup"
        defaults.set(try JSONEncoder().encode([record]), forKey: "branchSwitchOperations")
        let owner = BranchSwitchCoordinator(defaults: defaults)
        let recovered = try owner.operation(record.id)
        #expect(owner.hasPending && recovered.phase == .needsReview)
    }

    @Test func rejectedCheckoutRestoresOriginalEditsWithoutOverwritingIgnoredFiles() async throws {
        let f = try SwitchFixture(); defer { f.remove() }
        try f.git(["switch", "feature/quoted-$value"])
        try f.write("collision.txt", "target tracked\n"); try f.git(["add", "."]); try f.git(["commit", "-m", "tracked collision"])
        try f.git(["switch", "source"])
        try Data("collision.txt\n".utf8).write(to: f.repo.appendingPathComponent(".git/info/exclude"))
        try f.write("collision.txt", "keep ignored\n"); try f.write("unstaged.txt", "keep local\n")
        let engine = BranchSwitchGit(temporaryRoot: f.root), journal = SwitchJournal()
        do { _ = try await engine.prepare(f.operation(rebase: false)) { await journal.add($0) }; Issue.record("Expected ignored collision") }
        catch BranchSwitchError.command { }
        let stopped = try #require(await journal.latest)
        let recovered = await engine.recover(stopped, cancelled: false) { await journal.add($0) }
        #expect(recovered.phase == .failed)
        #expect(try f.git(["branch", "--show-current"]) == "source")
        #expect(try String(contentsOf: f.repo.appendingPathComponent("collision.txt"), encoding: .utf8) == "keep ignored\n")
        #expect(try String(contentsOf: f.repo.appendingPathComponent("unstaged.txt"), encoding: .utf8) == "keep local\n")
        #expect(recovered.stashSHA != nil)
    }

    @MainActor @Test func cancellationAndClosedHandoffKeepOneOwner() async throws {
        let f = try SwitchFixture(); defer { f.remove() }
        let suite = "SwitchCancel-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = BranchSwitchCoordinator(defaults: defaults, temporaryRoot: f.root)
        try coordinator.setRebase(true, path: f.repo.path)
        let id = UUID(); _ = try coordinator.start(id: id, project: f.project, target: "feature/quoted-$value")
        let result = try await coordinator.cancel(id)
        #expect(result.phase == .cancelled); #expect(!coordinator.hasPending)
        #expect(try f.git(["branch", "--show-current"]) == "source")
    }
    @Test func rebaseLeavesOriginalCheckoutUntouchedUntilFinalSwitch() async throws {
        let f = try SwitchFixture(); defer { f.remove() }
        let original = try f.project, oldTarget = try f.git(["rev-parse", "feature/quoted-$value"])
        let engine = BranchSwitchGit(temporaryRoot: f.root)
        let result = try await engine.prepare(f.operation()) { op in
            if [.checking, .fetching, .rebasing, .stashing].contains(op.phase) {
                let branch = try f.git(["branch", "--show-current"]), sha = try f.git(["rev-parse", "HEAD"])
                #expect(branch == "source"); #expect(sha == original.commit)
            }
        }
        #expect(result.phase == .succeeded)
        #expect(try f.git(["branch", "--show-current"]) == result.target)
        #expect(result.resultSHA != oldTarget)
        #expect(try f.git(["merge-base", result.target, "origin/develop"]) == result.developSHA)
        #expect(try f.git(["rev-parse", "source"]) == original.commit)
        #expect(!FileManager.default.fileExists(atPath: result.worktree!))
    }

    @Test(arguments: [false, true]) func localChangesAndIndexTransferWithRetainedBackup(rebase: Bool) async throws {
        let f = try SwitchFixture(); defer { f.remove() }
        try f.write("staged.txt", "staged\n"); try f.git(["add", "staged.txt"])
        try f.write("unstaged.txt", "unstaged\n"); try f.write("untracked.txt", "untracked\n")
        try f.write("ignored.txt", "ignored\n"); try Data("ignored.txt\n".utf8).write(to: f.repo.appendingPathComponent(".git/info/exclude"))
        let before = try f.git(["status", "--porcelain=v1", "-z"])
        let result = try await BranchSwitchGit(temporaryRoot: f.root).prepare(f.operation(rebase: rebase)) { _ in }
        #expect(result.phase == .succeeded)
        #expect(try f.git(["status", "--porcelain=v1", "-z"]) == before)
        #expect(try f.git(["stash", "list", "--format=%H"]).contains(result.stashSHA!))
        #expect(try String(contentsOf: f.repo.appendingPathComponent("ignored.txt"), encoding: .utf8) == "ignored\n")
    }

    @Test(arguments: [false, true]) func rebaseConflictIsAbortedAndAgentCompletesPinnedOperation(remote: Bool) async throws {
        let f = try SwitchFixture(conflict: true); defer { f.remove() }
        try f.write("unstaged.txt", "keep local\n")
        let engine = BranchSwitchGit(temporaryRoot: f.root)
        if remote { try f.git(["push", "origin", "feature/quoted-$value:feature/remote"]) }
        let op = try await engine.prepare(f.operation(target: remote ? "refs/remotes/origin/feature/remote" : "feature/quoted-$value")) { _ in }
        if remote { #expect(try f.git(["for-each-ref", "--format=%(refname)", "refs/heads/feature/remote"]).isEmpty) }
        let path = try #require(op.worktree)
        #expect(op.phase == .rebaseConflict); #expect(op.conflict == .rebase); #expect(op.stashSHA == nil)
        #expect(op.conflictPaths == ["conflict.txt"]); #expect(op.stoppedCommit != nil)
        #expect(try f.git(["rev-parse", "HEAD"], path: path) == op.targetSHA)
        #expect(try f.git(["status", "--porcelain=v1"], path: path).isEmpty)
        #expect(try f.git(["branch", "--show-current"]) == "source")
        #expect(try String(contentsOf: f.repo.appendingPathComponent("unstaged.txt"), encoding: .utf8) == "keep local\n")
        // Repeat the same rebase and emulate a resolver, without touching the main checkout.
        let retry = BranchGitProcess.capture("/usr/bin/git", ["-C", path, "-c", "rebase.updateRefs=false", "rebase", "--no-update-refs", op.developSHA!], directory: nil, environment: nil)
        #expect(retry.0 != 0)
        try f.write("conflict.txt", "resolved\n", directory: URL(fileURLWithPath: path)); try f.git(["add", "conflict.txt"], path: path)
        try f.git(["-c", "core.editor=true", "rebase", "--continue"], path: path)
        for marker in ["rebase-merge", "rebase-apply"] {
            let markerPath = try f.git(["rev-parse", "--git-path", marker], path: path)
            #expect(!FileManager.default.fileExists(atPath: markerPath), "Remaining marker: \(marker)")
        }
        #expect(try f.git(["status", "--porcelain=v1"], path: path).isEmpty)
        let result = try await engine.finish(op) { _ in }
        #expect(result.phase == .succeeded)
        #expect(try String(contentsOf: f.repo.appendingPathComponent("conflict.txt"), encoding: .utf8) == "resolved\n")
        #expect(result.stashSHA != nil)
    }

    @Test func stashConflictStaysOnTargetAndKeepsBackup() async throws {
        let f = try SwitchFixture(conflict: true); defer { f.remove() }
        try f.write("conflict.txt", "local edits\n")
        let engine = BranchSwitchGit(temporaryRoot: f.root)
        let op = try await engine.prepare(f.operation(rebase: false)) { _ in }
        #expect(op.phase == .awaitingAgent); #expect(op.conflict == .stash); #expect(op.didSwitch)
        #expect(try f.git(["branch", "--show-current"]) == op.target)
        #expect(try f.git(["stash", "list", "--format=%H"]).contains(op.stashSHA!))
        try f.write("conflict.txt", "feature plus local edits\n"); try f.git(["add", "conflict.txt"])
        let result = try await engine.finish(op) { _ in }
        #expect(result.phase == .succeeded)
        #expect(try f.git(["diff", "--cached", "--name-only"]) == "conflict.txt")
    }

    @Test func developOnlyFastForwardsAndDivergenceDoesNotSwitch() async throws {
        let f = try SwitchFixture(); defer { f.remove() }
        let result = try await BranchSwitchGit(temporaryRoot: f.root).prepare(f.operation(target: "develop")) { _ in }
        #expect(result.phase == .succeeded); #expect(result.resultSHA == result.developSHA); #expect(result.worktree == nil)
        try f.write("diverged.txt", "local develop commit\n"); try f.git(["add", "."]); try f.git(["commit", "-m", "diverge"]); try f.git(["switch", "source"])
        await #expect(throws: BranchSwitchError.diverged) { try await BranchSwitchGit(temporaryRoot: f.root).prepare(f.operation(target: "develop")) { _ in } }
        #expect(try f.git(["branch", "--show-current"]) == "source")
    }

    @Test func failedFetchNeverUsesStaleDevelop() async throws {
        let f = try SwitchFixture(); defer { f.remove() }
        try f.git(["remote", "set-url", "origin", f.root.appendingPathComponent("missing.git").path])
        do { _ = try await BranchSwitchGit(temporaryRoot: f.root).prepare(f.operation()) { _ in }; Issue.record("Expected fetch failure") }
        catch BranchSwitchError.command { }
        #expect(try f.git(["branch", "--show-current"]) == "source")
        #expect(try f.git(["worktree", "list", "--porcelain"]).components(separatedBy: "worktree ").count == 2)
    }

    @Test func occupiedMissingAndExternalRefChangesAreRejected() async throws {
        let f = try SwitchFixture(); defer { f.remove() }
        let engine = BranchSwitchGit(temporaryRoot: f.root)
        await #expect(throws: BranchSwitchError.missing) { try await engine.prepare(f.operation(target: "missing")) { _ in } }
        let linked = f.root.appendingPathComponent("occupied").path
        try f.git(["worktree", "add", linked, "feature/quoted-$value"])
        let occupied = try await engine.prepare(f.operation()) { _ in }
        #expect(occupied.phase == .awaitingWorktreeRelease && !occupied.phase.holdsCheckout)
        #expect(occupied.worktreeRelease?.path == URL(fileURLWithPath: linked).resolvingSymlinksInPath().path)
        #expect(try f.git(["branch", "--show-current"], path: linked) == "feature/quoted-$value")
        try f.git(["worktree", "remove", linked])
        await #expect(throws: BranchSwitchError.context) {
            try await engine.prepare(f.operation()) { op in
                if op.phase == .rebasing && op.resultSHA != nil { try f.git(["update-ref", "refs/heads/feature/quoted-$value", "source"]) }
            }
        }
        #expect(try f.git(["branch", "--show-current"]) == "source")
    }

    @MainActor @Test func preferenceIdempotencyOwnershipAndRestartAreDurable() async throws {
        let f = try SwitchFixture(conflict: true); defer { f.remove() }
        let suite = "MimicBranchSwitchTests-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = BranchSwitchCoordinator(defaults: defaults, temporaryRoot: f.root)
        #expect(!coordinator.rebaseEnabled(path: f.repo.path))
        try coordinator.setRebase(true, path: f.repo.path)
        #expect(!coordinator.rebaseEnabled(path: f.upstream.path))
        let id = UUID(), project = try f.project
        let first = try coordinator.start(id: id, project: project, target: "feature/quoted-$value")
        #expect(try coordinator.start(id: id, project: project, target: first.target).id == id)
        #expect(throws: BranchSwitchError.context) { try coordinator.start(id: id, project: project, target: "develop") }
        #expect(throws: BranchSwitchError.blocked) { try coordinator.setRebase(false, path: project.path) }
        let deadline = Date().addingTimeInterval(15)
        while coordinator.isExecuting && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!coordinator.isExecuting); #expect(!coordinator.hasPending)
        #expect(try coordinator.operation(id).phase == .rebaseConflict)
        #expect(try coordinator.operation(id).delivery == .pending)
        #expect(throws: BranchSwitchError.ownership) { try coordinator.claim(id, threadID: "agent-a") }
        var opened: [URL] = []
        coordinator.openManualChat = { opened.append($0); return true }
        try await coordinator.openChat(id)
        #expect(opened.count == 1)
        let draft = try #require(opened.first.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems?.first { $0.name == "prompt" }?.value)
        #expect(draft.contains(id.uuidString) && draft.contains("get_branch_switch"))
        #expect(!draft.contains("--no-update-refs"))
        #expect(try coordinator.operation(id).delivery == .manual)
        #expect(coordinator.active?.phase == .awaitingAgent)
        _ = try coordinator.claim(id, threadID: "agent-a")
        #expect(throws: BranchSwitchError.ownership) { try coordinator.claim(id, threadID: "agent-b") }
        #expect(coordinator.hasPending)
        let restored = BranchSwitchCoordinator(defaults: defaults, temporaryRoot: f.root)
        #expect(restored.active?.phase == .needsReview); #expect(restored.hasPending)
        #expect(restored.rebaseEnabled(path: project.path))
        #expect(restored.active?.diagnostic.isEmpty == true)
        let cancelled = try await restored.cancel(id)
        #expect(cancelled.phase == .cancelled && cancelled.rebaseBackupRef == nil)
        #expect(!restored.hasPending)
    }

    @MainActor @Test(arguments: [false, true])
    func cancellingResolvedRebaseKeepsResolutionReachable(restart: Bool) async throws {
        let fixture = try SwitchFixture(conflict: true)
        defer { fixture.remove() }
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = BranchSwitchCoordinator(defaults: defaults, temporaryRoot: fixture.root)
        let id = UUID(), project = try fixture.project
        try coordinator.setRebase(true, path: project.path)
        _ = try coordinator.start(id: id, project: project, target: "feature/quoted-$value")
        let deadline = ContinuousClock.now + .seconds(8)
        while coordinator.isExecuting, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let paused = try coordinator.operation(id)
        try #require(paused.phase == .rebaseConflict)
        coordinator.openManualChat = { _ in true }
        try await coordinator.openChat(id)
        _ = try coordinator.claim(id, threadID: "fixture-agent")
        let path = try #require(paused.worktree), base = try #require(paused.developSHA)
        let retry = BranchGitProcess.capture("/usr/bin/git", ["-C", path, "rebase", "--no-update-refs", base], directory: nil, environment: nil)
        try #require(retry.0 != 0)
        try fixture.write("conflict.txt", "resolved\n", directory: URL(fileURLWithPath: path))
        try fixture.git(["add", "conflict.txt"], path: path)
        try fixture.git(["-c", "core.editor=true", "rebase", "--continue"], path: path)
        let resolved = try fixture.git(["rev-parse", "HEAD"], path: path)
        try #require(resolved != paused.targetSHA)
        try #require(fixture.git(["status", "--porcelain"], path: path).isEmpty)
        let owner = restart ? BranchSwitchCoordinator(defaults: defaults, temporaryRoot: fixture.root) : coordinator
        try #require(owner.operation(id).phase == (restart ? .needsReview : .resolving))
        let cancelled = try await owner.cancel(id, threadID: restart ? nil : "fixture-agent")
        #expect(cancelled.phase == .cancelled)
        try #require(cancelled.rebaseBackupRef == "refs/mimic/rebase-recovery/" + id.uuidString)
        let backup = try #require(cancelled.rebaseBackupRef)
        #expect(try fixture.git(["rev-parse", backup]) == resolved)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(try fixture.git(["rev-parse", paused.target]) == paused.targetSHA)
        #expect(try fixture.git(["symbolic-ref", "--short", "HEAD"]) == project.branch)
        let reloaded = BranchSwitchCoordinator(defaults: defaults, temporaryRoot: fixture.root)
        #expect(try reloaded.operation(id).rebaseBackupRef == backup)
    }

    @Test func branchSwitchRestoresItsOwnStashWhenAnotherWorktreeStashes() async throws {
        let fixture = try SwitchFixture()
        defer { fixture.remove() }
        let sibling = fixture.root.appendingPathComponent("sibling")
        try fixture.git(["worktree", "add", "--detach", sibling.path, "HEAD"])
        try fixture.write("staged.txt", "sibling edit\n", directory: sibling)
        try fixture.write("unstaged.txt", "source edit\n")
        let before = try fixture.git(["status", "--porcelain=v1"])
        let hook = fixture.repo.appendingPathComponent(".git/hooks/reference-transaction")
        let once = fixture.root.appendingPathComponent("sibling-stash-ran")
        let script = """
        #!/bin/sh
        [ "$1" = committed ] || exit 0
        while read -r old new ref; do
            if [ "$ref" = refs/stash ] && [ ! -e '\(once.path)' ]; then
                : > '\(once.path)'
                /usr/bin/env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE /usr/bin/git -C '\(sibling.path)' stash push -m 'sibling fixture'
            fi
        done
        """
        try Data(script.utf8).write(to: hook)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook.path)
        let op = try await BranchSwitchGit(temporaryRoot: fixture.root).prepare(fixture.operation(rebase: false)) { _ in }
        try #require(FileManager.default.fileExists(atPath: once.path))
        let entries = try fixture.git(["stash", "list", "--format=%H%x00%gs"])
        try #require(entries.contains("sibling fixture") && entries.contains(op.id.uuidString))
        let own = try #require(entries.split(separator: "\n").first { $0.contains(op.id.uuidString) }?.split(separator: "\0").first.map(String.init))
        #expect(op.phase == .succeeded)
        #expect(op.stashSHA == own)
        let after = try fixture.git(["status", "--porcelain=v1"])
        let sourceEdit = try String(contentsOf: fixture.repo.appendingPathComponent("unstaged.txt"), encoding: .utf8)
        let siblingEdit = try String(contentsOf: fixture.repo.appendingPathComponent("staged.txt"), encoding: .utf8)
        #expect(after == before)
        #expect(sourceEdit == "source edit\n")
        #expect(siblingEdit == "base\n")
    }

    @MainActor @Test func disappearingStashLeavesAnExplicitRecoveryState() async throws {
        let fixture = try SwitchFixture()
        defer { fixture.remove() }
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try fixture.write("unstaged.txt", "source edit\n")
        let hook = fixture.repo.appendingPathComponent(".git/hooks/reference-transaction")
        let removed = fixture.root.appendingPathComponent("removed-stash")
        let script = """
        #!/bin/sh
        [ "$1" = committed ] || exit 0
        while read -r old new ref; do
            if [ "$ref" = refs/stash ] && [ ! -e '\(removed.path)' ]; then
                printf '%s' "$new" > '\(removed.path)'
                /usr/bin/git -C '\(fixture.repo.path)' stash drop
            fi
        done
        """
        try Data(script.utf8).write(to: hook)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook.path)
        let coordinator = BranchSwitchCoordinator(defaults: defaults, temporaryRoot: fixture.root)
        let id = UUID(), project = try fixture.project
        _ = try coordinator.start(id: id, project: project, target: "feature/quoted-$value")
        let deadline = ContinuousClock.now + .seconds(4)
        while coordinator.isExecuting, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let operation = try coordinator.operation(id)
        let savedSHA = try String(contentsOf: removed, encoding: .utf8)
        try #require(fixture.git(["status", "--porcelain"]).isEmpty)
        try #require(fixture.git(["stash", "list"]).isEmpty)
        try #require(fixture.git(["show", "\(savedSHA):unstaged.txt"]) == "source edit")
        #expect(operation.phase == .needsReview)
        #expect(coordinator.active?.id == id)
        #expect(try fixture.git(["branch", "--show-current"]) == project.branch)
    }
}
