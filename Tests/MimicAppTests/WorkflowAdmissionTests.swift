//
//  WorkflowAdmissionTests.swift
//  MimicAppTests
//
//  Created by Василий Маслов on 28.10.2026.
import AppKit
import Darwin
import Foundation
import os
import SQLite3
import Testing
import MimicCore
@testable import Mimic

@Suite(.serialized) @MainActor struct WorkflowAdmissionTests {
    @MainActor private struct Fixture {
        let root: URL
        let project: ProjectContext
        let defaults: UserDefaults
        let suite: String
        let builds: BuildCoordinator
        let parameters = BuildParameters(scheme: "Fixture", destinationID: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")
        init(helper: URL = .init(fileURLWithPath: "/missing"), reader: @escaping @Sendable (BuildActivity, Data) -> BuildResult = { BuildResultReader.read(record: $0, output: $1) }) throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("WorkflowAdmission-" + UUID().uuidString)
            let checkout = root.appendingPathComponent("checkout")
            try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
            for arguments in [["init", "-b", "main"], ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "--allow-empty", "-m", "Fixture"]] { try #require(EnvironmentInspector.capture("/usr/bin/git", arguments, directory: checkout.path).0 == 0) }
            project = try EnvironmentInspector.project(path: checkout.path, developerDirectory: "/fixture/Developer")
            suite = UUID().uuidString; defaults = try #require(UserDefaults(suiteName: suite))
            builds = BuildCoordinator(directory: root.appendingPathComponent("state"), helper: helper, defaults: defaults, inspect: { value in try await Task.sleep(for: .milliseconds(40)); return value }, resolveDeveloper: { _ in "/fixture/Developer" }, makeCommand: { record, _ in
                .init(executable: "/bin/bash", arguments: ["-c", "printf '** TEST SUCCEEDED **\\n'"], directory: record.project.path, environment: ["PATH": "/usr/bin:/bin"])
            }, discover: { _, _, _, _, _ in
                var catalogue = BuildCatalogue(); catalogue.schemes = ["Fixture"]; catalogue.configurations = ["Debug"]; catalogue.destinations = [.init(id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", name: "Fixture")]; return catalogue
            }, readResult: reader)
            let project = project
            builds.currentProject = { project }; builds.schedule = { }
        }
        func cleanup() { builds.stop(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
    }
    @Test func simultaneousIdenticalRequestsCoalesceAndAnotherIDIsBusy() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let id = UUID()
        let first = Task { try await fixture.builds.submit(id: id, project: fixture.project, parameters: fixture.parameters, source: "Fixture", owner: "one") }
        while fixture.builds.admittingCount == 0 { await Task.yield() }
        let repeated = Task { try await fixture.builds.submit(id: id, project: fixture.project, parameters: fixture.parameters, source: "Fixture", owner: "one") }
        do { _ = try await fixture.builds.submit(id: UUID(), project: fixture.project, parameters: fixture.parameters, source: "Fixture", owner: "one"); Issue.record("duplicate queued") }
        catch let error as WorkflowFieldError { #expect(error.code == "busy" && error.existingActivityID == id) }
        #expect(try await first.value.id == repeated.value.id)
        #expect(fixture.builds.records.count == 1)
        await #expect(throws: BuildError.duplicate) { try await fixture.builds.submit(id: id, project: fixture.project, parameters: fixture.parameters, source: "Fixture", owner: "other") }
    }

    @Test func stoppingWorkflowDuringJournalWritePublishesOnlyCancelledRecord() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state"), store = BuildHistoryStore(directory: state)
        let unrelated = try await fixture.builds.submit(id: UUID(), project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        let workflow = UUID()
        let queued = try await fixture.builds.submit(id: UUID(), project: fixture.project, parameters: fixture.parameters, source: "Fixture", workflowID: workflow.uuidString, owner: "one", enqueue: true)
        var database: OpaquePointer?
        try #require(sqlite3_open_v2(store.directory.appendingPathComponent(BuildHistoryStore.requestJournalName).path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(database) }
        try #require(sqlite3_exec(database, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)
        let id = UUID()
        var authorizations = 0
        let admission = Task {
            try await fixture.builds.submit(id: id, project: fixture.project, parameters: fixture.parameters, source: "Fixture", workflowID: workflow.uuidString, owner: "one", enqueue: true, authorize: { authorizations += 1 })
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while authorizations < 2 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
        #expect(authorizations == 2 && fixture.builds.activity(id) == nil)
        fixture.builds.interruptWorkflow(workflow)
        try #require(sqlite3_exec(database, "ROLLBACK", nil, nil, nil) == SQLITE_OK)
        let saved = try await admission.value
        #expect(saved.status == .cancelled && saved.cancellationOutcome == "cancelledBeforeStart" && saved.startedAt == nil)
        #expect(fixture.builds.activity(queued.id)?.status == .cancelled)
        #expect(fixture.builds.activity(unrelated.id)?.status == .queued)
        let snapshot = await BuildCoordinator.loadHistory(directory: state)
        #expect(snapshot.records.first { $0.id == id }?.status == .cancelled)
        #expect(snapshot.ledger[id.uuidString]?.record?.status == .cancelled)
    }
    @Test func observersSeeQueuedUntilCancellationIsDurable() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state")
        let builds = fixture.builds
        let record = try await builds.submit(id: UUID(), project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        let journal = BuildHistoryStore(directory: state).directory.appendingPathComponent(BuildHistoryStore.requestJournalName)
        var database: OpaquePointer?
        try #require(sqlite3_open_v2(journal.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(database) }
        try #require(sqlite3_exec(database, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)

        builds.cancel(record.id)
        #expect(builds.next == nil)
        builds.start(record)
        #expect(builds.active == nil)
        let pending = try await builds.waitForActivity(record.id, afterRevision: record.stateRevision, timeoutMs: 0)
        #expect(pending.timedOut && pending.activity.status == .queued)

        try #require(sqlite3_exec(database, "ROLLBACK", nil, nil, nil) == SQLITE_OK)
        let confirmed = try await builds.waitForActivity(record.id, afterRevision: record.stateRevision, timeoutMs: 1000)
        #expect(!confirmed.timedOut && confirmed.activity.status == .cancelled)
        #expect(BuildBridge.metadata(confirmed.activity)["phase"].string == "build.phase.cancelled")
        let restored = await BuildCoordinator.loadHistory(directory: state)
        #expect(restored.records.first { $0.id == record.id }?.status == .cancelled)
        #expect(restored.ledger[record.id.uuidString]?.record?.status == .cancelled)
    }

    @Test func restoresCancelledPhaseForVisibleAndEvictedLegacyRequests() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state")
        let store = BuildHistoryStore(directory: state)
        func cancelled() -> BuildActivity {
            var record = BuildActivity(project: fixture.project, parameters: fixture.parameters, source: "Fixture")
            record.status = .cancelled
            record.cancellationOutcome = "cancelledBeforeStart"
            return record
        }
        let visible = cancelled(), evicted = cancelled()
        try store.save([visible])
        let journal = BuildRequestJournal<BuildCoordinator.Admission>(directory: store.directory)
        try journal.save([evicted.id.uuidString: .init(project: evicted.project, parameters: evicted.parameters,
                                                      source: evicted.source, record: evicted)])
        let snapshot = await BuildCoordinator.loadHistory(directory: state)
        let restored = BuildCoordinator(directory: state, helper: URL(fileURLWithPath: "/missing"),
                                        defaults: fixture.defaults, history: snapshot)
        for id in [visible.id, evicted.id] {
            let record = try #require(restored.activity(id))
            #expect(record.status == .cancelled && record.phase == "build.phase.cancelled")
        }
        try await restored.flushHistory()
        #expect(try journal.load()[evicted.id.uuidString]?.record?.phase == "build.phase.cancelled")
    }

    @Test func explicitEnqueueBudgetAndOwnerScopedCancellationSurviveRestart() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let workflow = UUID().uuidString
        let legacyID = UUID(), state = fixture.root.appendingPathComponent("state")
        let store = BuildHistoryStore(directory: state)
        let legacyPath = store.directory.appendingPathComponent("workflow-cancellations.json")
        let legacyResult: BridgeValue = .object(["owner": .string("one"), "workflowID": .string(workflow), "cancelled": .array([])])
        let legacyBytes = try JSONEncoder().encode([legacyID.uuidString: legacyResult])
        var ids: [UUID] = []
        for _ in 0..<3 {
            let record = try await fixture.builds.submit(id: UUID(), project: fixture.project, parameters: fixture.parameters, source: "Fixture", workflowID: workflow, owner: "one", enqueue: true)
            ids.append(record.id)
        }
        do { _ = try await fixture.builds.submit(id: UUID(), project: fixture.project, parameters: fixture.parameters, source: "Fixture", workflowID: workflow, owner: "one", enqueue: true); Issue.record("fourth queued") }
        catch let error as WorkflowFieldError { #expect(error.code == "pendingBudget") }
        let foreign = try await fixture.builds.submit(id: UUID(), project: fixture.project, parameters: fixture.parameters, source: "Fixture", workflowID: workflow, owner: "other", enqueue: true)
        try legacyBytes.write(to: legacyPath)
        #expect(try await fixture.builds.cancelWorkflowPending(workflow, owner: "one", requestID: legacyID) == legacyResult)
        let cancellation = UUID(), first = try await fixture.builds.cancelWorkflowPending(workflow, owner: "one", requestID: cancellation)
        #expect(first["cancelled"].array?.count == 3)
        #expect(fixture.builds.activity(foreign.id)?.status == .queued)
        #expect(try await fixture.builds.cancelWorkflowPending(workflow, owner: "one", requestID: cancellation) == first)
        await #expect(throws: BuildError.duplicate) { try await fixture.builds.cancelWorkflowPending(workflow, owner: "other", requestID: cancellation) }
        let restored = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults)
        #expect(try await restored.cancelWorkflowPending(workflow, owner: "one", requestID: cancellation) == first)
        #expect(try await restored.cancelWorkflowPending(workflow, owner: "one", requestID: legacyID) == legacyResult)
        #expect(try Data(contentsOf: legacyPath) == legacyBytes)
        #expect(restored.activity(ids[0])?.owner == "one")
    }

    @Test func workflowCancellationReceiptSurvivesFailureToPublishHistory() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let workflow = UUID().uuidString, request = UUID()
        let state = fixture.root.appendingPathComponent("state")
        let store = BuildHistoryStore(directory: state)
        let snapshotPath = store.directory.appendingPathComponent("history.json")
        let original = try await fixture.builds.submit(id: UUID(), project: fixture.project, parameters: fixture.parameters,
                                                       source: "Fixture", workflowID: workflow, owner: "one", enqueue: true)
        let staleSnapshot = try Data(contentsOf: snapshotPath)
        try FileManager.default.removeItem(at: snapshotPath)
        try FileManager.default.createDirectory(at: snapshotPath, withIntermediateDirectories: false)

        await #expect(throws: (any Error).self) {
            try await fixture.builds.cancelWorkflowPending(workflow, owner: "one", requestID: request)
        }
        let journal = BuildRequestJournal<BuildCoordinator.Admission>(directory: store.directory)
        #expect(try journal.load()[original.id.uuidString]?.record?.status == .cancelled)
        let receipt = try #require(try journal.loadWorkflowCancellations()[request.uuidString])
        #expect(receipt["cancelled"].array == [.string(original.id.uuidString)])

        try FileManager.default.removeItem(at: snapshotPath)
        try await fixture.builds.flushHistory()
        try staleSnapshot.write(to: snapshotPath, options: .atomic)
        let restored = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults,
                                        inspect: { $0 }, resolveDeveloper: { _ in "/fixture/Developer" }, discover: { _, _, _, _, _ in
            var catalogue = BuildCatalogue()
            catalogue.schemes = ["Fixture"]
            catalogue.configurations = ["Debug"]
            catalogue.destinations = [.init(id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", name: "Fixture")]
            return catalogue
        })
        restored.currentProject = { fixture.project }
        let later = try await restored.submit(id: UUID(), project: fixture.project, parameters: fixture.parameters,
                                            source: "Fixture", workflowID: workflow, owner: "one", enqueue: true)
        #expect(restored.activity(original.id)?.status == .cancelled)
        #expect(try await restored.cancelWorkflowPending(workflow, owner: "one", requestID: request) == receipt)
        #expect(restored.activity(later.id)?.status == .queued)
    }

    @Test func unreadableLegacyArchiveBlocksAdmissionUntilTheOriginalReceiptCanBeRecovered() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state")
        let store = BuildHistoryStore(directory: state)
        let id = UUID()
        var original = BuildActivity(id: id, project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        original.status = .succeeded
        original.startedAt = Date(timeIntervalSince1970: 100)
        original.finishedAt = Date(timeIntervalSince1970: 110)
        original.stateRevision = 8
        original.owner = "one"
        try store.saveSnapshot([])
        let archive = store.directory.appendingPathComponent("requests.json")
        let receipt = BuildCoordinator.Admission(project: original.project, parameters: original.parameters, source: original.source, record: original)
        let archiveBytes = try JSONEncoder().encode([id.uuidString: receipt])
        try Data("unreadable at startup".utf8).write(to: archive)
        let restored = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults,
                                        inspect: { _ in throw BuildError.context })
        restored.currentProject = { fixture.project }
        try #require(!restored.historyLoadedCompletely && restored.activity(id) == nil)

        await #expect(throws: BuildError.historyUnavailable) {
            try await restored.submit(id: id, project: fixture.project, parameters: fixture.parameters, source: "Fixture", owner: "one")
        }
        try archiveBytes.write(to: archive, options: .atomic)
        let replay = try await restored.submit(id: id, project: fixture.project, parameters: fixture.parameters, source: "Fixture", owner: "one")
        #expect(replay.status == .succeeded && replay.startedAt == original.startedAt && replay.stateRevision == 8)
        restored.start(replay)
        #expect(restored.next == nil && restored.active == nil)
        let journal = BuildRequestJournal<BuildCoordinator.Admission>(directory: store.directory)
        #expect(try journal.load()[id.uuidString] == nil)
    }

    @Test(arguments: BuildBackend.allCases)
    func replayKnownProvisionalBuildPrefersOutcomeAfterJournalRecovers(backend: BuildBackend) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state")
        let store = BuildHistoryStore(directory: state)
        let parameters = backend == .cli ? fixture.parameters : BuildParameters(backend: .xcodeMCP, configuration: "", workspaceTab: "fixture")
        var running = BuildActivity(project: fixture.project, parameters: parameters, source: "Fixture")
        running.status = .running
        running.startedAt = Date(timeIntervalSince1970: 100)
        running.stateRevision = 6
        try store.saveSnapshot([running])
        var finished = running
        finished.status = .succeeded
        finished.phase = "build.phase.succeeded"
        finished.finishedAt = Date(timeIntervalSince1970: 110)
        finished.stateRevision = 9
        let journal = BuildRequestJournal<BuildCoordinator.Admission>(directory: store.directory)
        let key = finished.id.uuidString
        try journal.save([key: .init(project: finished.project, parameters: parameters, source: finished.source, record: finished)])
        let path = store.directory.appendingPathComponent(BuildHistoryStore.requestJournalName)
        let unavailableJournal = store.directory.appendingPathComponent("unavailable.sqlite")
        try FileManager.default.moveItem(at: path, to: unavailableJournal)
        try Data("unreadable at startup".utf8).write(to: path)
        let restored = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults,
                                        inspect: { _ in throw BuildError.context })
        try #require(!restored.historyLoadedCompletely)
        try #require(restored.activity(finished.id)?.status == (backend == .cli ? .interrupted : .unknown))
        await #expect(throws: BuildError.historyUnavailable) {
            try await restored.submit(id: finished.id, project: finished.project, parameters: parameters, source: finished.source)
        }

        _ = try FileManager.default.replaceItemAt(path, withItemAt: unavailableJournal)
        let replay = try await restored.submit(id: finished.id, project: finished.project, parameters: parameters, source: finished.source)
        #expect(replay.status == .succeeded && replay.stateRevision == 9)
        #expect(restored.activity(finished.id)?.status == .succeeded && !restored.busy)
        #expect(try journal.load()[key]?.record?.status == .succeeded)
    }

    @Test func laterAdmissionCannotDisplaceFirstCallerAfterPartialStartup() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state")
        let store = BuildHistoryStore(directory: state)
        var archived = BuildActivity(project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        archived.status = .succeeded
        let journal = BuildRequestJournal<BuildCoordinator.Admission>(directory: store.directory)
        try journal.save([archived.id.uuidString: .init(project: archived.project, parameters: archived.parameters, source: archived.source, record: archived)])
        let legacy = store.directory.appendingPathComponent("requests.json")
        try Data("unreadable at startup".utf8).write(to: legacy)
        let restored = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults,
                                        inspect: { $0 }, resolveDeveloper: { _ in "/fixture/Developer" }, discover: { _, _, _, _, _ in
            var catalogue = BuildCatalogue()
            catalogue.schemes = ["Fixture"]
            catalogue.configurations = ["Debug"]
            catalogue.destinations = [.init(id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", name: "Fixture")]
            return catalogue
        })
        restored.currentProject = { fixture.project }
        try #require(!restored.historyLoadedCompletely)
        try FileManager.default.removeItem(at: legacy)

        let firstID = UUID(), secondID = UUID()
        var preparation: CheckedContinuation<Void, Never>?
        restored.checkPreparation = { _, _, id in
            if id == firstID { await withCheckedContinuation { preparation = $0 } }
        }
        defer { preparation?.resume() }
        var firstFinished = false
        let first = Task {
            defer { firstFinished = true }
            return try await restored.submit(id: firstID, project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        }
        let preparationDeadline = ContinuousClock.now + .seconds(5)
        while preparation == nil && ContinuousClock.now < preparationDeadline { try await Task.sleep(for: .milliseconds(2)) }
        let proceed = try #require(preparation)

        var database: OpaquePointer?
        let journalPath = store.directory.appendingPathComponent(BuildHistoryStore.requestJournalName).path
        try #require(sqlite3_open_v2(journalPath, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(database) }
        try #require(sqlite3_exec(database, "BEGIN EXCLUSIVE", nil, nil, nil) == SQLITE_OK)
        var secondFinished = false
        let second = Task {
            defer { secondFinished = true }
            return try await restored.submit(id: secondID, project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        }
        let admissionDeadline = ContinuousClock.now + .seconds(5)
        while !secondFinished && restored.admittingCount < 2 && ContinuousClock.now < admissionDeadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        preparation = nil
        proceed.resume()
        while !firstFinished && !restored.hasUnflushedHistory && ContinuousClock.now < admissionDeadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        try #require(sqlite3_exec(database, "ROLLBACK", nil, nil, nil) == SQLITE_OK)

        let admitted = try await first.value
        #expect(admitted.id == firstID && admitted.status == .queued)
        do {
            _ = try await second.value
            Issue.record("The later request should find the first reservation busy")
        } catch let error as WorkflowFieldError {
            #expect(error.code == "busy" && error.existingActivityID == firstID)
        }
    }

    @Test func ledgerOnlyAdmissionRecoversAsInterruptedAndNeverReplaysExecution() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state")
        let store = BuildHistoryStore(directory: state)
        var queued = BuildActivity(project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        queued.owner = "one"; queued.stateRevision = 1
        var finished = BuildActivity(project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        finished.status = .succeeded
        let records = [queued, finished]
        let ledger = Dictionary(uniqueKeysWithValues: records.map { record in
            (record.id.uuidString, BuildCoordinator.Admission(project: record.project, parameters: record.parameters, source: record.source, record: record))
        })
        try store.save([])
        try JSONEncoder().encode(ledger).write(to: store.directory.appendingPathComponent("requests.json"))

        let history = await BuildCoordinator.loadHistory(directory: state)
        let restored = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults, history: history, discoveryService: BuildDiscovery())
        let replay = try await restored.submit(id: queued.id, project: queued.project, parameters: queued.parameters, source: queued.source, owner: "one")
        #expect(replay.status == .interrupted && replay.stateRevision == 2)
        #expect(replay.startedAt == nil && replay.finishedAt != nil && replay.tracking == .lost)
        #expect(restored.next == nil && !restored.hasPending)
        #expect(restored.records.map(\.id) == [queued.id])
        #expect(restored.activity(finished.id)?.status == .succeeded)
        await #expect(throws: BuildError.duplicate) {
            try await restored.submit(id: queued.id, project: queued.project, parameters: queued.parameters, source: queued.source, owner: "another")
        }
        try await restored.flushHistory()
        #expect(try store.load().first?.stateRevision == 2)
        let reopened = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults, discoveryService: BuildDiscovery())
        #expect(reopened.activity(queued.id)?.stateRevision == 2)
        try await reopened.flushHistory()
    }

    @Test(arguments: BuildBackend.allCases, [false, true])
    func sqliteSuccessSupersedesRecoveredSnapshotAfterRestart(backend: BuildBackend, hasRecoveryRevision: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state")
        let store = BuildHistoryStore(directory: state)
        let startedAt = Date(timeIntervalSince1970: 100)
        let parameters = backend == .cli ? fixture.parameters : BuildParameters(backend: .xcodeMCP, configuration: "", workspaceTab: "fixture")
        var running = BuildActivity(project: fixture.project, parameters: parameters, source: "Fixture", createdAt: startedAt)
        running.status = .running
        running.startedAt = startedAt
        running.stateRevision = 7
        var recovered = BuildHistoryStore.recoverAfterRestart(running, at: startedAt.addingTimeInterval(20))
        try #require(recovered.status == (backend == .cli ? .interrupted : .unknown))
        if !hasRecoveryRevision { recovered.restartRecoveryRevision = nil }
        try store.saveSnapshot([recovered])

        var finished = running
        finished.status = .succeeded
        finished.phase = "build.phase.succeeded"
        finished.finishedAt = startedAt.addingTimeInterval(10)
        finished.stateRevision = 8
        let receipt = BuildCoordinator.Admission(project: finished.project, parameters: finished.parameters,
                                                 source: finished.source, record: finished)
        let journal = BuildRequestJournal<BuildCoordinator.Admission>(directory: store.directory)
        try journal.save([finished.id.uuidString: receipt])

        let restored = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults)
        #expect(restored.activity(finished.id)?.status == .succeeded)
        #expect(!restored.busy)
        try await restored.flushHistory()
        let persisted = try journal.load()
        #expect(persisted[finished.id.uuidString]?.record?.status == .succeeded)
        #expect(try store.loadSnapshot().first?.status == .succeeded)
    }

    @Test(arguments: [BuildStatus.succeeded, .failed, .cancelled], [XcodeRecoveryObservation.State.unavailable, .idle])
    func xcodeCheckAfterPartialHistoryLoadPreservesDurableOutcome(status: BuildStatus, observation: XcodeRecoveryObservation.State) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state")
        let store = BuildHistoryStore(directory: state)
        let startedAt = Date(timeIntervalSince1970: 100)
        let parameters = BuildParameters(backend: .xcodeMCP, configuration: "", workspaceTab: "fixture")
        var running = BuildActivity(project: fixture.project, parameters: parameters, source: "Fixture", createdAt: startedAt)
        running.status = .running
        running.startedAt = startedAt
        running.stateRevision = 7
        try store.saveSnapshot([running])

        var finished = running
        finished.status = status
        finished.phase = "build.phase." + status.rawValue
        finished.finishedAt = startedAt.addingTimeInterval(10)
        finished.stateRevision = 8
        let journal = BuildRequestJournal<BuildCoordinator.Admission>(directory: store.directory)
        let key = finished.id.uuidString
        try journal.save([key: .init(project: finished.project, parameters: finished.parameters, source: finished.source, record: finished)])
        let journalPath = store.directory.appendingPathComponent(BuildHistoryStore.requestJournalName)
        let savedJournal = store.directory.appendingPathComponent("saved-journal.sqlite")
        try FileManager.default.moveItem(at: journalPath, to: savedJournal)
        try Data("unreadable on startup".utf8).write(to: journalPath)

        let restored = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults)
        try #require(!restored.historyLoadedCompletely && restored.busy)
        var stale = try #require(restored.activity(finished.id))
        try #require(stale.status == .unknown)
        restored.inspectXcodeState = { _ in
            do { _ = try FileManager.default.replaceItemAt(journalPath, withItemAt: savedJournal) }
            catch { Issue.record("Could not restore the journal: \(error)") }
            return .init(observation)
        }
        var scheduled = 0
        restored.schedule = { scheduled += 1 }
        #expect(try await restored.checkUnknown(finished.id).state == observation)
        try await restored.flushHistory()

        #expect(try journal.load()[key]?.record?.status == status)
        #expect(try store.loadSnapshot().first?.status == status)
        #expect(restored.activity(finished.id)?.status == status)
        #expect(restored.activity(finished.id)?.stateRevision == 8)
        #expect(!restored.busy && scheduled == 1)

        // A snapshot from an earlier version can already contain a later queue check.
        stale.xcodeRecovery = .init(observation)
        stale.stateRevision = 9
        try store.saveSnapshot([stale])
        let reloaded = await BuildCoordinator.loadHistory(directory: state)
        #expect(reloaded.records.first?.status == status)
    }

    @Test func orphanPruningFailureDoesNotRollBackAdmission() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state"), store = BuildHistoryStore(directory: state)
        try store.save([])
        let orphan = store.logURL(UUID()), removable = store.logURL(UUID())
        try Data().write(to: orphan); try Data().write(to: removable)
        try #require(chflags(orphan.path, UInt32(UF_IMMUTABLE)) == 0)
        defer { _ = chflags(orphan.path, 0) }
        let request = UUID()
        let queued = try await fixture.builds.submit(id: request, project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        #expect(queued.status == .queued)
        #expect(FileManager.default.fileExists(atPath: orphan.path))
        #expect(!FileManager.default.fileExists(atPath: removable.path))
        let restored = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults)
        let replay = try await restored.submit(id: request, project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        #expect(replay.status == .interrupted)
        #expect(restored.records.map(\.id) == [request] && restored.next == nil)
        restored.start(queued)
        #expect(restored.active == nil)
        try await restored.flushHistory()
    }

    @Test func historyOnlyDuplicateRestoresOneReplayIdentity() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state"), store = BuildHistoryStore(directory: state)
        var record = BuildActivity(project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        let duplicate = record
        record.status = .succeeded; record.startedAt = Date(); record.finishedAt = Date()
        try store.save([record, duplicate])
        let restored = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults)
        let replay = try await restored.submit(id: record.id, project: record.project, parameters: record.parameters, source: record.source)
        #expect(replay.status == .succeeded && restored.next == nil)
        try await restored.flushHistory()
        #expect(try store.load().map(\.id) == [record.id])
    }

    @Test func changedRequestRowsDoNotRewriteTheLegacyArchiveAndSurviveRestart() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state"), store = BuildHistoryStore(directory: state)
        try store.save([])
        var old = BuildActivity(project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        old.status = .succeeded
        let key = old.id.uuidString, path = store.directory.appendingPathComponent("requests.json")
        let legacy = try JSONEncoder().encode([key: BuildCoordinator.Admission(project: old.project, parameters: old.parameters, source: old.source, record: old)])
        try legacy.write(to: path)
        let journal = BuildRequestJournal<BuildCoordinator.Admission>(directory: store.directory)

        let first = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults, inspect: { $0 })
        first.currentProject = { old.project }
        let id = UUID()
        let queued = try await first.submit(id: id, project: old.project, parameters: old.parameters, source: "Fixture")
        #expect(try Set(journal.load().keys) == [id.uuidString])
        first.cancel(id)
        try await first.flushHistory()
        #expect(try Data(contentsOf: path) == legacy)
        // Simulate a stop after the changed request row was durable and before history was replaced.
        try store.saveSnapshot([queued])
        let restored = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults)
        #expect(restored.activity(old.id)?.status == .succeeded)
        #expect(try await restored.submit(id: id, project: old.project, parameters: old.parameters, source: "Fixture").status == .cancelled)
        try await restored.flushHistory()
    }

    @Test func requestInsertRollsBackWhenPublishingHistoryFails() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state"), store = BuildHistoryStore(directory: state)
        let snapshot = store.directory.appendingPathComponent("history.json")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        let id = UUID(), journal = BuildRequestJournal<BuildCoordinator.Admission>(directory: store.directory)
        await #expect(throws: (any Error).self) {
            try await fixture.builds.submit(id: id, project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        }
        #expect(try journal.load().isEmpty)
        #expect(fixture.builds.activity(id) == nil)
        try FileManager.default.removeItem(at: snapshot)
        #expect(try await fixture.builds.submit(id: id, project: fixture.project, parameters: fixture.parameters, source: "Fixture").status == .queued)
        #expect(try journal.load()[id.uuidString]?.record?.status == .queued)
    }

    @Test func concurrentLegacyResultReadsShareExtractionAndPersistence() async throws {
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state"), store = BuildHistoryStore(directory: state)
        var activity = BuildActivity(project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        activity.status = .succeeded
        try store.save([activity])
        let restored = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults, readResult: { _, _ in
            reads.withLock { $0 += 1 }
            Thread.sleep(forTimeInterval: 0.05)
            var result = BuildResult(); result.processOutcome = "fixture"
            return result
        })
        let id = activity.id
        async let first = restored.result(id)
        async let second = restored.result(id)
        let (firstResult, secondResult) = try await (first, second)
        #expect(firstResult.processOutcome == "fixture" && secondResult.processOutcome == "fixture")
        #expect(try BuildResultStore(root: store.directory).load(id)?.processOutcome == "fixture")
        #expect(reads.withLock { $0 } == 1)
        #expect(!restored.artifactInUse(id))
        try await restored.flushHistory()
    }

    @Test func cancellationAfterProcessExitKeepsFactsAndExtractsOnlyOnceAcrossRestart() async throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let helper = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MIMIC_HOST"] ?? repo.appendingPathComponent(".build/debug/TaskHost").path)
        try #require(FileManager.default.isExecutableFile(atPath: helper.path))
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let fixture = try Fixture(helper: helper, reader: { record, output in
            reads.withLock { $0 += 1 }
            Thread.sleep(forTimeInterval: 0.3)
            return BuildResultReader.read(record: record, output: output)
        })
        defer { fixture.cleanup() }
        let record = try await fixture.builds.submit(id: UUID(), project: fixture.project, parameters: fixture.parameters, source: "Fixture", owner: "one")
        fixture.builds.start(record)
        let deadline = ContinuousClock.now + .seconds(10)
        while fixture.builds.activity(record.id)?.stage != .extractingResults && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(fixture.builds.busy && fixture.builds.activity(record.id)?.stage == .extractingResults)
        await #expect(throws: WorkflowFieldError.self) { try await fixture.builds.result(record.id) }
        let observer = Task { try await fixture.builds.waitForActivity(record.id, afterRevision: fixture.builds.activity(record.id)?.stateRevision, timeoutMs: 1000) }
        observer.cancel(); _ = try? await observer.value
        #expect(fixture.builds.busy)
        fixture.builds.cancel(record.id)
        while fixture.builds.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let finished = try #require(fixture.builds.activity(record.id))
        #expect(finished.status == .cancelled && finished.processOutcome == "succeeded" && finished.cancellationOutcome == "confirmed")
        #expect(finished.stageDurations?["extractingResults"] != nil && finished.stageDurations?["verifyingCoverage"] != nil)
        let result = try await fixture.builds.result(record.id)
        #expect(result.cancellationOutcome == "confirmed" && result.verification?.verdict != "passed")
        _ = try await fixture.builds.result(record.id)
        let restored = BuildCoordinator(directory: fixture.root.appendingPathComponent("state"), helper: helper, defaults: fixture.defaults, readResult: { record, output in
            reads.withLock { $0 += 1 }; return BuildResultReader.read(record: record, output: output)
        })
        #expect(try await restored.result(record.id).cancellationOutcome == "confirmed")
        #expect(reads.withLock { $0 } == 1)
    }
}

extension WorkflowAdmissionTests {
    @Test(arguments: [false, true])
    func explicitlyQueuedRequestPreservesFirstAdmission(partialStartup: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state")
        let store = BuildHistoryStore(directory: state)
        try store.saveSnapshot([])
        let archive = store.directory.appendingPathComponent("requests.json")
        if partialStartup { try Data("unreadable at startup".utf8).write(to: archive) }
        let builds = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults,
                                      inspect: { $0 }, resolveDeveloper: { _ in "/fixture/Developer" }, discover: { _, _, _, _, _ in
            var catalogue = BuildCatalogue()
            catalogue.schemes = ["Fixture"]
            catalogue.configurations = ["Debug"]
            catalogue.destinations = [.init(id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", name: "Fixture")]
            return catalogue
        })
        builds.currentProject = { fixture.project }
        try #require(builds.historyLoadedCompletely != partialStartup)
        if partialStartup { try FileManager.default.removeItem(at: archive) }
        let firstID = UUID(), secondID = UUID()
        var preparation: CheckedContinuation<Void, Never>?
        var secondPreparing = false
        builds.checkPreparation = { _, _, id in
            if id == firstID { await withCheckedContinuation { preparation = $0 } }
            if id == secondID { secondPreparing = true }
        }
        defer { preparation?.resume() }
        let first = Task {
            try await builds.submit(id: firstID, project: fixture.project, parameters: fixture.parameters, source: "Fixture", owner: "one")
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while preparation == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
        let proceed = try #require(preparation)
        let second = Task {
            try await builds.submit(id: secondID, project: fixture.project, parameters: fixture.parameters,
                                    source: "Fixture", workflowID: UUID().uuidString, owner: "two", enqueue: true)
        }
        let secondDeadline = ContinuousClock.now + .seconds(5)
        while !secondPreparing && ContinuousClock.now < secondDeadline { try await Task.sleep(for: .milliseconds(2)) }
        try #require(secondPreparing)
        let reservationDeadline = ContinuousClock.now + .milliseconds(300)
        while builds.next == nil && ContinuousClock.now < reservationDeadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(builds.next == nil)
        preparation = nil
        proceed.resume()
        let admittedFirst = try await first.value
        let admittedSecond = try await second.value
        #expect(admittedFirst.id == firstID && admittedFirst.status == .queued)
        #expect(admittedSecond.id == secondID && admittedSecond.status == .queued)
        #expect(builds.next?.id == firstID)
    }

    @Test(arguments: [false, true])
    func bridgeObserversSeeDurableOutcomeAfterJournalRecovers(readResultFirst: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state")
        let store = BuildHistoryStore(directory: state)
        var running = BuildActivity(project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        running.status = .running
        running.startedAt = Date(timeIntervalSince1970: 100)
        running.stateRevision = 6
        try store.saveSnapshot([running])
        var finished = running
        finished.status = .succeeded
        finished.phase = "build.phase.succeeded"
        finished.finishedAt = Date(timeIntervalSince1970: 110)
        finished.stateRevision = 9
        let key = finished.id.uuidString
        let journal = BuildRequestJournal<BuildCoordinator.Admission>(directory: store.directory)
        try journal.save([key: .init(project: finished.project, parameters: finished.parameters, source: finished.source, record: finished)])
        var savedResult = BuildResult()
        savedResult.processOutcome = "succeeded"
        try BuildResultStore(root: store.directory).save(savedResult, id: finished.id)
        let path = store.directory.appendingPathComponent(BuildHistoryStore.requestJournalName)
        let backup = store.directory.appendingPathComponent("unavailable.sqlite")
        try FileManager.default.moveItem(at: path, to: backup)
        try Data("unreadable at startup".utf8).write(to: path)
        let builds = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults)
        try #require(!builds.historyLoadedCompletely && builds.activity(finished.id)?.status == .interrupted)
        let model = TaskCoordinator(directory: fixture.root.appendingPathComponent("model"), buildCoordinator: builds, defaults: fixture.defaults)
        let integration = MimicIntegration(model: model, defaults: fixture.defaults)
        let wait = MimicBridgeRequest(method: "wait_build_activity", parameters: ["activityID": .string(key), "timeoutMs": .number(1000)])
        let read = MimicBridgeRequest(method: "get_build_result", parameters: ["activityID": .string(key)])
        await #expect(throws: BuildError.historyUnavailable) {
            try await integration.buildRequest(readResultFirst ? read : wait)
        }
        _ = try FileManager.default.replaceItemAt(path, withItemAt: backup)
        if readResultFirst {
            let result = try await integration.buildRequest(read)
            #expect(result["processOutcome"].string == "succeeded")
            #expect(result["activity"]["status"].string == "succeeded")
        } else {
            let observation = try await integration.buildRequest(wait)
            #expect(observation["activity"]["status"].string == "succeeded")
            #expect(observation["activity"]["revision"].integer == 9)
        }
        let activity = try await integration.buildRequest(.init(method: "get_build_activity", parameters: ["activityID": .string(key)]))
        #expect(activity["status"].string == "succeeded")
    }

    @Test(arguments: [false, true])
    func inFlightAdmissionChecksAReceiptRestoredByAnotherRequest(differentOwner: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state")
        let store = BuildHistoryStore(directory: state)
        try store.saveSnapshot([])
        let archive = store.directory.appendingPathComponent("requests.json")
        try Data("unreadable at startup".utf8).write(to: archive)
        let builds = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults,
                                      inspect: { $0 }, resolveDeveloper: { _ in "/fixture/Developer" }, discover: { _, _, _, _, _ in
            var catalogue = BuildCatalogue()
            catalogue.schemes = ["Fixture"]
            catalogue.configurations = ["Debug"]
            catalogue.destinations = [.init(id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", name: "Fixture")]
            return catalogue
        })
        builds.currentProject = { fixture.project }
        try #require(!builds.historyLoadedCompletely)
        try FileManager.default.removeItem(at: archive)
        let originalID = UUID()
        var preparation: CheckedContinuation<Void, Never>?
        builds.checkPreparation = { _, _, id in
            if id == originalID { await withCheckedContinuation { preparation = $0 } }
        }
        defer { preparation?.resume() }
        var firstFinished = false
        let first = Task {
            defer { firstFinished = true }
            return try await builds.submit(id: originalID, project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        }
        let preparationDeadline = ContinuousClock.now + .seconds(5)
        while preparation == nil && ContinuousClock.now < preparationDeadline { try await Task.sleep(for: .milliseconds(2)) }
        let proceed = try #require(preparation)
        try #require(builds.activity(originalID) == nil)
        var earlier = BuildActivity(id: originalID, project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        earlier.status = .succeeded
        earlier.stateRevision = 9
        if differentOwner { earlier.owner = "another" }
        let receipt = BuildCoordinator.Admission(project: earlier.project, parameters: earlier.parameters, source: earlier.source, record: earlier)
        try JSONEncoder().encode([originalID.uuidString: receipt]).write(to: archive, options: .atomic)
        let next = try await builds.submit(id: UUID(), project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        try #require(next.status == .queued && builds.activity(originalID)?.status == .succeeded)
        preparation = nil
        proceed.resume()
        let responseDeadline = ContinuousClock.now + .seconds(2)
        while !firstFinished && ContinuousClock.now < responseDeadline { try await Task.sleep(for: .milliseconds(10)) }
        if !firstFinished {
            first.cancel()
            Issue.record("The request did not finish after its original result was restored")
        } else if differentOwner {
            await #expect(throws: BuildError.duplicate) { try await first.value }
        } else {
            #expect(try await first.value.status == .succeeded)
        }
    }
}

extension WorkflowAdmissionTests {
    @Test func readingRecoveredXcodeActivityRestoresItsQueueBlocker() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state")
        let store = BuildHistoryStore(directory: state)
        try store.saveSnapshot([])
        let parameters = BuildParameters(backend: .xcodeMCP, configuration: "", workspaceTab: "fixture")
        var started = BuildActivity(project: fixture.project, parameters: parameters, source: "Fixture")
        started.status = .running
        started.startedAt = .now
        started.stateRevision = 7
        let journal = BuildRequestJournal<BuildCoordinator.Admission>(directory: store.directory)
        try journal.save([started.id.uuidString: .init(project: started.project, parameters: parameters, source: started.source, record: started)])
        let path = store.directory.appendingPathComponent(BuildHistoryStore.requestJournalName)
        let backup = store.directory.appendingPathComponent("unavailable.sqlite")
        try FileManager.default.moveItem(at: path, to: backup)
        try Data("unreadable at startup".utf8).write(to: path)
        let builds = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults,
                                      inspect: { $0 }, resolveDeveloper: { _ in "/fixture/Developer" }, discover: { _, _, _, _, _ in
            var catalogue = BuildCatalogue()
            catalogue.schemes = ["Fixture"]
            catalogue.configurations = ["Debug"]
            catalogue.destinations = [.init(id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", name: "Fixture")]
            return catalogue
        })
        try #require(!builds.historyLoadedCompletely && builds.activity(started.id) == nil)
        defer { builds.stop() }
        let model = TaskCoordinator(directory: fixture.root.appendingPathComponent("model"), buildCoordinator: builds, defaults: fixture.defaults)
        let integration = MimicIntegration(model: model, defaults: fixture.defaults)
        builds.currentProject = { fixture.project }
        builds.inspectXcodeState = { _ in .init(.unavailable) }
        builds.schedule = { }
        _ = try FileManager.default.replaceItemAt(path, withItemAt: backup)
        let saved = await BuildCoordinator.loadHistory(directory: state)
        try #require(saved.records.first?.status == .unknown && saved.records.first?.queueReleased != true)
        let observation = try await integration.buildRequest(.init(method: "get_build_activity", parameters: ["activityID": .string(started.id.uuidString)]))
        try #require(observation["status"].string == "unknown")
        #expect(builds.busy)
        do {
            let new = try await builds.submit(id: UUID(), project: fixture.project, parameters: fixture.parameters, source: "Fixture")
            let selected = QueuePolicy.nextActivity(in: [], builds: builds.schedulableRecords)
            Issue.record("Unresolved Xcode activity did not block new request \(new.status) and scheduler selected \(String(describing: selected))")
        } catch let error as WorkflowFieldError {
            #expect(error.code == "busy" && error.existingActivityID == started.id)
        }
        builds.acknowledgeUnknown(started.id)
        try await builds.flushHistory()
        #expect(!builds.busy && builds.activity(started.id)?.queueReleased == true)
    }

    @Test func waitDeadlineIncludesReadingRestoredHistory() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state")
        let store = BuildHistoryStore(directory: state)
        var running = BuildActivity(project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        running.status = .running
        running.startedAt = .now
        running.stateRevision = 7
        try store.saveSnapshot([running])
        var finished = running
        finished.status = .succeeded
        finished.stateRevision = 9
        let journal = BuildRequestJournal<BuildCoordinator.Admission>(directory: store.directory)
        try journal.save([finished.id.uuidString: .init(project: finished.project, parameters: finished.parameters, source: finished.source, record: finished)])
        let path = store.directory.appendingPathComponent(BuildHistoryStore.requestJournalName)
        let backup = store.directory.appendingPathComponent("unavailable.sqlite")
        try FileManager.default.moveItem(at: path, to: backup)
        try Data("unreadable at startup".utf8).write(to: path)
        let restored = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults)
        try #require(restored.activity(finished.id)?.status == .interrupted)
        _ = try FileManager.default.replaceItemAt(path, withItemAt: backup)
        var database: OpaquePointer?
        try #require(sqlite3_open_v2(path.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(database) }
        try #require(sqlite3_exec(database, "BEGIN EXCLUSIVE", nil, nil, nil) == SQLITE_OK)
        let release = Task { @MainActor in
            try await Task.sleep(for: .milliseconds(350))
            try #require(sqlite3_exec(database, "ROLLBACK", nil, nil, nil) == SQLITE_OK)
        }
        let immediate = try await restored.waitForActivity(finished.id, afterRevision: 8, timeoutMs: 0)
        #expect(immediate.timedOut && immediate.activity.status == .interrupted)
        let cancelledObserver = Task {
            try await restored.waitForActivity(finished.id, afterRevision: 8, timeoutMs: 1000)
        }
        let began = ContinuousClock.now
        let response = try await restored.waitForActivity(finished.id, afterRevision: 8, timeoutMs: 40)
        let duration = began.duration(to: .now)
        #expect(duration < .milliseconds(250), "40 ms observer took \(duration)")
        #expect(response.timedOut && response.activity.status == .interrupted)

        let cancelledAt = ContinuousClock.now
        cancelledObserver.cancel()
        await #expect(throws: CancellationError.self) { try await cancelledObserver.value }
        #expect(cancelledAt.duration(to: .now) < .milliseconds(250))
        try await release.value
        let after = try await restored.waitForActivity(finished.id, afterRevision: 8, timeoutMs: 1000)
        #expect(after.activity.status == .succeeded && !after.timedOut)
    }
}

extension WorkflowAdmissionTests {
    @Test func localQueueWaitsForUnresolvedBuildInRecoveredHistory() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state")
        let store = BuildHistoryStore(directory: state)
        try store.saveSnapshot([])
        let parameters = BuildParameters(backend: .xcodeMCP, configuration: "", workspaceTab: "fixture")
        var previous = BuildActivity(project: fixture.project, parameters: parameters, source: "Fixture")
        previous.status = .running
        previous.startedAt = .now
        previous.stateRevision = 7
        let journal = BuildRequestJournal<BuildCoordinator.Admission>(directory: store.directory)
        try journal.save([previous.id.uuidString: .init(project: previous.project, parameters: parameters, source: previous.source, record: previous)])
        let path = store.directory.appendingPathComponent(BuildHistoryStore.requestJournalName)
        let backup = store.directory.appendingPathComponent("unavailable.sqlite")
        try FileManager.default.moveItem(at: path, to: backup)
        try Data("unreadable at startup".utf8).write(to: path)
        let builds = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults)
        defer { builds.stop() }
        try #require(!builds.historyLoadedCompletely && builds.activity(previous.id) == nil)
        let model = TaskCoordinator(directory: fixture.root.appendingPathComponent("model"), buildCoordinator: builds, defaults: fixture.defaults)
        builds.inspectXcodeState = { _ in .init(.unavailable) }
        var unavailableCheckout = fixture.project
        unavailableCheckout.commit = "stale-fixture-commit"
        let local = TaskRecord(action: .format, project: unavailableCheckout)
        model.records = [local]
        defer { model.cancel(id: local.id, reschedule: false) }
        builds.schedule()
        let errorDeadline = ContinuousClock.now + .seconds(3)
        while model.message != text("history.error"), !model.preparing, model.records.first?.status == .queued,
              ContinuousClock.now < errorDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(model.message == text("history.error"))
        #expect(!model.preparing && model.records.first?.status == .queued)

        _ = try FileManager.default.replaceItemAt(path, withItemAt: backup)
        let recoveryDeadline = ContinuousClock.now + .seconds(4)
        while !builds.queueHistoryReady && ContinuousClock.now < recoveryDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(builds.queueHistoryReady && builds.activity(previous.id)?.status == .unknown)
        #expect(builds.busy && !model.preparing && model.records.first?.status == .queued)

        // The stale checkout lets the scheduler reach preparation without executing a formatter.
        builds.acknowledgeUnknown(previous.id)
        let launchDeadline = ContinuousClock.now + .seconds(3)
        while !model.preparing && model.records.first?.status == .queued && ContinuousClock.now < launchDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.preparing || model.records.first?.status == .failed)

    }

    @Test func restoredTerminalReceiptReleasesVisibleXcodeBlockerOnLaterAdmission() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state")
        let store = BuildHistoryStore(directory: state)
        let parameters = BuildParameters(backend: .xcodeMCP, configuration: "", workspaceTab: "fixture")
        var running = BuildActivity(project: fixture.project, parameters: parameters, source: "Fixture")
        running.status = .running
        running.startedAt = .now
        running.stateRevision = 7
        try store.saveSnapshot([running])
        var finished = running
        finished.status = .succeeded
        finished.phase = "build.phase.succeeded"
        finished.finishedAt = .now
        finished.stateRevision = 9
        let journal = BuildRequestJournal<BuildCoordinator.Admission>(directory: store.directory)
        try journal.save([finished.id.uuidString: .init(project: finished.project, parameters: parameters, source: finished.source, record: finished)])
        let path = store.directory.appendingPathComponent(BuildHistoryStore.requestJournalName)
        let backup = store.directory.appendingPathComponent("unavailable.sqlite")
        try FileManager.default.moveItem(at: path, to: backup)
        try Data("unreadable at startup".utf8).write(to: path)
        let builds = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults,
                                      inspect: { $0 }, resolveDeveloper: { _ in "/fixture/Developer" }, discover: { _, _, _, _, _ in
            var catalogue = BuildCatalogue()
            catalogue.schemes = ["Fixture"]
            catalogue.configurations = ["Debug"]
            catalogue.destinations = [.init(id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", name: "Fixture")]
            return catalogue
        })
        defer { builds.stop() }
        builds.currentProject = { fixture.project }
        builds.inspectXcodeState = { _ in
            try? await Task.sleep(for: .seconds(5))
            return .init(.unavailable)
        }
        builds.resolveUnknownWhenIdle()
        try #require(!builds.historyLoadedCompletely && builds.busy && builds.activity(finished.id)?.status == .unknown)
        _ = try FileManager.default.replaceItemAt(path, withItemAt: backup)
        let repaired = await BuildCoordinator.loadHistory(directory: state)
        try #require(repaired.records.first?.status == .succeeded)
        let admitted = try await builds.submit(id: UUID(), project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        #expect(admitted.status == .queued)
        #expect(builds.activity(finished.id)?.status == .succeeded && !builds.busy)

    }
}

extension WorkflowAdmissionTests {
    @Test(arguments: [false, true])
    func branchSwitchRespectsUnresolvedXcodeWorkAfterPartialStartup(panel: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try #require(EnvironmentInspector.capture("/usr/bin/git", ["branch", "target"], directory: fixture.project.path).0 == 0)
        let state = fixture.root.appendingPathComponent("state")
        let store = BuildHistoryStore(directory: state)
        try store.saveSnapshot([])
        let parameters = BuildParameters(backend: .xcodeMCP, configuration: "", workspaceTab: "fixture")
        var previous = BuildActivity(project: fixture.project, parameters: parameters, source: "Fixture")
        previous.status = .running
        previous.startedAt = .now
        previous.stateRevision = 7
        let journal = BuildRequestJournal<BuildCoordinator.Admission>(directory: store.directory)
        try journal.save([previous.id.uuidString: .init(project: previous.project, parameters: parameters, source: previous.source, record: previous)])
        let path = store.directory.appendingPathComponent(BuildHistoryStore.requestJournalName)
        let backup = store.directory.appendingPathComponent("unavailable.sqlite")
        try FileManager.default.moveItem(at: path, to: backup)
        try Data("unreadable at startup".utf8).write(to: path)
        let builds = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults)
        defer { builds.stop() }
        try #require(!builds.queueHistoryReady && builds.activity(previous.id) == nil)
        var services = SimulatorPanelServices()
        services.catalog = { _ in .init(devices: [], developer: "/fixture/Developer") }
        let model = TaskCoordinator(directory: fixture.root.appendingPathComponent("model"), simulatorServices: services,
                                    buildCoordinator: builds, defaults: fixture.defaults,
                                    inspectProject: { ($0, [], GitSummary(porcelain: "")) })
        model.projects = [fixture.project]
        model.selectedProjectPath = fixture.project.path
        model.gitSummary = GitSummary(porcelain: "")
        builds.inspectXcodeState = { _ in .init(.unavailable) }
        _ = try FileManager.default.replaceItemAt(path, withItemAt: backup)
        let durable = await BuildCoordinator.loadHistory(directory: state)
        try #require(durable.records.first?.status == .unknown && durable.records.first?.queueReleased != true)
        let id = UUID()
        if panel {
            let integration = MimicIntegration(model: model, defaults: fixture.defaults)
            let thread = "fixture-panel"
            try integration.workspaceStore.save(.init(checkout: fixture.project.path), for: thread)
            await #expect(throws: BranchSwitchBlocker.builds) {
                try await integration.handle(.init(method: "panel_switch_branch", parameters: [
                    "requestID": .string(id.uuidString), "branch": .string("target"), "context": MimicIntegration.context(fixture.project)
                ], threadID: thread))
            }
        } else {
            #expect(throws: BranchSwitchBlocker.checking) {
                try model.startBranchSwitch("target", project: fixture.project, requestID: id)
            }
            let deadline = ContinuousClock.now + .seconds(3)
            while !builds.queueHistoryReady && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            try #require(builds.queueHistoryReady)
            #expect(throws: BranchSwitchBlocker.builds) {
                try model.startBranchSwitch("target", project: fixture.project, requestID: id)
            }
        }
        #expect(model.branchSwitch.operations.isEmpty && builds.busy)
        let branch = EnvironmentInspector.capture("/usr/bin/git", ["branch", "--show-current"], directory: fixture.project.path).1
        #expect(branch == fixture.project.branch)
    }

    @Test func failedJournalCommitCannotRestoreAnUnadmittedBuild() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state")
        let store = BuildHistoryStore(directory: state)
        var archived = BuildActivity(project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        archived.status = .succeeded
        let journal = BuildRequestJournal<BuildCoordinator.Admission>(directory: store.directory)
        try journal.save([archived.id.uuidString: .init(project: archived.project, parameters: archived.parameters, source: archived.source, record: archived)])
        let path = store.directory.appendingPathComponent(BuildHistoryStore.requestJournalName)
        var database: OpaquePointer?
        try #require(sqlite3_open_v2(path.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(database) }
        // A reader permits BEGIN IMMEDIATE but prevents COMMIT.
        try #require(sqlite3_exec(database, "BEGIN; SELECT count(*) FROM requests", nil, nil, nil) == SQLITE_OK)
        let id = UUID()
        await #expect(throws: (any Error).self) {
            try await fixture.builds.submit(id: id, project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        }
        try #require(sqlite3_exec(database, "ROLLBACK", nil, nil, nil) == SQLITE_OK)
        try #require(try journal.load()[id.uuidString] == nil)
        let visible = try store.loadSnapshot().first(where: { $0.id == id })
        #expect(visible == nil, "Admission rollback left a \(String(describing: visible?.status)) row in history.json")
        let restored = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults,
                                        inspect: { $0 }, resolveDeveloper: { _ in "/fixture/Developer" }, discover: { _, _, _, _, _ in
            var catalogue = BuildCatalogue()
            catalogue.schemes = ["Fixture"]
            catalogue.configurations = ["Debug"]
            catalogue.destinations = [.init(id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", name: "Fixture")]
            return catalogue
        })
        restored.currentProject = { fixture.project }
        #expect(restored.activity(id) == nil)
        let retry = try await restored.submit(id: id, project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        #expect(retry.status == .queued)
        try await restored.flushHistory()
        #expect(try journal.load()[id.uuidString]?.record?.status == .queued)
    }

    @Test func admittedBuildSurvivesFailureToPublishItsPreparedSnapshot() async throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let helper = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MIMIC_HOST"] ?? repository.appendingPathComponent(".build/debug/TaskHost").path)
        try #require(FileManager.default.isExecutableFile(atPath: helper.path))
        let fixture = try Fixture(helper: helper)
        defer { fixture.cleanup() }
        let builds = fixture.builds
        builds.schedule = { [weak builds] in
            if let builds, let next = builds.next { builds.start(next) }
        }
        let store = BuildHistoryStore(directory: fixture.root.appendingPathComponent("state"))
        var archived = BuildActivity(project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        archived.status = .succeeded
        let journal = BuildRequestJournal<BuildCoordinator.Admission>(directory: store.directory)
        try journal.save([archived.id.uuidString: .init(project: archived.project, parameters: archived.parameters, source: archived.source, record: archived)])
        let journalPath = store.directory.appendingPathComponent(BuildHistoryStore.requestJournalName).path
        var database: OpaquePointer?
        try #require(sqlite3_open_v2(journalPath, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(database) }
        try #require(sqlite3_exec(database, "BEGIN; SELECT count(*) FROM requests", nil, nil, nil) == SQLITE_OK)
        let id = UUID()
        let admission = Task {
            try await fixture.builds.submit(id: id, project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        }
        let rollbackJournal = journalPath + "-journal"
        let deadline = ContinuousClock.now + .seconds(3)
        while !FileManager.default.fileExists(atPath: rollbackJournal), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(FileManager.default.fileExists(atPath: rollbackJournal))
        // The writer has already checked the destination and is waiting for its SQLite commit.
        let snapshot = store.directory.appendingPathComponent("history.json")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: false)
        try #require(sqlite3_exec(database, "ROLLBACK", nil, nil, nil) == SQLITE_OK)

        #expect(try await admission.value.status == .queued)
        #expect(try journal.load()[id.uuidString]?.record?.status == .queued)
        let failureDeadline = ContinuousClock.now + .seconds(3)
        while builds.message != text("history.error"), ContinuousClock.now < failureDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(builds.message == text("history.error"))
        #expect(builds.next?.id == id)
        #expect(builds.activity(id)?.status == .queued)
        #expect(builds.activity(id)?.startedAt == nil)
        let queuedReplay = try await builds.submit(id: id, project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        #expect(queuedReplay.status == .queued)

        try FileManager.default.removeItem(at: snapshot)
        let completed = try await builds.waitForActivity(id, afterRevision: nil, timeoutMs: 5000)
        #expect(completed.activity.status == .succeeded)
        try await builds.flushHistory()
        #expect(try store.loadSnapshot().first { $0.id == id }?.status == .succeeded)
        let replay = try await builds.submit(id: id, project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        #expect(replay.status == .succeeded)
    }

    @Test(arguments: ["native", "panel_cancel_branch_switch", "cancel_branch_switch"])
    func cancelledPausedRebasePreservesWorktreeUsedByUnresolvedXcode(method: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let worktree = fixture.root.appendingPathComponent("paused-rebase")
        let added = EnvironmentInspector.capture("/usr/bin/git", ["worktree", "add", "--detach", worktree.path, fixture.project.commit], directory: fixture.project.path)
        try #require(added.0 == 0)
        var operation = BranchSwitchOperation(id: UUID(), source: fixture.project, target: "fixture-target", rebase: true)
        operation.phase = .rebaseConflict
        operation.conflict = .rebase
        operation.targetSHA = fixture.project.commit
        operation.worktree = worktree.path
        fixture.defaults.set(try JSONEncoder().encode([operation]), forKey: "branchSwitchOperations")

        let worktreeProject = ProjectContext(path: worktree.path, commit: fixture.project.commit)
        let parameters = BuildParameters(backend: .xcodeMCP, configuration: "", workspaceTab: "fixture")
        var unresolved = BuildActivity(project: worktreeProject, parameters: parameters, source: "Fixture")
        unresolved.status = .unknown
        unresolved.startedAt = .now
        unresolved.tracking = .lost
        let state = fixture.root.appendingPathComponent("branch-builds")
        try BuildHistoryStore(directory: state).saveSnapshot([unresolved])
        let builds = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults)
        defer { builds.stop() }
        var services = SimulatorPanelServices()
        services.catalog = { _ in .init(devices: [], developer: "/fixture/Developer") }
        let model = TaskCoordinator(directory: fixture.root.appendingPathComponent("model"), simulatorServices: services,
                                    buildCoordinator: builds, defaults: fixture.defaults)
        model.projects = [fixture.project]; model.selectedProjectPath = fixture.project.path
        model.gitSummary = GitSummary(porcelain: "")
        builds.inspectXcodeState = { _ in .init(.unavailable) }
        try #require(builds.busy && builds.queueHistoryReady && model.branchSwitchBlocker == .builds)

        let integration = MimicIntegration(model: model, defaults: fixture.defaults)
        try integration.workspaceStore.save(.init(checkout: fixture.project.path), for: "fixture-panel")
        let id = operation.id
        func cancel() async throws {
            if method == "native" {
                _ = try await model.branchSwitch.cancel(id)
            } else {
                _ = try await integration.handle(.init(method: method, parameters: ["operationID": .string(id.uuidString)], threadID: "fixture-panel"))
            }
        }
        await #expect(throws: BranchSwitchBlocker.builds) { try await cancel() }
        #expect(FileManager.default.fileExists(atPath: worktree.path))
        #expect(try model.branchSwitch.operation(id).phase == .rebaseConflict)
        #expect(builds.activity(unresolved.id)?.status == .unknown)

        let observation = try await builds.checkUnknown(unresolved.id)
        try #require(observation.state == .unavailable)
        try builds.releaseUnknown(unresolved.id, confirmed: true)
        try await cancel()
        #expect(!FileManager.default.fileExists(atPath: worktree.path))
        #expect(try model.branchSwitch.operation(id).phase == .cancelled)
        #expect(!model.branchSwitch.isExecuting)
    }

    @Test(arguments: [nil, "build", "task"] as [String?])
    func deferredQuitWaitsForHistoryToBecomeWritable(unavailableHistory: String?) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let builds = fixture.builds
        let id = UUID()
        _ = try await builds.submit(id: id, project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        let store = BuildHistoryStore(directory: fixture.root.appendingPathComponent("state"))
        let native = fixture.root.appendingPathComponent("native")
        let blockedSnapshot: URL?
        switch unavailableHistory {
        case "build": blockedSnapshot = store.directory.appendingPathComponent("history.json")
        case "task": blockedSnapshot = native.appendingPathComponent("history.json")
        default: blockedSnapshot = nil
        }
        if let blockedSnapshot {
            if FileManager.default.fileExists(atPath: blockedSnapshot.path) {
                try FileManager.default.removeItem(at: blockedSnapshot)
            }
            try FileManager.default.createDirectory(at: blockedSnapshot, withIntermediateDirectories: true)
        }
        var services = SimulatorPanelServices()
        services.catalog = { _ in .init(devices: [], developer: "/fixture/Developer") }
        let model = TaskCoordinator(directory: native, simulatorServices: services, buildCoordinator: builds, defaults: fixture.defaults)
        let task = TaskRecord(action: .format, project: fixture.project)
        model.records = [task]
        var exitReplies = 0
        model.afterStopped = { exitReplies += 1 }
        model.stopAndExit()
        if let blockedSnapshot {
            let errorDeadline = ContinuousClock.now + .seconds(4)
            while model.message != text("history.error"), exitReplies == 0, ContinuousClock.now < errorDeadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(model.message == text("history.error") && exitReplies == 0 && model.admissionsClosed)
            try FileManager.default.removeItem(at: blockedSnapshot)
        }
        let retryDeadline = ContinuousClock.now + .seconds(4)
        while exitReplies == 0, ContinuousClock.now < retryDeadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(exitReplies == 1)
        #expect(try store.loadSnapshot().first { $0.id == id }?.status == .cancelled)
        #expect(try HistoryStore(directory: native).load().first { $0.id == task.id }?.status == .cancelled)
    }

    @Test func idleQuitWaitsForUnsavedTaskHistory() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("native")
        let history = state.appendingPathComponent("history.json")
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        var services = SimulatorPanelServices()
        services.catalog = { _ in .init(devices: [], developer: "/fixture/Developer") }
        let model = TaskCoordinator(directory: state, simulatorServices: services, buildCoordinator: fixture.builds, defaults: fixture.defaults)
        var completed = TaskRecord(action: .format, project: fixture.project)
        completed.status = .succeeded
        model.records = [completed]
        model.persistAgentHistory()
        let deadline = ContinuousClock.now + .seconds(2)
        while !model.message.hasPrefix(text("history.error")), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(model.message.hasPrefix(text("history.error")))
        try #require(!model.busy && model.pendingCount == 0 && !model.builds.hasUnflushedHistory)
        let delegate = AppDelegate(model: model)
        let reply = delegate.applicationShouldTerminate(NSApplication.shared)
        #expect(reply == .terminateLater)
        try FileManager.default.removeItem(at: history)
        if reply == .terminateLater {
            var stopped = false
            model.afterStopped = { stopped = true }
            let stoppedBy = ContinuousClock.now + .seconds(4)
            while !stopped, ContinuousClock.now < stoppedBy { try await Task.sleep(for: .milliseconds(10)) }
            #expect(stopped)
        }
        let persisted = try HistoryStore(directory: state).load()
        #expect(persisted.contains { $0.id == completed.id && $0.status == .succeeded })
    }

    @Test func admittedBuildResumesAfterTaskHistoryCanBeWritten() async throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let helper = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MIMIC_HOST"] ?? repository.appendingPathComponent(".build/debug/TaskHost").path)
        try #require(FileManager.default.isExecutableFile(atPath: helper.path))
        let fixture = try Fixture(helper: helper)
        defer { fixture.cleanup() }
        let directory = fixture.root.appendingPathComponent("native")
        let snapshot = directory.appendingPathComponent("history.json")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        var services = SimulatorPanelServices()
        services.catalog = { _ in .init(devices: [], developer: "/fixture/Developer") }
        let builds = fixture.builds
        let model = TaskCoordinator(directory: directory, simulatorServices: services, buildCoordinator: builds, defaults: fixture.defaults)
        model.projects = [fixture.project]; model.selectedProjectPath = fixture.project.path
        builds.checkPreparation = { _, _, _ in }
        let id = UUID()
        let admitted = try await builds.submit(id: id, project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        #expect(admitted.status == .queued)
        let errorDeadline = ContinuousClock.now + .seconds(3)
        while model.message != text("history.error"), ContinuousClock.now < errorDeadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(model.message == text("history.error"))
        #expect(builds.activity(id)?.status == .queued)
        try FileManager.default.removeItem(at: snapshot)
        let result = try await builds.waitForActivity(id, afterRevision: nil, timeoutMs: 3500)
        #expect(!result.timedOut)
        #expect(result.activity.status == .succeeded)
    }

    @Test(arguments: [false, true])
    func acceptedBuildWaitsForHistoryDuringLaunch(cancel: Bool) async throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let helper = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MIMIC_HOST"] ?? repository.appendingPathComponent(".build/debug/TaskHost").path)
        try #require(FileManager.default.isExecutableFile(atPath: helper.path))
        let fixture = try Fixture(helper: helper)
        defer { fixture.cleanup() }
        let builds = fixture.builds
        let id = UUID()
        let queued = try await builds.submit(id: id, project: fixture.project, parameters: fixture.parameters, source: "Fixture")
        let store = BuildHistoryStore(directory: fixture.root.appendingPathComponent("state"))
        let snapshot = store.directory.appendingPathComponent("history.json")
        try FileManager.default.removeItem(at: snapshot)
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: false)
        builds.start(queued)
        let errorDeadline = ContinuousClock.now + .seconds(4)
        while builds.message != text("history.error"), ContinuousClock.now < errorDeadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(builds.message == text("history.error"))
        if cancel {
            builds.cancel(id)
            let cancelled = try await builds.waitForActivity(id, afterRevision: nil, timeoutMs: 3000)
            #expect(cancelled.activity.status == .cancelled)
        } else {
            let blocked = try await builds.waitForActivity(id, afterRevision: nil, timeoutMs: 350)
            #expect(blocked.timedOut && blocked.activity.status.isPending)
        }
        try FileManager.default.removeItem(at: snapshot)
        let completed = try await builds.waitForActivity(id, afterRevision: nil, timeoutMs: 4500)
        #expect(completed.activity.status == (cancel ? .cancelled : .succeeded))
        try await builds.flushHistory()
        let saved = try store.loadSnapshot().first { $0.id == id }
        #expect(saved?.status == (cancel ? .cancelled : .succeeded))
    }

    @Test func restartBeforeXcodeDispatchDoesNotReserveQueue() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("before-dispatch")
        let store = BuildHistoryStore(directory: state)
        var project = fixture.project
        project.developerDirectory = fixture.root.appendingPathComponent("MissingFixtureXcode.app/Contents/Developer").path
        var parameters = BuildParameters(backend: .xcodeMCP, scheme: "Fixture", destinationID: UUID().uuidString)
        parameters.intent = .run
        var record = BuildActivity(project: project, parameters: parameters, source: "Fixture")
        record.selectedDeveloperDirectory = project.developerDirectory
        record.stateRevision = 1
        let id = record.id
        let saved = BuildCoordinator.Admission(project: project, parameters: parameters, source: record.source, record: record)
        let history = BuildCoordinator.HistorySnapshot(records: [record], ledger: [id.uuidString: saved], dirtyRequestIDs: [], failed: false)
        let snapshot = store.directory.appendingPathComponent("history.json")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        let journal = BuildRequestJournal<BuildCoordinator.Admission>(directory: store.directory)
        try journal.save([id.uuidString: saved])
        let builds = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults,
                                      history: history, inspect: { $0 }, resolveDeveloper: { $0.developerDirectory! }, discover: { _, _, _, _, _ in .init() })
        defer { builds.stop() }
        let checkout = project
        builds.currentProject = { checkout }
        builds.start(record)
        let deadline = ContinuousClock.now + .seconds(4)
        while builds.activity(id)?.startedAt == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        var persisted: BuildActivity?
        while ContinuousClock.now < deadline {
            persisted = try? journal.load()[id.uuidString]?.record
            if persisted?.startedAt != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let preparing = try #require(persisted)
        try #require(preparing.status == .preparing && preparing.startedAt != nil && preparing.xcodeDispatchRecorded == false && preparing.xcodeRequestID == nil)
        try #require(builds.activity(id)?.status == .preparing && builds.message == text("history.error"))

        let restartedDirectory = fixture.root.appendingPathComponent("restart")
        let restartedStore = BuildHistoryStore(directory: restartedDirectory)
        try restartedStore.saveSnapshot([record])
        let restoredJournal = BuildRequestJournal<BuildCoordinator.Admission>(directory: restartedStore.directory)
        let durable = BuildCoordinator.Admission(project: project, parameters: parameters, source: preparing.source, record: preparing)
        try restoredJournal.save([id.uuidString: durable])
        let warmed = await BuildCoordinator.loadHistory(directory: restartedDirectory)
        let restarted = BuildCoordinator(directory: restartedDirectory, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults,
                                         history: warmed, discover: { _, _, _, _, _ in .init() })
        defer { restarted.stop() }
        let activity = try #require(restarted.activity(id))
        #expect(activity.status == .interrupted)
        let holdsQueue = restarted.busy
        #expect(!holdsQueue)
    }

    @Test func queuedCancellationAppearsAfterTemporarySnapshotFailure() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("cancellation")
        let store = BuildHistoryStore(directory: state)
        let parameters = BuildParameters(backend: .xcodeMCP, configuration: "", workspaceTab: "fixture")
        var blocker = BuildActivity(project: fixture.project, parameters: parameters, source: "Fixture")
        blocker.status = .unknown
        blocker.startedAt = .now
        try store.saveSnapshot([blocker])
        let builds = BuildCoordinator(directory: state, helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults,
                                      inspect: { $0 }, resolveDeveloper: { _ in "/fixture/Developer" }, discover: { _, _, _, _, _ in
            var catalogue = BuildCatalogue()
            catalogue.schemes = ["Fixture"]
            catalogue.configurations = ["Debug"]
            catalogue.destinations = [.init(id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", name: "Fixture")]
            return catalogue
        })
        defer { builds.stop() }
        let checkout = fixture.project
        builds.currentProject = { checkout }
        builds.schedule = { [weak builds] in
            if let builds, let next = builds.next { builds.start(next) }
        }
        let id = UUID()
        let admitted = try await builds.submit(id: id, project: checkout, parameters: fixture.parameters, source: "Fixture", workflowID: UUID().uuidString, enqueue: true)
        try #require(admitted.status == .queued && builds.busy)
        let snapshot = store.directory.appendingPathComponent("history.json")
        let previous = try Data(contentsOf: snapshot)
        try FileManager.default.removeItem(at: snapshot)
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: false)
        builds.cancel(id)
        let deadline = ContinuousClock.now + .seconds(4)
        while builds.message != text("history.error"), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(builds.message == text("history.error"))
        let journal = BuildRequestJournal<BuildCoordinator.Admission>(directory: store.directory)
        let cancelledReceipt = try journal.load()[id.uuidString]?.record
        try #require(cancelledReceipt?.status == .cancelled && cancelledReceipt?.cancellationOutcome == "cancelledBeforeStart")
        #expect(builds.activity(id)?.status == .queued)
        try FileManager.default.removeItem(at: snapshot)
        try previous.write(to: snapshot)
        let observed = try await builds.waitForActivity(id, afterRevision: admitted.stateRevision, timeoutMs: 3500)
        #expect(!observed.timedOut)
        #expect(observed.activity.status == .cancelled)
        let recorded = try store.loadSnapshot().first { $0.id == id }
        #expect(recorded?.status == .cancelled)
    }

    @Test(arguments: [false, true])
    func launchRejectsCheckoutChangedWhilePersistingStart(switchBranch: Bool) async throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let helper = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MIMIC_HOST"] ?? repository.appendingPathComponent(".build/debug/TaskHost").path)
        try #require(FileManager.default.isExecutableFile(atPath: helper.path))
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("start-boundary")
        let store = BuildHistoryStore(directory: state)
        let executed = fixture.root.appendingPathComponent("executed-branch")
        let builds = BuildCoordinator(directory: state, helper: helper, defaults: fixture.defaults, makeCommand: { record, _ in
            .init(executable: "/bin/sh", arguments: ["-c", "/usr/bin/git branch --show-current > \"$1\"", "fixture", executed.path], directory: record.project.path, environment: ["PATH": "/usr/bin:/bin"])
        }, discover: { _, _, _, _, _ in
            var catalogue = BuildCatalogue()
            catalogue.schemes = ["Fixture"]
            catalogue.configurations = ["Debug"]
            catalogue.destinations = [.init(id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", name: "Fixture")]
            return catalogue
        })
        defer { builds.stop() }
        let checkout = fixture.project
        builds.currentProject = { checkout }
        let id = UUID()
        let activity = try await builds.submit(id: id, project: checkout, parameters: fixture.parameters, source: "Fixture")
        let path = store.directory.appendingPathComponent(BuildHistoryStore.requestJournalName).path
        var reader: OpaquePointer?
        try #require(sqlite3_open_v2(path, &reader, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(reader) }
        builds.checkPreparation = { [weak builds] _, _, _ in
            try await builds?.flushHistory()
            try #require(sqlite3_exec(reader, "BEGIN; SELECT count(*) FROM requests", nil, nil, nil) == SQLITE_OK)
        }
        builds.start(activity)
        let deadline = ContinuousClock.now + .seconds(3)
        while !(FileManager.default.fileExists(atPath: path + "-journal") && builds.activity(id)?.startedAt != nil), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        try #require(FileManager.default.fileExists(atPath: path + "-journal"))
        try #require(builds.activity(id)?.status == .preparing)
        if switchBranch {
            try #require(EnvironmentInspector.capture("/usr/bin/git", ["switch", "-c", "alternate"], directory: checkout.path).0 == 0)
        }
        try #require(sqlite3_exec(reader, "ROLLBACK", nil, nil, nil) == SQLITE_OK)
        let terminal = try await builds.waitForActivity(id, afterRevision: nil, timeoutMs: 4000)
        let executedBranch = try? String(contentsOf: executed, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(terminal.activity.status == (switchBranch ? .failed : .succeeded))
        #expect(executedBranch == (switchBranch ? nil : checkout.branch))
        if switchBranch { #expect(terminal.activity.errorCode == BuildError.context.rawValue) }
    }
}

extension WorkflowAdmissionTests {
    @Test(arguments: ["verification", "verification-error", "finalization", "result-extraction", "stop-error", "replaced",
                      "replaced-after-check", "same-pid-new-debugger", "new-interpreter-same-ids", "still-attached", "detached-alive",
                      "missing-process-observation", "picker-unresponsive", "debugger-unresponsive", "missing-window-reply", "build-error",
                      "launch-reply-after-cancel", "launch-reply-missing", "verification-pid-reused", "run-output-closed",
                      "checkout-changed-during-validation", "source-changed-during-validation", "tab-reused-during-validation",
                      "window-preflight-unresponsive", "legacy-xcode-replaced"])
    func cancellingNativeRunAfterReply(boundary: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let root = fixture.root
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let legacy = boundary == "legacy-xcode-replaced"
        let toolSchema = source.appendingPathComponent("MimicCoreTests/Fixtures/" + (legacy ? "Xcode26_5Tools.json" : "Xcode27BuildTools.json"))
        let developer: String
        if legacy {
            let contents = root.appendingPathComponent("Xcode26.app/Contents")
            let tools = contents.appendingPathComponent("Developer")
            try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
            let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundlePackageType": "APPL", "CFBundleShortVersionString": "26.5"], format: .xml, options: 0)
            try info.write(to: contents.appendingPathComponent("Info.plist"))
            developer = tools.path
        } else {
            developer = EnvironmentInspector.capture("/usr/bin/xcode-select", ["-p"]).1
        }
        var project = fixture.project
        project.developerDirectory = developer
        project.appleTarget = .init(path: "Fixture.xcworkspace")
        let checkout = project
        let ready = root.appendingPathComponent("debugger-ready")
        let runAccepted = root.appendingPathComponent("run-accepted")
        let legacyBuildFinished = root.appendingPathComponent("legacy-build-finished")
        let finalDestinationProbe = root.appendingPathComponent("final-destination-probe")
        let finalize = root.appendingPathComponent("final-checkout")
        let resume = root.appendingPathComponent("resume")
        let stopped = root.appendingPathComponent("stopped")
        let extracting = root.appendingPathComponent("extracting")
        let resumeExtraction = DispatchSemaphore(value: 0)
        defer { resumeExtraction.signal() }
        let script = root.appendingPathComponent("bridge.py")
        try """
        import io, json, os, sys, time
        from contextlib import redirect_stdout
        from pathlib import Path
        from types import SimpleNamespace
        workspace, schema, root, boundary = sys.argv[1:]
        root = Path(root)
        tools = json.loads(Path(schema).read_text())["tools"]
        launched = False
        window_reads = 0
        destination_reads = 0
        waiting_run = None
        debugger = SimpleNamespace()

        class DebugProcess:
            def __init__(self, pid, unique_id):
                self.pid = pid
                self.unique_id = unique_id
            def IsValid(self):
                return True
            def GetProcessID(self):
                return self.pid
            def GetUniqueID(self):
                return self.unique_id
            def Kill(self):
                (root / "stopped").touch()
                return SimpleNamespace(Success=lambda: boundary != "stop-error")

        for line in sys.stdin:
            request = json.loads(line)
            if "id" not in request:
                if waiting_run is not None and request.get("method") == "notifications/cancelled" and request["params"]["requestId"] == waiting_run:
                    value = {"runResult":"The app was launched successfully.", "buildErrors":[], "processIdentifier":4321}
                    result = {"content": [], "structuredContent":value, "isError":False}
                    print(json.dumps({"jsonrpc":"2.0", "id":waiting_run, "result":result}), flush=True)
                    waiting_run = None
                continue
            method = request["method"]
            if method == "initialize":
                result = {"protocolVersion":request["params"]["protocolVersion"], "capabilities":{"tools":{}}, "serverInfo":{"name":"fixture", "version":"27"}}
            elif method == "tools/list":
                result = {"tools": tools}
            elif method == "tools/call":
                name = request["params"]["name"]
                if name == "XcodeListWindows":
                    window_reads += 1
                    if boundary == "window-preflight-unresponsive" and window_reads > 1:
                        continue
                    if boundary == "missing-window-reply" and (root / "resume").exists():
                        continue
                    opened = workspace
                    if boundary == "tab-reused-during-validation" and (root / "final-destination-probe").exists():
                        opened = str(root / "Unrelated.xcworkspace")
                    value = {"message": "tabIdentifier: fixture-tab, workspacePath: " + opened}
                elif name == "XcodeListRunDestinations":
                    destination_reads += 1
                    if destination_reads == 3:
                        (root / "final-destination-probe").touch()
                        if boundary == "source-changed-during-validation":
                            (Path(workspace).parent / "ReviewFixture.swift").write_text("let value = 2")
                    if launched and boundary == "picker-unresponsive":
                        (root / "debugger-ready").touch()
                        continue
                    value = {"activeSchemeName":"Fixture", "activeDestinationDisplayTitle":"Fixture Device", "destinations":[{"displayTitle":"Fixture Device","isActive":True,"isEligible":True,"isSimulator":True,"isGenericDevice":False,"platformIdentifier":"com.apple.platform.iphonesimulator"}]}
                elif name == "BuildProject":
                    (root / "legacy-build-finished").touch()
                    value = {"buildResult":"Build succeeded.", "errors":[]}
                elif name == "RunProject":
                    launched = True
                    (root / "run-accepted").touch()
                    if boundary == "run-output-closed":
                        os.close(sys.stdout.fileno())
                        continue
                    if boundary == "launch-reply-missing":
                        continue
                    if boundary == "launch-reply-after-cancel":
                        waiting_run = request["id"]
                        continue
                    value = {"runResult":"The app was launched successfully.", "buildErrors":[], "processIdentifier":4321}
                    if boundary == "build-error":
                        value = {"runResult":"The project failed to build.", "buildErrors":[{"classification":"error", "message":"Fixture compile error"}]}
                elif name == "InvokeDebuggerCommand":
                    command = request["params"]["arguments"]["command"]
                    first_status = not (root / "debugger-ready").exists()
                    (root / "debugger-ready").touch()
                    if boundary == "debugger-unresponsive" and command == "process status":
                        continue
                    if boundary in ("verification", "verification-error") and first_status:
                        for _ in range(600):
                            if (root / "resume").exists():
                                break
                            time.sleep(0.01)
                    pid = 8765 if boundary == "replaced" and not first_status else 4321
                    unique_id = 17
                    output = ""
                    if command != "process status":
                        assert command.startswith("script (lambda p:") and command.endswith(")(lldb.process)")
                        if ".Kill()" in command:
                            if boundary == "replaced-after-check":
                                pid, unique_id = 8765, 18
                            elif boundary == "same-pid-new-debugger":
                                unique_id = 18
                            elif boundary == "new-interpreter-same-ids":
                                debugger = SimpleNamespace()
                        debugger.process = DebugProcess(pid, unique_id)
                        # Interpret the fixed command emitted by the Swift code in this private test bridge.
                        with redirect_stdout(io.StringIO()) as capture:
                            eval(command[len("script "):], {"__builtins__":{"print": print, "str": str, "setattr": setattr, "getattr": getattr}, "lldb": debugger})
                        output = capture.getvalue()
                    value = {"debugSessionActive":True, "processIdentifier":pid, "output":output, "isWaitingForMore":False}
                elif name == "StopProject":
                    (root / "tab-stop").touch()
                    value = {"stopResult":"fixture", "processIdentifier":8765}
                else:
                    value = {}
                failed = name == "InvokeDebuggerCommand" and first_status and boundary == "verification-error"
                result = {"content": [], "structuredContent":value, "isError":failed}
            else:
                result = {}
            print(json.dumps({"jsonrpc":"2.0", "id":request["id"], "result":result}), flush=True)
        """.write(to: script, atomically: true, encoding: .utf8)
        let automation = XcodeRunAutomation(evaluate: { script in
            if script.contains("skip building true") {
                try Data().write(to: runAccepted)
                throw XcodeRunAutomation.ScriptError(number: -2700, message: "Fixture received an unexpected debug action")
            }
            return script.contains("return selectedName") ? .text("Fixture Device") : .flag(true)
        })
        let device = UUID().uuidString
        let connection = XcodeBuildConnection(makeBridge: {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            child.arguments = ["-u", "DEVELOPER_DIR", "/usr/bin/python3", "-u", script.path, checkout.workspace, toolSchema.path, root.path, boundary]
            return child
        }, runningXcode: { _ in
            FileManager.default.fileExists(atPath: legacyBuildFinished.path) ? 124 : 123
        }, automation: automation, openWorkspace: { _, _ in }, hasDebuggerAccess: { true }, observeProcess: { _ in
            let reused = boundary == "verification-pid-reused" && FileManager.default.fileExists(atPath: ready.path)
            let birth = XcodeRunProcessBirth(seconds: reused ? 20 : 10, microseconds: 4)
            if FileManager.default.fileExists(atPath: stopped.path) {
                switch boundary {
                case "missing-process-observation": return .unavailable
                case "detached-alive": return .running(birth, executable: nil)
                case "still-attached", "stop-error": break
                default: return .exited
                }
            }
            return .running(birth, executable: "/Library/Developer/CoreSimulator/Devices/" + device + "/data/Containers/Bundle/Application/App")
        })
        var parameters = BuildParameters(backend: .xcodeMCP, scheme: "Fixture", destinationID: device)
        parameters.intent = .run
        var record = BuildActivity(project: checkout, parameters: parameters, source: "Fixture")
        record.selectedDeveloperDirectory = developer
        record.stateRevision = 1
        if boundary == "source-changed-during-validation" {
            let source = URL(fileURLWithPath: checkout.path).appendingPathComponent("ReviewFixture.swift")
            try Data("let value = 1".utf8).write(to: source)
            record.strictSource = true
            record.sourceProvenance = .init(admitted: try await SourceRevisionReader.observe(path: checkout.path))
        }
        let id = record.id
        let admission = BuildCoordinator.Admission(project: checkout, parameters: parameters, source: record.source, record: record)
        let history = BuildCoordinator.HistorySnapshot(records: [record], ledger: [id.uuidString: admission], dirtyRequestIDs: [], failed: false)
        let cancelsWhileRunInFlight = ["launch-reply-after-cancel", "launch-reply-missing"].contains(boundary)
        let cancelsDuringExtraction = ["result-extraction", "build-error"].contains(boundary)
        let cancelsDuringVerification = ["verification", "verification-error", "picker-unresponsive", "debugger-unresponsive"].contains(boundary)
        let builds = BuildCoordinator(directory: root.appendingPathComponent("native-run"), helper: .init(fileURLWithPath: "/missing"), defaults: fixture.defaults,
                                      history: history, inspect: { project in
            if boundary == "checkout-changed-during-validation", FileManager.default.fileExists(atPath: finalDestinationProbe.path) {
                var changed = project
                changed.branch = "different-checkout"
                return changed
            }
            if !cancelsWhileRunInFlight, !cancelsDuringVerification, !cancelsDuringExtraction, boundary != "verification-pid-reused",
               FileManager.default.fileExists(atPath: ready.path) {
                try Data().write(to: finalize)
                let deadline = ContinuousClock.now + .seconds(6)
                while !FileManager.default.fileExists(atPath: resume.path), ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(10))
                }
            }
            return project
        }, resolveDeveloper: { _ in developer }, discover: { _, _, _, _, _ in .init() }, readResult: { record, output in
            if cancelsDuringExtraction {
                try? Data().write(to: extracting)
                _ = resumeExtraction.wait(timeout: .now() + 6)
            }
            return BuildResultReader.read(record: record, output: output)
        }, xcode: connection)
        defer { builds.stop(); try? Data().write(to: resume) }
        builds.currentProject = { checkout }
        var showed = false
        builds.showSimulator = { _ in showed = true }
        builds.start(record)
        if legacy {
            let finished = try await builds.waitForActivity(id, afterRevision: nil, timeoutMs: 3500)
            #expect(!finished.timedOut)
            #expect(FileManager.default.fileExists(atPath: legacyBuildFinished.path))
            #expect(!FileManager.default.fileExists(atPath: runAccepted.path))
            #expect(finished.activity.status == .failed)
            #expect(finished.activity.runDiagnostic?.step == "automation.beforeDebug")
            #expect(!builds.busy)
            #expect(!showed)
            await connection.disconnect()
            return
        }
        if ["checkout-changed-during-validation", "source-changed-during-validation", "tab-reused-during-validation", "window-preflight-unresponsive"].contains(boundary) {
            let timeout = boundary == "window-preflight-unresponsive" ? 13_000 : 3500
            let finished = try await builds.waitForActivity(id, afterRevision: nil, timeoutMs: timeout)
            #expect(!finished.timedOut)
            #expect(finished.activity.status == .failed)
            #expect(finished.activity.xcodeDispatchRecorded != true)
            #expect(!FileManager.default.fileExists(atPath: runAccepted.path))
            #expect(!showed)
            if boundary == "source-changed-during-validation" { #expect(finished.activity.errorCode == BuildError.sourceChanged.rawValue) }
            await connection.disconnect()
            return
        }
        if ["verification-pid-reused", "run-output-closed"].contains(boundary) {
            let finished = try await builds.waitForActivity(id, afterRevision: nil, timeoutMs: 3500)
            #expect(!finished.timedOut)
            #expect(finished.activity.status == .unknown)
            #expect(finished.activity.debuggerAttached != true)
            #expect(!showed)
            if boundary == "run-output-closed" {
                #expect(finished.activity.xcodeDispatchRecorded == true)
                #expect(builds.busy)
            }
            await connection.disconnect()
            return
        }
        let marker = cancelsWhileRunInFlight ? runAccepted : cancelsDuringVerification ? ready : cancelsDuringExtraction ? extracting : finalize
        let deadline = ContinuousClock.now + .seconds(5)
        while !FileManager.default.fileExists(atPath: marker.path), builds.activity(id)?.status.isPending == true, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(FileManager.default.fileExists(atPath: marker.path), "status \(String(describing: builds.activity(id)?.status)) error \(String(describing: builds.activity(id)?.runDiagnostic)) \(connection.connectionFailure)")
        try #require(builds.activity(id)?.xcodeRequestID != nil)
        if cancelsDuringVerification { #expect(builds.activity(id)?.debuggerProcessID == 4321) }
        builds.cancel(id)
        try #require(builds.activity(id)?.xcodeCancellationRequested == true)
        try Data().write(to: resume)
        resumeExtraction.signal()
        let longWait = ["missing-window-reply", "launch-reply-missing"].contains(boundary)
        let finished = try await builds.waitForActivity(id, afterRevision: nil, timeoutMs: longWait ? 13_000 : 3500)
        try #require(!finished.timedOut)
        #expect(!showed)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("tab-stop").path))
        let didStop = FileManager.default.fileExists(atPath: stopped.path)
        #expect(didStop == !["replaced", "replaced-after-check", "same-pid-new-debugger", "new-interpreter-same-ids",
                             "missing-window-reply", "build-error", "launch-reply-missing"].contains(boundary))
        if cancelsDuringVerification || ["finalization", "result-extraction", "launch-reply-after-cancel"].contains(boundary) {
            #expect(finished.activity.status == .cancelled)
            #expect(finished.activity.cancellationOutcome == "confirmed")
            #expect(finished.activity.debuggerAttached == false)
            if ["picker-unresponsive", "debugger-unresponsive"].contains(boundary) { #expect(finished.activity.runDiagnostic == nil) }
            #expect(!builds.busy)
        } else if boundary == "build-error" {
            #expect(finished.activity.status == .failed)
            #expect(finished.activity.errorCode == nil)
            #expect(finished.activity.cancellationOutcome != "confirmed")
            #expect(!builds.busy)
        } else {
            #expect(finished.activity.status == .unknown)
            #expect(finished.activity.cancellationOutcome == "requested")
            #expect(finished.activity.errorCode == "xcodeCancellationUnconfirmed")
            #expect(builds.busy)
        }
        if ["still-attached", "detached-alive", "missing-process-observation"].contains(boundary) {
            builds.inspectXcodeState = { _ in .init(.idle) }
            let expected: XcodeRecoveryObservation.State = boundary == "missing-process-observation" ? .unavailable : .busy
            #expect(try await builds.checkUnknown(id).state == expected)
            #expect(builds.busy)
        }
        await connection.disconnect()
    }
}
