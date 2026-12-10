//
//  MacroSavedStepsTests.swift
//  MimicAppTests
//
//  Created by Василий Маслов on 03.12.2026.
import AppKit
import Foundation
import MimicCore
import SwiftUI
import Testing
@testable import Mimic

@MainActor
struct MacroSavedStepsTests {
    enum SavedStepScenario: CaseIterable {
        case unknown, reviewFailure, outputUnavailable
    }

    @Test(arguments: SavedStepScenario.allCases) func savedStepRestoresUnknownAttemptOrRetriesFailedReview(scenario: SavedStepScenario) async throws {
        let reviewFails = scenario != .unknown
        let suite = "MacroSavedSteps-" + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite).resolvingSymlinksInPath()
        let source = root.appendingPathComponent("source")
        let catalogue = root.appendingPathComponent("catalogue")
        let defaults = try #require(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        func git(_ arguments: [String]) throws -> String {
            let result = EnvironmentInspector.boundedCapture("/usr/bin/git",
                ["-c", "user.name=Mimic Test", "-c", "user.email=mimic@example.invalid"] + arguments, directory: source.path)
            try #require(result.0 == 0)
            return result.1.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        _ = try git(["init", "--initial-branch=feature/saved-steps"])
        _ = try git(["commit", "--allow-empty", "-m", "Начальный коммит"])
        _ = try git(["update-ref", "refs/remotes/origin/develop", "HEAD"])
        let project = try EnvironmentInspector.project(path: source.path)
        let data = Data(#"""
        {"schemaVersion":1,"id":"fixture","version":"1.0.0","title":"Fixture","requiredFiles":[],"actions":[]}
        """#.utf8)
        let profile = try JSONDecoder().decode(MimicProfile.self, from: data)
        let support = root.appendingPathComponent("support")
        let snapshot = try reviewFails
            ? Profile11Fixture.install(directory: support)
            : ProfileSnapshot(profile: profile, revision: "fixture", directory: root.path)
        let coordinator = reviewFails ? TaskCoordinator(directory: support, defaults: defaults) : nil
        var observed: [UUID] = []
        var admitted: [Bool] = []
        let driver = MacroPreviewModel.BootstrapDriver(capture: { _, _, answers, _ in
            #expect(answers.isEmpty)
            return .init(source: project, execution: nil, stepProfile: snapshot)
        }, wait: { _, _, _ in
            Issue.record("A saved report cannot start Bootstrap")
        }, cancel: { _ in }, ownsActiveCheckout: { _ in false }, submitJenkins: { _, _, _, _ in
            throw ProfileError.action
        }, reconcileJenkins: { _ in throw ProfileError.action }, runSavedStep: { context, admit, _ in
            let range = try await context.fixture.reviewRange(context.settings.base)
            #expect(range.sha == project.commit)
            #expect(context.isolated.path != project.path)
            observed.append(context.attempt.id)
            admitted.append(admit)
            if let coordinator {
                if scenario == .outputUnavailable, observed.count == 1 {
                    let output = coordinator.savedMacroOutput(context.attempt.id)
                    try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data().write(to: output)
                }
                // The pinned base has no review skill, so the local review stops before Codex runs.
                let result = try await coordinator.runSavedMacroStep(context, admit: admit) { _ in }
                #expect(result.status == .failed)
                return result
            }
            return context.result(admit ? .unknown : .succeeded, admit ? "unobserved" : "reportReady")
        })

        func preview() throws -> MacroPreviewModel {
            let library = try MacroPreviewModel.Library(directory: catalogue, defaults: defaults, pilotProfileID: snapshot.id)
            library.updateProfile(snapshot)
            return try MacroPreviewModel(library: library, runsDirectory: nil, checkoutPath: source.path, bootstrapDriver: driver)
        }
        var model: MacroPreviewModel? = try preview()
        let entry = MacroPreviewModel.Entry(id: "test-summary", revision: 0, title: "Сводка", author: "Mimic", editable: true,
                                            appearance: .standard, nodes: [.init(step: reviewFails ? .agentReview : .mergeRequestSummary)], stars: 0, weekly: 0)
        try #require(model?.publish(entry) == true)
        let saved = try #require(model?.entry(entry.id))
        try #require(model?.activatePin(saved, source: project) == .launched)
        for _ in 0..<160 where model?.state.run?.phase != .interrupted { try await Task.sleep(for: .milliseconds(25)) }
        try #require(model?.state.run?.phase == .interrupted)
        let runID = try #require(model?.state.run?.id)
        model = nil

        let restored = try preview()
        #expect(restored.state.recoveryAction == (reviewFails ? .retrySavedStep : .checkSavedStep))
        restored.apply(.init(operation: .resume, runID: runID))
        let expectedPhase: MacroPreviewModel.Phase = reviewFails ? .interrupted : .completed
        for _ in 0..<160 where observed.count < 2 || restored.state.run?.phase != expectedPhase {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(restored.state.run?.phase == expectedPhase)
        #expect(admitted == [true, reviewFails])
        #expect(observed.count == 2 && Set(observed).count == (reviewFails ? 2 : 1))
        #expect(try git(["status", "--porcelain"]).isEmpty)
        #expect(try git(["rev-parse", "HEAD"]) == project.commit)
    }

    enum SavedBuildScenario: CaseIterable {
        case sourceUnavailable, buildCancelled, catalogueCancelled, testsCancelled, buildInterrupted
    }

    @Test(arguments: SavedBuildScenario.allCases) func savedBuildStepRetriesFromKnownOutcome(scenario: SavedBuildScenario) async throws {
        let suite = "SavedBuildOutcome-" + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite).resolvingSymlinksInPath()
        let defaults = try #require(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let source = MacroPreviewFixture(root: root.appendingPathComponent("Source"))
        try await source.prepare(conflict: false)
        let checkout = await source.checkout
        let project = try EnvironmentInspector.project(path: checkout.path)
        var profile = try #require(JSONSerialization.jsonObject(with: Profile11Fixture.data()) as? [String: Any])
        profile["appleTarget"] = ["path": "Fixture.xcodeproj"]
        profile["macroIOSBuild"] = ["scheme": "Fixture", "configuration": "Debug"]
        let snapshot = try Profile11Fixture.install(directory: root, data: JSONSerialization.data(withJSONObject: profile))
        let catalogueCancelled = scenario == .catalogueCancelled
        let buildInterrupted = scenario == .buildInterrupted
        var attempts: [UUID] = []
        let driver = MacroPreviewModel.BootstrapDriver(capture: { _, _, _, _ in
            .init(source: project, execution: nil, stepProfile: snapshot)
        }, wait: { _, _, _ in throw ProfileError.action }, cancel: { _ in }, ownsActiveCheckout: { _ in false },
           submitJenkins: { _, _, _, _ in throw ProfileError.action }, reconcileJenkins: { _ in throw ProfileError.action },
           runSavedStep: { context, admit, persist in
               #expect(admit)
               attempts.append(context.attempt.id)
               var attempt = context.attempt
               var isolated = context.isolated
               let buildHistory: BuildCoordinator.HistorySnapshot?
               if scenario == .sourceUnavailable {
                   isolated = .init(path: root.path, developerDirectory: "/fixture/Developer")
                   buildHistory = nil
               } else {
                   let revision = try SourceRevisionReader.capture(path: isolated.path)
                   attempt.buildRevision = revision
                   attempt.buildProject = isolated
                   try persist(attempt)
                   let id = catalogueCancelled ? attempt.catalogueID : attempt.id
                   var parameters = BuildParameters(operation: catalogueCancelled ? .build : scenario == .testsCancelled ? .test : .buildForTesting,
                                                    scheme: "Fixture")
                   if catalogueCancelled { parameters.intent = .catalogue }
                   var record = BuildActivity(id: id, project: isolated, parameters: parameters, source: "Fixture")
                   record.status = buildInterrupted ? .interrupted : .cancelled
                   record.phase = "build.phase." + record.status.rawValue
                   record.profileRevision = snapshot.revision
                   record.sourceProvenance = .init(admitted: revision)
                   buildHistory = .init(records: [record], ledger: [:], dirtyRequestIDs: [], failed: false)
               }
               let buildRoot = root.appendingPathComponent(attempt.id.uuidString)
               let builds = BuildCoordinator(directory: buildRoot, helper: URL(fileURLWithPath: "/missing"), defaults: defaults,
                                             history: buildHistory)
               let coordinator = TaskCoordinator(directory: root, buildCoordinator: builds, defaults: defaults)
               let input = SavedMacroStepContext(attempt: attempt, node: context.node, run: context.run,
                                                 profile: snapshot, source: project, isolated: isolated, fixture: context.fixture)
               let result = try await coordinator.runSavedMacroStep(input, admit: scenario == .sourceUnavailable, persist: persist)
               if scenario == .sourceUnavailable {
                   let recovered = try await coordinator.runSavedMacroStep(input, admit: false, persist: persist)
                   #expect(recovered.status == .failed)
               }
               try await builds.flushHistory()
               #expect(result.status == (scenario == .sourceUnavailable || buildInterrupted ? .failed : .cancelled))
               return result
           })
        let library = try MacroPreviewModel.Library(directory: root.appendingPathComponent("Catalogue"), defaults: defaults,
                                                    pilotProfileID: snapshot.id)
        library.updateProfile(snapshot)
        let preview = try MacroPreviewModel(library: library, runsDirectory: nil, checkoutPath: project.path, bootstrapDriver: driver)
        var settings = MacroStepSettings()
        settings.simulatorName = "Fixture iPhone"
        settings.simulatorRuntime = "27.2"
        settings.testPlan = "Fixture"
        let usesTestSelection = catalogueCancelled || scenario == .testsCancelled
        if usesTestSelection { settings.testIdentifiers = ["FixtureTests/Tests/testFixture"] }
        let id = "saved-build-retry"
        let kind: MacroPreviewModel.Step = usesTestSelection ? .selectedTests : .buildForTesting
        try #require(preview.publish(.init(id: id, revision: 0, title: "Fixture", author: "Mimic", editable: true,
                                          appearance: .standard, nodes: [.init(step: kind, settings: settings)], stars: 0, weekly: 0)))
        let entry = try #require(preview.entry(id))
        let runID = UUID()
        preview.apply(.init(operation: .launch, macroID: id, revision: UInt64(entry.revision), runID: runID), source: project)
        for _ in 0..<160 where preview.state.run?.phase != .interrupted { try await Task.sleep(for: .milliseconds(25)) }
        try #require(preview.state.recoveryAction == .retrySavedStep)
        let step = preview.state.history.first { $0.id == runID }?.steps?.first
        switch scenario {
        case .buildInterrupted:
            #expect(step?.status == .interrupted)
            #expect(step?.result?.builds?.last?.status == .interrupted)
        case .sourceUnavailable:
            #expect(step?.status == .failed)
        default:
            #expect(step?.status == .cancelled)
            #expect(step?.result?.builds?.last?.status == .cancelled)
        }

        preview.apply(.init(operation: .resume, runID: runID))
        for _ in 0..<160 where attempts.count < 2 || preview.state.run?.phase != .interrupted {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(preview.state.recoveryAction == .retrySavedStep)
        #expect(Set(attempts).count == 2)
    }

    enum SavedBuildRecoveryScenario: CaseIterable {
        case noAdmission, buildQueued, catalogueQueued, testsQueued
        case buildStarted, unreadableJournal, queuedWithUnreadableJournal, unreadableDirectory, legacyReceipt, mismatchedBuild
        case repairedJournalWithStartedBuild, repairedJournalWithPassedTests, repairedJournalWithCancellation
    }

    @Test(arguments: SavedBuildRecoveryScenario.allCases) func savedBuildRecoveryRequiresEvidenceOfNoLaunch(scenario: SavedBuildRecoveryScenario) async throws {
        let suite = "SavedBuildRecovery-" + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite).resolvingSymlinksInPath()
        let defaults = try #require(UserDefaults(suiteName: suite))
        let store = BuildHistoryStore(directory: root)
        defer {
            if scenario == .unreadableDirectory {
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: store.directory.path)
            }
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let project = ProjectContext(path: root.path, developerDirectory: "/fixture/Developer")
        let revision = SourceRevision(rulesRevision: "fixture", digest: "fixture", fileCount: 0)
        let testing = scenario == .catalogueQueued || scenario == .testsQueued || scenario == .repairedJournalWithPassedTests
        let node = MacroPreviewModel.Node(step: testing ? .selectedTests : .buildForTesting)
        let attempt = SavedMacroStepAttempt(nodeID: node.id, buildProject: project, buildRevision: revision)
        let run = MacroPreviewModel.Run(id: UUID(), macroID: "fixture", title: "Fixture", revision: 0,
                                        nodes: [node], answers: [:], checkout: root)
        var profile = try #require(JSONSerialization.jsonObject(with: Profile11Fixture.data()) as? [String: Any])
        profile["appleTarget"] = ["path": "Fixture.xcodeproj"]
        profile["macroIOSBuild"] = ["scheme": "Fixture", "configuration": "Debug"]
        let snapshot = try Profile11Fixture.install(directory: root, data: JSONSerialization.data(withJSONObject: profile))
        var parameters = BuildParameters(operation: testing ? .test : .buildForTesting, scheme: "Fixture")
        if scenario == .catalogueQueued { parameters.operation = .build; parameters.intent = .catalogue }
        let activityID = scenario == .catalogueQueued ? attempt.catalogueID : attempt.id
        var activity = BuildActivity(id: activityID, project: project, parameters: parameters, source: "Макросы")
        activity.stateRevision = 1
        activity.profileRevision = scenario == .mismatchedBuild ? "another-revision" : snapshot.revision
        activity.sourceProvenance = .init(admitted: revision)
        switch scenario {
        case .buildStarted, .repairedJournalWithStartedBuild:
            activity.status = .running
            activity.startedAt = .now
        case .repairedJournalWithPassedTests:
            activity.status = .succeeded
            activity.startedAt = .now
            activity.exitCode = 0
        default:
            break
        }

        switch scenario {
        case .noAdmission:
            break
        case .unreadableJournal, .unreadableDirectory, .legacyReceipt, .repairedJournalWithStartedBuild, .repairedJournalWithPassedTests:
            try store.save([])
        default:
            try store.save([activity])
        }
        if scenario == .unreadableDirectory {
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: store.directory.path)
            guard !FileManager.default.isReadableFile(atPath: store.directory.path) else { return }
        }
        let repairedWithRecord = [.repairedJournalWithStartedBuild, .repairedJournalWithPassedTests, .repairedJournalWithCancellation].contains(scenario)
        let hasUnreadableJournal = repairedWithRecord || scenario == .unreadableJournal || scenario == .queuedWithUnreadableJournal
        let journalURL = store.directory.appendingPathComponent(BuildHistoryStore.requestJournalName)
        if hasUnreadableJournal {
            try Data("unreadable".utf8).write(to: journalURL)
        }
        if scenario == .legacyReceipt {
            let receipt = BuildCoordinator.Admission(project: project, parameters: parameters, source: "Fixture")
            try JSONEncoder().encode([attempt.id.uuidString: receipt]).write(to: store.directory.appendingPathComponent("requests.json"))
        }

        let history = await BuildCoordinator.loadHistory(directory: root)
        let builds = BuildCoordinator(directory: root, helper: URL(fileURLWithPath: "/missing"), defaults: defaults, history: history)
        let coordinator = TaskCoordinator(directory: root, buildCoordinator: builds, defaults: defaults)
        let context = SavedMacroStepContext(attempt: attempt, node: node, run: run, profile: snapshot,
                                            source: project, isolated: project, fixture: MacroPreviewFixture(root: root))
        func check() async throws -> SavedMacroStepResult {
            try await coordinator.runSavedMacroStep(context, admit: false) { _ in
                Issue.record("Checking a saved attempt must not submit work")
            }
        }
        let result = try await check()
        switch scenario {
        case .noAdmission:
            #expect(result.status == .failed)
            #expect(result.activityID == nil)
        case .buildQueued, .catalogueQueued, .testsQueued:
            #expect(result.status == .failed)
            #expect(result.activityID == activityID)
            #expect(result.activityStatus == .interrupted)
        default:
            #expect(result.status == .unknown)
        }
        #expect(result.id == attempt.id)
        if hasUnreadableJournal {
            let reopenedCoordinator: TaskCoordinator?
            if scenario == .repairedJournalWithPassedTests {
                let partialHistory = await BuildCoordinator.loadHistory(directory: root)
                #expect(partialHistory.failed)
                reopenedCoordinator = TaskCoordinator(directory: root, buildHistory: partialHistory, defaults: defaults)
            } else {
                reopenedCoordinator = nil
            }
            try FileManager.default.removeItem(at: journalURL)
            if repairedWithRecord {
                if scenario == .repairedJournalWithCancellation {
                    let interrupted = try #require(builds.activity(activityID))
                    #expect(interrupted.status == .interrupted)
                    #expect(interrupted.stateRevision == 2)
                    #expect(interrupted.restartRecoveryRevision == 2)
                    // A later history snapshot can contain the provisional row while SQLite holds the cancellation.
                    try store.saveSnapshot([interrupted])
                    activity.status = .cancelled
                    activity.phase = "build.phase.cancelled"
                    activity.cancellationOutcome = "cancelledBeforeStart"
                    activity.stateRevision = 2
                }
                let receipt = BuildCoordinator.Admission(project: project, parameters: parameters, source: activity.source, record: activity)
                try BuildRequestJournal<BuildCoordinator.Admission>(directory: store.directory).save([activityID.uuidString: receipt])
            }
            if scenario == .repairedJournalWithPassedTests {
                var verification = TestVerification()
                verification.verdict = "passed"
                var result = BuildResult()
                result.verification = verification
                result.sources = ["xcresultBuild"]
                try BuildResultStore(root: store.directory).save(result, id: activityID)
            }
            let recovered = try await check()
            switch scenario {
            case .unreadableJournal:
                #expect(recovered.status == .failed)
                #expect(recovered.activityID == nil)
            case .queuedWithUnreadableJournal:
                #expect(recovered.status == .failed)
                #expect(recovered.activityID == activityID)
                #expect(recovered.activityStatus == .interrupted)
            case .repairedJournalWithStartedBuild:
                #expect(recovered.status == .unknown)
                #expect(recovered.activityID == activityID)
            case .repairedJournalWithPassedTests:
                #expect(recovered.status == .succeeded)
                #expect(recovered.activityID == activityID)
                #expect(builds.activity(activityID)?.status == .succeeded)
                let warnings = MacroPreviewModel.Node(step: .buildWarnings)
                var next = run
                next.nodes.append(warnings)
                next.step = 1
                next.stepResults = [0: .init(builds: [.init(id: activityID, status: .succeeded, exitCode: 0)])]
                let nextContext = SavedMacroStepContext(attempt: .init(nodeID: warnings.id), node: warnings, run: next,
                                                        profile: snapshot, source: project, isolated: project, fixture: context.fixture)
                let reopened = try #require(reopenedCoordinator)
                #expect(reopened.builds.activity(activityID) == nil)
                let checkWarnings = try await reopened.runSavedMacroStep(nextContext, admit: true) { _ in
                    Issue.record("Checking warnings must not submit work")
                }
                #expect(checkWarnings.status == .succeeded)
                #expect(checkWarnings.activityID == activityID)
                reopened.showBuildResult(activityID)
                #expect(reopened.builds.selectedID == activityID)
                #expect(reopened.visibleTaskHistory.contains { $0.id == activityID })
            case .repairedJournalWithCancellation:
                #expect(recovered.status == .cancelled)
                #expect(recovered.activityID == activityID)
                #expect(builds.activity(activityID)?.status == .cancelled)
                let reopened = await BuildCoordinator.loadHistory(directory: root)
                #expect(reopened.ledger[activityID.uuidString]?.record?.status == .cancelled)
            default:
                Issue.record("Unexpected journal recovery scenario")
            }
        }
        #expect(!builds.hasPending)
        try await builds.flushHistory()
    }

    @Test func legacySimulatorBuildCheckpointPreservesProductsWhenRetried() async throws {
        let suite = "MacroLegacyProduct-" + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite).resolvingSymlinksInPath()
        let defaults = try #require(UserDefaults(suiteName: suite))
        let source = MacroPreviewFixture(root: root.appendingPathComponent("Source"))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try await source.prepare(conflict: false)
        let checkout = await source.checkout
        let project = try EnvironmentInspector.project(path: checkout.path)
        let data = Data(#"""
        {"schemaVersion":1,"id":"fixture","version":"1.0.0","title":"Fixture","requiredFiles":[],"actions":[],
         "appleTarget":{"path":"Fixture.xcodeproj"},"macroIOSBuild":{"scheme":"Fixture","configuration":"Debug"}}
        """#.utf8)
        let profile = try JSONDecoder().decode(MimicProfile.self, from: data)
        let snapshot = ProfileSnapshot(profile: profile, revision: "fixture", directory: root.path)
        var received: [MacroPreviewModel.BuildAttempt] = []
        let driver = MacroPreviewModel.BootstrapDriver(capture: { _, _, _, _ in
            .init(source: project, execution: nil, iosBuildProfile: snapshot, stepProfile: snapshot)
        }, wait: { _, _, _ in throw ProfileError.action }, cancel: { _ in }, ownsActiveCheckout: { _ in false },
           submitJenkins: { _, _, _, _ in throw ProfileError.action }, reconcileJenkins: { _ in throw ProfileError.action },
           build: .init(prepare: { _, isolated, _ in
               .init(id: UUID(), project: isolated,
                     parameters: .init(scheme: "Fixture", configuration: "Debug", destinationID: UUID().uuidString, platform: .ios),
                     sourceRevision: try SourceRevisionReader.capture(path: isolated.path))
           }, wait: { attempt, _, admit in
               #expect(admit)
               received.append(attempt)
               return .init(id: attempt.id, status: .failed, exitCode: 7)
           }, recoverResource: { _, _, _, _, _ in throw ProfileError.action }, cancel: { _ in }))
        let catalogue = root.appendingPathComponent("catalogue")
        func preview() throws -> MacroPreviewModel {
            let library = try MacroPreviewModel.Library(directory: catalogue, defaults: defaults, pilotProfileID: snapshot.id)
            library.updateProfile(snapshot)
            let preview = try MacroPreviewModel(library: library, runsDirectory: nil, checkoutPath: project.path, bootstrapDriver: driver)
            preview.updateIOSBuildPreset(profile.macroIOSBuild)
            return preview
        }
        var settings = MacroStepSettings()
        settings.simulatorName = "Fixture iPhone"
        settings.simulatorRuntime = "27.2"
        var initial: MacroPreviewModel? = try preview()
        let id = "legacy-product"
        try #require(initial?.publish(.init(id: id, revision: 0, title: "Fixture", author: "Mimic", editable: true,
                                           appearance: .standard, nodes: [.init(step: .buildIOS), .init(step: .openSimulator, settings: settings)],
                                           stars: 0, weekly: 0)) == true)
        let entry = try #require(initial?.entry(id))
        let runID = UUID()
        initial?.apply(.init(operation: .launch, macroID: id, revision: UInt64(entry.revision), runID: runID), source: project)
        for _ in 0..<160 where initial?.state.recoveryAction != .retryBuild { try await Task.sleep(for: .milliseconds(25)) }
        try #require(initial?.state.recoveryAction == .retryBuild)
        let checkpoint = MacroPreviewModel.checkoutStateDirectory(in: catalogue, checkoutPath: project.path).appendingPathComponent("pending.json")
        let saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: checkpoint)) as? [String: Any])
        let savedAttempt = try #require(saved["build"] as? [String: Any])
        #expect(savedAttempt["preserveProducts"] == nil)
        initial = nil

        let restored = try preview()
        try #require(restored.state.recoveryAction == .retryBuild)
        restored.apply(.init(operation: .resume, runID: runID))
        for _ in 0..<160 where received.count < 2 || restored.state.recoveryAction != .retryBuild {
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(received.count == 2)
        #expect(received.last?.preserveProducts == true)
        #expect(received.first?.id != received.last?.id)
    }

    @Test func savedDeviceUsesExactAvailableIOSNameAndRuntime() throws {
        let phone = UUID()
        let older = UUID()
        let tv = UUID()
        func inventory(duplicates: Bool) throws -> Data {
            func device(_ id: UUID, isAvailable: Bool = true) -> [String: Any] {
                ["name": "Smoke", "udid": id.uuidString, "isAvailable": isAvailable]
            }
            return try JSONSerialization.data(withJSONObject: ["devices": [
                "com.apple.CoreSimulator.SimRuntime.iOS-27-2": [device(phone), device(UUID(), isAvailable: duplicates)],
                "com.apple.CoreSimulator.SimRuntime.iOS-27-1": [device(older)],
                "com.apple.CoreSimulator.SimRuntime.tvOS-27-2": [device(tv)]
            ]])
        }
        var settings = MacroStepSettings()
        settings.simulatorName = "Smoke"
        settings.simulatorRuntime = "27.2"
        #expect(try MacroSimulatorDestination.match(settings, data: inventory(duplicates: false)) == phone)
        #expect(try MacroSimulatorDestination.match(settings, data: inventory(duplicates: true)) == nil)
        settings.simulatorRuntime = "27.3"
        #expect(try MacroSimulatorDestination.match(settings, data: inventory(duplicates: false)) == nil)
    }

    @Test func pipelineLookupRejectsOtherCommitsSourcesAndProjects() async throws {
        let sha = String(repeating: "a", count: 40)
        let branch = "feature/macro"
        let base = try #require(URL(string: "https://gitlab.example.invalid"))
        let connection = GitLabConnection(baseURL: base, projectID: 7, projectPath: "fixture/app")
        let client = GitLabClient(transport: MacroPipelineTransport(sha: sha, branch: branch))
        let pipeline = try await client.pushPipeline(connection: connection, branch: branch, sha: sha, token: "fixture")
        #expect(pipeline?.id == 13)
    }

    @Test func savedTestFieldsRenderAtDefaultScale() throws {
        let suite = "MacroSavedStepRender-" + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let defaults = try #require(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let preview = try MacroPreviewModel(directory: directory, defaults: defaults)
        var entry = try #require(preview.entry("preview-5"))
        var settings = MacroStepSettings()
        settings.simulatorName = "iPhone — устройство для дымового прогона"
        settings.simulatorRuntime = "27.2"
        settings.testPlan = "Smoke"
        settings.testIdentifiers = ["SmokeUITests/ProfileNavigationTests/testSelectSubscriptionForPrimaryProfile"]
        entry.nodes = [.init(step: .selectedTests, settings: settings), .init(step: .mergeRequestSummary)]
        _ = NSApplication.shared
        let view = MacroPreviewEditor(model: preview, draft: entry) { _ in }
            .frame(width: 640).environment(\.mimicTextScale, 1)
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        #expect(size.width == 640 && size.height > 310)
        guard let folder = ProcessInfo.processInfo.environment["MIMIC_MACRO_EDITOR_RENDER_DIR"] else { return }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        let output = URL(fileURLWithPath: folder)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try png.write(to: output.appendingPathComponent("saved-tests-at-100.png"))
    }
}

private struct MacroPipelineTransport: CIHTTPTransport {
    let sha: String
    let branch: String

    func send(_ request: URLRequest) async throws -> CIHTTPResponse {
        let url = try #require(request.url)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(url.path == "/api/v4/projects/7/pipelines")
        #expect(query?.first(where: { $0.name == "ref" })?.value == branch)
        #expect(query?.first(where: { $0.name == "sha" })?.value == sha)
        #expect(query?.first(where: { $0.name == "source" })?.value == "push")
        func pipeline(_ id: Int, commit: String, source: String = "push", project: Int = 7) -> [String: Any] {
            ["id": id, "ref": branch, "sha": commit, "source": source, "project_id": project, "status": "success",
             "web_url": "https://gitlab.example.invalid/fixture/app/-/pipelines/\(id)"]
        }
        let body = try JSONSerialization.data(withJSONObject: [
            pipeline(14, commit: String(repeating: "b", count: 40)), pipeline(13, commit: sha),
            pipeline(15, commit: sha, source: "trigger"), pipeline(12, commit: sha), pipeline(16, commit: sha, project: 9)
        ])
        return .init(data: body, status: 200)
    }
}
