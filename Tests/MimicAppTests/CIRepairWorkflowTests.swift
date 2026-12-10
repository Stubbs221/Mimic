//
//  CIRepairWorkflowTests.swift
//  MimicAppTests
//
//  Created by Василий Маслов on 29.10.2026.
import Foundation
import Testing
@testable import MimicCore
@testable import Mimic

@MainActor struct CIRepairWorkflowTests {
    /// Injected xcresult facts exercise the native workflow without Xcode, real CI or the fixed user branch.
    @Test(arguments: [BootstrapPlatform.ios, .tvos])
    func chat537RemainsVerifiedAcrossThreeFedorImportsThen254ResultsPublishOneCommit(platform: BootstrapPlatform) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CIRepairAcceptance-" + UUID().uuidString)
        let checkout = root.appendingPathComponent("checkout"), storage = root.appendingPathComponent("storage"), remote = root.appendingPathComponent("remote.git")
        let suite = UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
        func git(_ path: String, _ args: [String]) throws -> String {
            let result = BranchGitProcess.capture("/usr/bin/git", ["-C", path] + args, directory: nil, environment: nil, timeout: 15)
            try #require(result.0 == 0, "Fixture Git command failed")
            return result.1.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        _ = try git(root.path, ["init", "--bare", remote.path]); _ = try git(checkout.path, ["init", "-b", "feature/source"])
        _ = try git(checkout.path, ["config", "user.name", "Fixture"]); _ = try git(checkout.path, ["config", "user.email", "fixture@example.invalid"])
        for dir in ["Chat", "Fedor", "App.xcworkspace"] { try FileManager.default.createDirectory(at: checkout.appendingPathComponent(dir), withIntermediateDirectories: true) }
        for file in ["Chat/test.swift", "ci.yml", "tests.xctestplan", "Fedor/BillingStatement.swift", "Fedor/ProductOffer.swift", "Fedor/SubscriptionPage.swift"] { try "fixture\n".write(to: checkout.appendingPathComponent(file), atomically: true, encoding: .utf8) }
        _ = try git(checkout.path, ["add", "."]); _ = try git(checkout.path, ["commit", "-m", "fixture"])
        let head = try git(checkout.path, ["rev-parse", "HEAD"])
        _ = try git(checkout.path, ["push", remote.path, "HEAD:refs/heads/feature/source"])
        var original = ProjectContext(path: checkout.path, branch: "feature/source", commit: head)
        original.appleTarget = .init(path: "App.xcworkspace"); original.developerDirectory = "/fixture/Developer"
        let connection = GitLabConnection(baseURL: URL(string: "https://ci.example.invalid")!, projectID: 1, projectPath: "fixture/app")
        let pipeline = try JSONDecoder().decode(CIPipeline.self, from: Data(#"{"id":7,"status":"failed","sha":"merge-sha","ref":"merge-ref","web_url":"https://ci.example.invalid/pipelines/7"}"#.utf8))
        let context = CIContext(project: original, connection: connection)
        let snapshot = CIAnalysisSnapshot(summary: .init(entry: .init(pipeline: pipeline), context: context, accountID: 1, checks: nil, updatedAt: nil, stale: false), connection: connection, mode: .repairAndPush)
        let jobs = [CIFailedCheck(id: 1, name: "Chat", url: URL(string: "https://ci.example.invalid/jobs/1")!), CIFailedCheck(id: 2, name: "Fedor", url: URL(string: "https://ci.example.invalid/jobs/2")!)]
        let owner = "mcp-session:" + UUID().uuidString
        var session = CIRepairSession(snapshot: snapshot, mode: .repairAndPush, jobs: jobs, profileRevision: nil, owner: owner)
        session.source = .init(projectID: 1, branch: "feature/source", headSHA: head, repositoryURL: remote.path)
        session.worktree = root.appendingPathComponent("repair").path; session.stage = "verification"
        session.mappings = ["Chat", "Fedor"].map { CILocalJob(name: $0, platform: $0 == "Fedor" ? platform : .ios, workspace: "App.xcworkspace", scheme: $0, configuration: "Debug", testPlan: "tests.xctestplan", configurationPaths: ["ci.yml"], inputPaths: [$0]) }
        let repairGit = CIRepairGit(); try await repairGit.prepare(session)
        var project = ProjectContext(path: session.worktree!, branch: "(detached)", commit: head)
        project.appleTarget = original.appleTarget; project.developerDirectory = original.developerDirectory
        let destination = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
        func records(_ scheme: String, count: Int, platform: BootstrapPlatform = .ios) throws -> [BuildActivity] {
            let revision = try SourceRevisionReader.capture(path: project.path)
            var provenance = SourceProvenance(admitted: revision); provenance.started = revision; provenance.finished = revision; provenance.stability = "unchangedObserved"
            let tests = (0..<count).map { BuildTest(id: scheme + "Tests/Fixture/test\($0)", target: scheme + "Tests", className: "Fixture", name: "test\($0)") }
            var parameters = BuildParameters(scheme: scheme, destinationID: destination, platform: platform, testPlan: "tests"); parameters.intent = .catalogue
            var catalogue = BuildActivity(project: project, parameters: parameters, source: "Fixture")
            catalogue.status = .succeeded; catalogue.sourceProvenance = provenance; catalogue.selectedDeveloperDirectory = project.developerDirectory; catalogue.owner = owner; catalogue.workflowID = session.id.uuidString
            catalogue.testCatalogue = .init(project: project, developerDirectory: project.developerDirectory!, parameters: parameters, tests: tests)
            parameters.intent = nil; parameters.operation = .test; parameters.testIdentifiers = tests.map(\.id)
            var test = BuildActivity(project: project, parameters: parameters, source: "Fixture")
            test.status = .succeeded; test.exitCode = 0; test.sourceProvenance = provenance; test.selectedDeveloperDirectory = project.developerDirectory; test.owner = owner; test.workflowID = session.id.uuidString; test.selectionID = UUID()
            return [catalogue, test]
        }
        let chat = try records("Chat", count: 537)
        var failed = BuildActivity(project: project, parameters: .init(operation: .buildForTesting, scheme: "Fedor", destinationID: destination, platform: .ios, testPlan: "tests"), source: "Fixture")
        failed.status = .failed; failed.exitCode = 65; failed.owner = owner; failed.workflowID = session.id.uuidString
        let history = BuildHistoryStore(directory: storage); try history.save(chat + [failed])
        func launch() throws -> (TaskCoordinator, MimicIntegration) {
            let builds = BuildCoordinator(directory: storage, helper: URL(fileURLWithPath: "/missing"), defaults: defaults, inspect: { $0 }, resolveDeveloper: { $0.developerDirectory! }, readResult: { record, _ in
                var result = BuildResult(); var proof = TestVerification(); proof.verdict = "passed"; result.verification = proof
                result.testSummary = .init(total: record.parameters.testIdentifiers.count, passed: record.parameters.testIdentifiers.count, failed: 0, skipped: 0, expectedFailures: 0)
                return result
            })
            let model = TaskCoordinator(directory: storage, helperURL: URL(fileURLWithPath: "/missing"), buildCoordinator: builds, defaults: defaults)
            model.projects = [original, project]; model.selectedProjectPath = original.path
            let integration = MimicIntegration(model: model, defaults: defaults); integration.clientCheckouts[owner] = project.path
            return (model, integration)
        }
        let (first, firstBridge) = try launch(); try first.ciRepair.save(session)
        let chatResult = try await firstBridge.ciRepairRequest(.init(method: "record_ci_repair", parameters: ["sessionID": .string(session.id.uuidString), "jobID": .number(1), "activityIDs": .array([.string(chat[1].id.uuidString)])], threadID: owner))
        try #require(chatResult["stage"] != .string("blocked"), Comment(rawValue: chatResult["code"].string ?? "Chat verification failed"))
        session = try first.ciRepair.store.load(session.id); first.stopAndExit()
        #expect(session.verifications.first?.passed == 537)
        for file in ["BillingStatement", "ProductOffer", "SubscriptionPage"] { try "import UnitTestsFoundation\nfixture\n".write(toFile: project.path + "/Fedor/" + file + ".swift", atomically: true, encoding: .utf8) }
        let fedor = try records("Fedor", count: 254, platform: platform)
        let otherPlatform = try records("Fedor", count: 255, platform: platform == .ios ? .tvos : .ios)
        try history.save(chat + [failed] + fedor + otherPlatform)
        let (second, secondBridge) = try launch(); defer { second.stopAndExit() }
        session.stage = "verification"; try second.ciRepair.save(session)
        let wrongPlatformResult = try await secondBridge.ciRepairRequest(.init(method: "record_ci_repair", parameters: ["sessionID": .string(session.id.uuidString), "jobID": .number(2), "activityIDs": .array([.string(otherPlatform[1].id.uuidString)])], threadID: owner))
        #expect(wrongPlatformResult["code"] == .string("verificationRequired"))
        let fedorResult = try await secondBridge.ciRepairRequest(.init(method: "record_ci_repair", parameters: ["sessionID": .string(session.id.uuidString), "jobID": .number(2), "stage": .string("verification"), "activityIDs": .array([.string(fedor[1].id.uuidString)])], threadID: owner))
        try #require(fedorResult["stage"] != .string("blocked"), Comment(rawValue: fedorResult["code"].string ?? "Fedor verification failed"))
        let result = try await secondBridge.ciRepairRequest(.init(method: "publish_ci_repair", parameters: ["sessionID": .string(session.id.uuidString)], threadID: owner))
        try #require(result["stage"] == .string("pushed"), Comment(rawValue: result["code"].string ?? "Publication failed"))
        let saved = try second.ciRepair.store.load(session.id)
        #expect(saved.verifications.map(\.passed).sorted() == [254, 537])
        #expect(saved.verifications.first { $0.jobID == 1 }?.activityIDs == [chat[1].id])
        #expect(try git(checkout.path, ["rev-list", "--count", head + ".." + saved.commitSHA!]) == "1")
        #expect(try git(checkout.path, ["rev-parse", "HEAD"]) == head)
        #expect(!FileManager.default.fileExists(atPath: project.path))
    }
    private func fixture(_ mode: CIRequestMode) throws -> (URL, TaskCoordinator, MimicIntegration, CIRepairSession, UserDefaults, String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CIRepairWorkflow-" + UUID().uuidString)
        let suite = UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        let model = TaskCoordinator(directory: root, helperURL: URL(fileURLWithPath: "/missing"), defaults: defaults)
        let project = ProjectContext(path: root.path, branch: "user", commit: String(repeating: "a", count: 40))
        model.projects = [project]; model.selectedProjectPath = project.path
        let connection = GitLabConnection(baseURL: URL(string: "https://ci.example.invalid")!, projectID: 1, projectPath: "fixture/app")
        let context = CIContext(project: project, connection: connection)
        let pipeline = try JSONDecoder().decode(CIPipeline.self, from: Data(#"{"id":7,"status":"failed","sha":"pipeline-sha","ref":"merge-ref","web_url":"https://ci.example.invalid/pipelines/7","project_id":1}"#.utf8))
        let snapshot = CIAnalysisSnapshot(summary: .init(entry: .init(pipeline: pipeline), context: context, accountID: 1, checks: nil, updatedAt: nil, stale: false), connection: connection, mode: mode)
        let job = CIFailedCheck(id: 4, name: "unit-test-fedor", url: URL(string: "https://ci.example.invalid/jobs/4")!)
        var session = CIRepairSession(snapshot: snapshot, mode: mode, jobs: [job], profileRevision: nil, owner: "owner")
        session.worktree = root.appendingPathComponent("repair").path
        try model.ciRepair.save(session)
        return (root, model, MimicIntegration(model: model, defaults: defaults), session, defaults, suite)
    }

    @Test func publicationRequiresNativeVerificationAndNeverTrustsAnAgentPassClaim() async throws {
        let (root, model, integration, session, defaults, suite) = try fixture(.repairAndPush)
        defer { model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let result = try await integration.ciRepairRequest(.init(method: "publish_ci_repair", parameters: ["sessionID": .string(session.id.uuidString)], threadID: "owner"))
        #expect(result["status"] == .string("blocked"))
        #expect(result["code"] == .string("verificationRequired"))
        #expect(try model.ciRepair.store.load(session.id).commitSHA == nil)
        #expect(model.builds.records.isEmpty && model.records.isEmpty)
        await #expect(throws: (any Error).self) {
            _ = try await integration.ciRepairRequest(.init(method: "record_ci_repair", parameters: ["sessionID": .string(session.id.uuidString), "passed": .bool(true)], threadID: "owner"))
        }
    }

    @Test func analysisAndForeignOwnerCannotAcquirePushAuthority() async throws {
        let (root, model, integration, session, defaults, suite) = try fixture(.analyze)
        defer { model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        await #expect(throws: (any Error).self) {
            _ = try await integration.ciRepairRequest(.init(method: "get_ci_repair", parameters: ["sessionID": .string(session.id.uuidString)], threadID: "another-chat"))
        }
        let result = try await integration.ciRepairRequest(.init(method: "publish_ci_repair", parameters: ["sessionID": .string(session.id.uuidString)], threadID: "owner"))
        #expect(result["status"] == .string("blocked"))
        #expect(model.builds.records.isEmpty && model.records.isEmpty)
    }

    @Test func researchCannotMapAJobOutsideTheProfileWorkspace() async throws {
        let (root, model, integration, session, defaults, suite) = try fixture(.repairAndPush)
        defer { model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let mapping = CILocalJob(name: "unit-test-fedor", platform: .tvos, workspace: "App.xcworkspace", scheme: "Fedor", configuration: "Debug", testPlan: "tests.xctestplan", configurationPaths: ["ci.yml"])
        let result = try await integration.ciRepairRequest(.init(method: "record_ci_repair", parameters: ["sessionID": .string(session.id.uuidString), "jobID": .number(4), "mapping": try .encode(mapping)], threadID: "owner"))
        #expect(result["status"] == .string("blocked"))
        #expect(try model.ciRepair.store.load(session.id).mappings.isEmpty)
        #expect(model.builds.records.isEmpty && model.records.isEmpty)
    }
}
