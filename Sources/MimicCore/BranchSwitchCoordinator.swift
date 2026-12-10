// Created by Василий Маслов on 07.10.2026.
import Combine
import Foundation

/// One durable operation owns the checkout through scripted steps and external agent resolution.
@MainActor public final class BranchSwitchCoordinator: ObservableObject {
    @Published public private(set) var operations: [BranchSwitchOperation] = []
    @Published public private(set) var preferences: [String: Bool]
    public var onChange: (() -> Void)?
    public var openManualChat: ((URL) -> Bool)?
    public var mayStart: (() -> Bool)?
    /// Paused rebases do not own the checkout. Reserve it again before removing their worktree.
    public var reservePausedRebaseCancellation: ((BranchSwitchOperation) throws -> Void)?
    /// App-owned workspace suspension runs with checkout ownership held, immediately before filesystem changes.
    public var prepareCheckout: ((BranchSwitchOperation) async throws -> Void)?
    /// Reopens suspended workspaces only once Git has reached a terminal, verified state.
    public var restoreCheckout: ((BranchSwitchOperation) async throws -> Void)?
    /// Registered ownership enables cleanup; a binding identifies a related chat, never its activity state.
    public var worktreeOwner: ((String) -> (threadID: String?, mimicOwned: Bool))?
    public var active: BranchSwitchOperation? { self.operations.last(where: { $0.phase.holdsCheckout }) }
    public var hasPending: Bool { self.active != nil }
    public var isExecuting: Bool { self.execution != nil || self.isManagingPausedRebase }
    /// Paused rebase verification and cleanup never publish a checkout revision.
    public private(set) var isManagingPausedRebase = false
    /// Covers the synchronous admission gap before the release worker journals its first phase.
    public private(set) var releasingOperationID: UUID?
    /// Cleanup holds the same gate, but must not republish an old switch's branch into the project header.
    public private(set) var isArchiving = false
    private let defaults: UserDefaults
    private let git: BranchSwitchGit
    private var execution: Task<Void, Never>?

    public init(defaults: UserDefaults = .standard, temporaryRoot: URL = FileManager.default.temporaryDirectory) {
        self.defaults = defaults; self.git = BranchSwitchGit(temporaryRoot: temporaryRoot)
        self.preferences = defaults.dictionary(forKey: "branchRebasePreferences") as? [String: Bool] ?? [:]
        if let data = defaults.data(forKey: "branchSwitchOperations"), let saved = try? JSONDecoder().decode([BranchSwitchOperation].self, from: data) {
            self.operations = saved.map { record in
                var recovered = record
                if let error = recovered.error, BranchSwitchError.isIdentityDiagnostic(error) { recovered.error = "branch.error.identity" }
                if recovered.phase == .awaitingAgent, recovered.hasPausedRebase, recovered.ownerThreadID == nil,
                   ![.reserved, .sent, .unknown].contains(recovered.delivery) {
                    recovered.phase = .rebaseConflict
                    recovered.delivery = .pending
                } else if recovered.phase.holdsCheckout {
                    // Checking performs only Git reads. Its journal precedes all
                    // worktree/stash/ref mutations, so a stopped preflight has no
                    // checkout ownership to recover and must never run again.
                    let readOnly = recovered.phase == .checking && !recovered.didSwitch && !recovered.refUpdated
                        && recovered.worktree == nil && recovered.stashName == nil && recovered.stashSHA == nil
                        && recovered.conflict == nil && recovered.ownerThreadID == nil
                    recovered.phase = readOnly ? .cancelled : .needsReview; recovered.delivery = .unknown
                }
                return recovered
            }
            if let data = try? JSONEncoder().encode(self.operations) { self.defaults.set(data, forKey: "branchSwitchOperations") }
        }
    }

    // MARK: - Intent and local execution

    public func rebaseEnabled(path: String) -> Bool { self.preferences[self.canonical(path)] ?? false }
    public func setRebase(_ enabled: Bool, path: String) throws {
        guard !self.hasPending else { throw BranchSwitchError.blocked }
        self.preferences[self.canonical(path)] = enabled
        self.defaults.set(self.preferences, forKey: "branchRebasePreferences"); self.onChange?()
    }
    public func latest(path: String) -> BranchSwitchOperation? { self.operations.last { $0.source.path == self.canonical(path) } }

    /// Reusing a request ID returns the original operation; different intent is rejected.
    @discardableResult public func start(id: UUID, project: ProjectContext, target: String, threadID: String? = nil) throws -> BranchSwitchOperation {
        if let old = self.operations.first(where: { $0.id == id }) {
            guard old.source == project, old.selectionID == target, old.sourceThreadID == threadID else { throw BranchSwitchError.context }
            return old
        }
        guard !self.hasPending, !self.isExecuting, self.mayStart?() != false else { throw BranchSwitchError.blocked }
        guard !target.isEmpty, target.utf8.count <= 1024, !target.contains("\0") else { throw BranchSwitchError.missing }
        let record = BranchSwitchOperation(id: id, source: project, target: target, rebase: self.rebaseEnabled(path: project.path), sourceThreadID: threadID)
        let previous = self.latest(path: project.path)
        try self.save(record)
        self.execution = Task { [weak self] in
            guard let self else { return }
            if let previous, previous.phase == .rebaseConflict {
                _ = try? await self.git.cancel(previous, update: self.updater)
            }
            do { _ = try await self.git.prepare(record, update: self.updater) }
            catch { await self.failed(id: id, error: error) }
            await self.restorePresentation(id)
            self.execution = nil; self.onChange?()
        }
        return record
    }

    /// Restore terminal presentation leases after restart without admitting another checkout mutation.
    public func restoreCompletedPresentation() async {
        guard !self.hasPending, !self.isExecuting else { return }
        self.execution = Task { }; self.onChange?()
        defer { self.execution = nil; self.onChange?() }
        for operation in self.operations where !operation.phase.holdsCheckout { await self.restorePresentation(operation.id) }
    }

    public func operation(_ id: UUID) throws -> BranchSwitchOperation {
        guard let op = self.operations.first(where: { $0.id == id }) else { throw BranchSwitchError.missing }; return op
    }

    /// Called only from a human-facing confirmation after the app reserves its shared checkout gate.
    @discardableResult public func releaseWorktree(_ id: UUID, token: UUID, confirmed: Bool) throws -> BranchSwitchOperation {
        let op = try self.operation(id)
        guard confirmed else { throw BranchSwitchError.releaseConfirmation }
        guard op.worktreeRelease?.token == token else { throw BranchSwitchError.releaseChanged }
        if op.worktreeRelease?.released == true || self.releasingOperationID == id { return op }
        guard !self.isExecuting else { throw BranchSwitchError.blocked }
        guard op.phase == .awaitingWorktreeRelease, !self.hasPending, self.mayStart?() != false,
              op.worktreeRelease?.blockers.isEmpty == true else { throw BranchSwitchError.blocked }
        self.releasingOperationID = id
        self.execution = Task { [weak self] in
            guard let self else { return }
            do { _ = try await self.git.release(op, token: token, confirmed: confirmed, update: self.updater) }
            catch { await self.failed(id: id, error: error) }
            await self.restorePresentation(id)
            self.releasingOperationID = nil; self.execution = nil; self.onChange?()
        }
        self.onChange?(); return op
    }

    /// Cleanup is separate from switching and may never turn a successful checkout into a failed one.
    public func archiveWorktree(_ id: UUID) async throws {
        var op = try self.operation(id)
        if op.worktreeRelease?.archived == true { return }
        guard !self.hasPending, !self.isExecuting, let release = op.worktreeRelease,
              self.worktreeOwner?(release.path).mimicOwned == true else { throw BranchSwitchError.ownership }
        self.isArchiving = true; self.execution = Task { }; self.onChange?()
        defer { self.execution = nil; self.onChange?(); self.isArchiving = false }
        do {
            try await self.git.archiveReleasedWorktree(op)
            op.worktreeRelease?.archived = true; op.error = nil; try self.save(op)
        } catch {
            op.error = self.errorText(error); try self.save(op); throw error
        }
    }
    public func claim(_ id: UUID, threadID: String) throws -> BranchSwitchOperation {
        var op = try self.operation(id)
        guard !threadID.isEmpty, threadID.utf8.count <= 256, !self.isExecuting,
              [.awaitingAgent, .resolving].contains(op.phase), op.ownerThreadID == nil || op.ownerThreadID == threadID else { throw BranchSwitchError.ownership }
        op.ownerThreadID = threadID; op.phase = .resolving
        try self.save(op); return op
    }
    public func complete(_ id: UUID, threadID: String) async throws -> BranchSwitchOperation {
        let op = try self.operation(id)
        if op.phase == .succeeded, op.ownerThreadID == threadID { return op }
        guard self.execution == nil, op.phase == .resolving, op.ownerThreadID == threadID else { throw BranchSwitchError.ownership }
        // Reserve synchronously before awaiting Git, including duplicate calls from the same owner.
        self.execution = Task { }
        defer { self.execution = nil; self.onChange?() }
        do {
            _ = try await self.git.finish(op, update: self.updater)
            await self.restorePresentation(id)
            return try self.operation(id)
        }
        catch {
            var record = try self.operation(id); record.error = self.errorText(error); record.phase = (error as? BranchSwitchError) == .review ? .resolving : .needsReview
            try self.save(record); throw error
        }
    }
    public func cancel(_ id: UUID, threadID: String? = nil) async throws -> BranchSwitchOperation {
        let op = try self.operation(id)
        guard !self.isManagingPausedRebase else { throw BranchSwitchError.blocked }
        guard op.phase.holdsCheckout || [.awaitingWorktreeRelease, .rebaseConflict].contains(op.phase),
              op.ownerThreadID == nil || op.ownerThreadID == threadID || op.phase == .needsReview && threadID == nil else { throw BranchSwitchError.ownership }
        if op.phase == .rebaseConflict {
            guard !self.isExecuting, !self.hasPending else { throw BranchSwitchError.blocked }
            try self.reservePausedRebaseCancellation?(op)
            self.isManagingPausedRebase = true; self.onChange?()
            defer { self.isManagingPausedRebase = false; self.onChange?() }
            return try await self.git.cancel(op, update: self.updater)
        }
        if op.phase == .awaitingWorktreeRelease && self.releasingOperationID != id {
            var cancelled = op; cancelled.phase = .cancelled; try self.save(cancelled); return cancelled
        }
        if let execution = self.execution {
            guard op.ownerThreadID == nil else { throw BranchSwitchError.blocked }
            execution.cancel(); await execution.value
            return try self.operation(id)
        }
        self.execution = Task { }
        defer { self.execution = nil; self.onChange?() }
        _ = try await self.git.cancel(op, update: self.updater)
        await self.restorePresentation(id)
        return try self.operation(id)
    }

    // MARK: - User-initiated Codex handoff

    /// An older panel can finish a delivery it previously reserved.
    public func deliveryResult(_ id: UUID, threadID: String, sent: Bool) throws {
        var op = try self.operation(id)
        guard op.delivery == .reserved, op.deliveryThreadID == threadID else { throw BranchSwitchError.ownership }
        op.delivery = sent ? .sent : .unknown; try self.save(op)
    }

    public func openChat(_ id: UUID) async throws {
        var op = try self.operation(id)
        guard [.awaitingAgent, .rebaseConflict].contains(op.phase), op.ownerThreadID == nil,
              !self.isExecuting, ![.reserved, .sent, .unknown].contains(op.delivery),
              let url = BranchSwitchBridge.newChatURL(op) else { throw BranchSwitchError.ownership }
        let pausedRebase = op.phase == .rebaseConflict
        if pausedRebase {
            guard !self.hasPending, self.latest(path: op.source.path)?.id == id, self.mayStart?() != false else { throw BranchSwitchError.blocked }
            self.isManagingPausedRebase = true; self.onChange?()
        }
        defer {
            if pausedRebase { self.isManagingPausedRebase = false; self.onChange?() }
        }
        if pausedRebase { try await self.git.verifyPausedRebase(op, verifySource: true) }
        guard self.openManualChat?(url) == true else { throw BranchSwitchError.command("branch.codex.unavailable") }
        op.phase = .awaitingAgent; op.delivery = .manual; try self.save(op)
    }

    // MARK: - Journal and recovery

    private var updater: BranchSwitchGit.Update { { [weak self] op in try await self?.update(op) } }
    private func update(_ op: BranchSwitchOperation) async throws {
        var op = op
        if let release = op.worktreeRelease, let owner = self.worktreeOwner?(release.path) {
            op.worktreeRelease?.archiveThreadID = owner.threadID
            op.worktreeRelease?.mimicOwned = owner.mimicOwned
        }
        try self.save(op)
        if op.phase == .stashing && op.stashName == nil { try await self.prepareCheckout?(op) }
    }
    private func restorePresentation(_ id: UUID) async {
        guard var op = try? self.operation(id), !op.phase.holdsCheckout else { return }
        do { try await self.restoreCheckout?(op) }
        catch { op.error = self.errorText(error); try? self.save(op) }
    }
    private func save(_ initial: BranchSwitchOperation) throws {
        var op = initial
        if op.phase == .succeeded {
            op.completedAt = self.operations.first(where: { $0.id == op.id })?.completedAt ?? op.completedAt ?? Date()
        }
        var next = self.operations
        if let index = next.firstIndex(where: { $0.id == op.id }) { next[index] = op } else { next.append(op) }
        if next.count > 100 { next.removeFirst(next.count - 100) }
        let data = try JSONEncoder().encode(next)
        self.defaults.set(data, forKey: "branchSwitchOperations")
        self.operations = next; self.onChange?()
    }
    private func failed(id: UUID, error: any Error) async {
        guard var op = try? self.operation(id) else { return }
        op.error = self.errorText(error)
        _ = await self.git.recover(op, cancelled: error is CancellationError || Task.isCancelled, update: self.updater)
    }
    private func errorText(_ error: any Error) -> String {
        if case let BranchSwitchError.command(output) = error {
            if BranchSwitchError.isIdentityDiagnostic(output) { return "branch.error.identity" }
            return DiagnosticText.bounded(DiagnosticText.clean(output), limit: 2000).text }
        if let error = error as? BranchSwitchError { return "branch.error." + String(describing: error) }
        return error is CancellationError ? "branch.cancelled" : "branch.error"
    }
    private func canonical(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path }
}
