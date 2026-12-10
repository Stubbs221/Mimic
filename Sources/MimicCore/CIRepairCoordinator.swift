//
//  CIRepairCoordinator.swift
//  MimicCore
//
//  Created by Василий Маслов on 29.10.2026.
import Combine
import Foundation

/// Delivery and progress survive panel lifetimes. Only an explicitly targeted chat can claim a request.
@MainActor public final class CIRepairCoordinator: ObservableObject {
    @Published public private(set) var sessions: [CIRepairSession] = []
    public let store: CIRepairStore
    public let git = CIRepairGit()
    public var busy: Set<UUID> = []
    private var interruptionRevisions: [UUID: UUID] = [:]
    public struct Panel: Identifiable, Sendable {
        public var id: String
        public var checkout: String
        public var checkedAt: Date
        public var title: String { (OpenCodeMimic.panelSurface(threadID: id) == .openCode ? "Чат OpenCode · " : "Чат Codex · ") + String(id.suffix(8)) }
    }
    private var panels: [String: Panel] = [:]
    public init(root: URL) {
        self.store = CIRepairStore(root: root)
        let paths = (try? FileManager.default.contentsOfDirectory(at: store.root, includingPropertiesForKeys: nil)) ?? []
        for path in paths.prefix(256) {
            guard let id = UUID(uuidString: path.deletingPathExtension().lastPathComponent), var session = try? store.load(id) else { continue }
            if !session.finished, !session.awaitingDraft, session.stage != "blocked" || session.sending {
                if session.stage != "blocked" { session.stage = "interrupted" }
                if session.sending { session.blockerCode = "delivery" }
                session.delivery = "unknown"
                try? store.save(session)
            }
            sessions.append(session)
        }
        sessions.sort { $0.updatedAt < $1.updatedAt }
    }
    public func save(_ value: CIRepairSession) throws {
        var value = value; value.updatedAt = .now; try store.save(value)
        if let index = sessions.firstIndex(where: { $0.id == value.id }) { sessions[index] = value }
        else { sessions.append(value) }
    }

    /// In-flight requests compare this revision so reopening a workflow cannot admit an older request.
    package func interruptionRevision(for id: UUID) -> UUID? { interruptionRevisions[id] }

    package func interrupt(_ id: UUID) throws -> CIRepairSession {
        var session = try store.load(id)
        guard session.canStop, !busy.contains(id) else { throw CIRepairError.busy }
        session.stage = session.awaitingDraft && session.stage == "created" ? "cancelled" : "interrupted"
        session.delivery = "unknown"
        session.draftToken = nil
        session.blockerCode = nil
        try save(session)
        interruptionRevisions[id] = UUID()
        return session
    }
    public func heartbeat(thread: String, checkout: String, canSend: Bool) {
        panels[thread] = canSend ? .init(id: thread, checkout: checkout, checkedAt: .now) : nil
    }

    /// Persist ownership before claim awaits CI, so simultaneous callers cannot redeem one draft twice.
    package func redeemDraft(_ session: CIRepairSession, token: UUID, thread: String, checkout: String?, profileRevision: String?) throws -> CIRepairSession {
        var current = try store.load(session.id)
        guard current.awaitingDraft, current.draftToken == token,
              current.snapshot.project.path == checkout, current.profileRevision == profileRevision,
              !busy.contains(current.id) else { throw BuildError.notFound }
        current.owner = thread
        current.delivery = "sent"
        current.draftToken = nil
        try save(current)
        return current
    }
    public func availablePanels(checkout: String) -> [Panel] {
        panels.values.filter { panel in (panel.checkout == checkout || sessions.contains { $0.snapshot.project.path == checkout && $0.worktree == panel.checkout && $0.owner == panel.id }) && Date().timeIntervalSince(panel.checkedAt) < 15 }.sorted { $0.id < $1.id }
    }
    public func reserveDelivery(thread: String, checkout: String) throws -> CIRepairSession? {
        guard var session = sessions.first(where: {
            $0.owner == thread && ($0.snapshot.project.path == checkout || $0.worktree == checkout) && $0.delivery == "pending" && !$0.finished
        }) else { return nil }
        session.delivery = "sending"; try save(session); return session
    }
    public func deliveryResult(id: UUID, thread: String, sent: Bool) throws {
        var session = try store.load(id)
        guard session.owner == thread, session.delivery == "sending" else { throw CIRepairError.context }
        session.delivery = sent ? "sent" : "unknown"
        if !sent {
            session.stage = "interrupted"
            session.blockerCode = "delivery"
        }
        try save(session)
    }

    /// Use the run, account, and checkout together when choosing a result or a session to resume.
    public func latest(for summary: CICompactSummary) -> CIRepairSession? {
        sessions.filter { $0.snapshot.summary.identity == summary.identity && $0.snapshot.project.path == summary.checkout }
            .max { $0.updatedAt < $1.updatedAt }
    }
}
