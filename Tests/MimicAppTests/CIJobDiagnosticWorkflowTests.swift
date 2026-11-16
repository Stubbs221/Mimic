//
//  CIJobDiagnosticWorkflowTests.swift
//  MimicAppTests
//
//  Created by Василий Маслов on 29.10.2026.
import Foundation
import Testing
import MimicCore
@testable import Mimic

private actor DiagnosticWorkflowHTTP: CIHTTPTransport {
    var diagnosticPaths: [String] = []
    func send(_ request: URLRequest) async throws -> CIHTTPResponse { throw CIError.network }
    func sendBounded(_ request: URLRequest, maximumBytes: Int) async throws -> CIHTTPResponse {
        let path = request.url!.path; diagnosticPaths.append(path)
        if path.hasSuffix("/trace") { return .init(data: Data("build-for-testing\nerror: UnitTestsFoundation cannot be built dynamically\n".utf8), status: 200) }
        return .init(data: Data(#"{"id":3,"pipeline":{"id":7,"project_id":9,"sha":"pinned"},"commit":{"id":"pinned"}}"#.utf8), status: 200)
    }
}

@MainActor private struct DiagnosticWorkflowCredentials: CICredentialStore {
    func token(for id: UUID, interaction: CICredentialInteraction) throws -> String { #expect(interaction == .silent); return "fixture-token" }
    func save(_ token: String, for id: UUID) throws { Issue.record("Unexpected credential write") }
    func remove(_ id: UUID) throws { Issue.record("Unexpected credential removal") }
}

@MainActor struct CIJobDiagnosticWorkflowTests {
    @Test func nativeRoutingPinsStoredSnapshotAndNeverPersistsTraceOrStartsLocalWork() async throws {
        let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("CIJobDiagnosticWorkflow-" + UUID().uuidString)
        let suite = UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let transport = DiagnosticWorkflowHTTP(), client = GitLabClient(transport: transport)
        let settings = CISettingsModel(credentials: DiagnosticWorkflowCredentials(), store: DefaultsCIConfigurationStore(defaults: defaults), client: client)
        let model = TaskCoordinator(directory: root, helperURL: URL(fileURLWithPath: "/missing"), defaults: defaults, ciClient: client, ciSettings: settings)
        defer { model.stopAndExit() }
        let project = ProjectContext(path: root.path, branch: "local", commit: "different-local-sha")
        model.projects = [project]; model.selectedProjectPath = project.path
        let connection = GitLabConnection(baseURL: URL(string: "https://ci.example.invalid")!, projectID: 9, projectPath: "fixture/app")
        let context = CIContext(project: project, connection: connection)
        model.ciMonitor.setDesktop(context)
        let state = try #require(model.ciMonitor.state(for: context))
        let pipeline = try JSONDecoder().decode(CIPipeline.self, from: Data(#"{"id":7,"status":"failed","sha":"pinned","ref":"remote","web_url":"https://ci.example.invalid/pipelines/7","project_id":9}"#.utf8))
        let snapshot = CIAnalysisSnapshot(summary: .init(entry: .init(pipeline: pipeline), context: context, accountID: state.user?.id, checks: nil, updatedAt: nil, stale: false), connection: connection)
        try CIAnalysisSnapshotStore(root: model.builds.artifactRoot).save(snapshot)
        let integration = MimicIntegration(model: model, defaults: defaults)
        var parameters: [String: BridgeValue] = ["snapshotID": .string(snapshot.taskID.uuidString), "projectID": .number(9), "pipelineID": .number(7), "jobID": .number(3), "sha": .string("pinned"), "userAuthorized": .bool(false)]
        let denied = try await integration.handle(.init(method: "get_ci_job_diagnostic", parameters: parameters, helperIdentity: .current))
        #expect(denied["code"] == .string("explicitAuthorizationRequired"))
        #expect(await transport.diagnosticPaths.isEmpty)
        parameters["userAuthorized"] = .bool(true)
        let result = try await integration.handle(.init(method: "get_ci_job_diagnostic", parameters: parameters, helperIdentity: .current))
        #expect(result["status"] == .string("ready") && result["sha"] == .string("pinned"))
        #expect(result["lines"].array?.contains { $0["number"] == .number(2) && $0["text"].string?.contains("UnitTestsFoundation") == true } == true)
        #expect(model.builds.records.isEmpty && model.records.isEmpty)
        #expect(await transport.diagnosticPaths == ["/api/v4/projects/9/jobs/3", "/api/v4/projects/9/jobs/3/trace"])
        let stored = try FileManager.default.contentsOfDirectory(atPath: model.builds.artifactRoot.appendingPathComponent("CIAnalysis").path)
        #expect(stored == [snapshot.taskID.uuidString + ".json"])
        let stale = try await integration.handle(.init(method: "get_ci_job_diagnostic", parameters: parameters, helperIdentity: .init(version: "old", build: "201", toolSchemaRevision: 4)))
        #expect(stale["code"] == .string("incompatibleToolSchema"))
        parameters["sha"] = .string("different-local-sha")
        await #expect(throws: BuildError.context) { try await integration.handle(.init(method: "get_ci_job_diagnostic", parameters: parameters, helperIdentity: .current)) }
        #expect(await transport.diagnosticPaths.count == 2)
    }
}
