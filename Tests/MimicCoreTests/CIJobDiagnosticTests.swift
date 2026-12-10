//
//  CIJobDiagnosticTests.swift
//  MimicCoreTests
//
//  Created by Василий Маслов on 29.10.2026.
import Foundation
import Testing
@testable import MimicCore

actor DiagnosticHTTPFixture: CIHTTPTransport {
    enum Mode: Sendable { case success, snapshotFailure, wrongJob, wrongPipeline, wrongProject, wrongSHA, oversized, missing, forbidden, noError, partial, longLine }
    let mode: Mode
    var paths: [String] = []
    init(_ mode: Mode) { self.mode = mode }
    func send(_ request: URLRequest) async throws -> CIHTTPResponse { Issue.record("Unbounded transport must never handle diagnostics"); throw CIError.network }
    func sendBounded(_ request: URLRequest, maximumBytes: Int) async throws -> CIHTTPResponse {
        let path = request.url!.path; paths.append(path)
        #expect(request.httpMethod == "GET")
        if mode == .forbidden { return .init(data: Data(), status: 403) }
        if path.hasSuffix("/trace") {
            if mode == .missing { return .init(data: Data(), status: 404) }
            if mode == .oversized { return .init(data: Data(repeating: 65, count: maximumBytes + 1), status: 200) }
            if mode == .noError { return .init(data: Data("building\n".utf8), status: 200) }
            if mode == .snapshotFailure {
                let failed = "Test Case '-[SnapshotTests test_Config2]' failed (0.2 seconds)."
                let lines = ["[xctest] *** ERROR: failed to load 'RawCamera' bundle", "Test Case '-[SnapshotTests test_Config1]' passed (0.1 seconds)."]
                    + Array(repeating: "running tests", count: 30)
                    + ["Fixture.swift:42: error: -[SnapshotTests test_Config2] : failed - Snapshot does not match reference", failed]
                return .init(data: Data(lines.joined(separator: "\n").utf8), status: 200)
            }
            if mode == .longLine { return .init(data: Data(("error: " + String(repeating: "a", count: 20_000)).utf8), status: 200) }
            let lines = Array(repeating: "compile", count: 1769) + ["warning: skipping cache due to an error: cache lock missing", "TOKEN=opaque-value", "Authorization: Bearer private-value", "-----BEGIN PRIVATE KEY-----", "secret key bytes", "-----END PRIVATE KEY-----", "\u{1B}[31mbuild-for-testing\u{1B}[0m", "error: Swift package target 'UnitTestsFoundation' is linked as a static library but cannot be built dynamically because there is a package product with the same name.", "credential fixture-token", "PASSWORD='do not expose'", "exit 65"]
            return .init(data: Data((lines.joined(separator: "\n") + "\n" + (mode == .partial ? "TOKEN=unfinished" : "")).utf8), status: 200, moreData: mode == .partial)
        }
        let job: [String: Any] = ["id": mode == .wrongJob ? 2 : 18335835, "pipeline": ["id": mode == .wrongPipeline ? 3 : 2886895, "project_id": mode == .wrongProject ? 8 : 272, "sha": mode == .wrongSHA ? "other" : "pinned"], "commit": ["id": "pinned"]]
        return .init(data: try JSONSerialization.data(withJSONObject: job), status: 200)
    }
}

private struct UnboundedOnlyDiagnosticTransport: CIHTTPTransport {
    func send(_ request: URLRequest) async throws -> CIHTTPResponse { Issue.record("Unbounded fallback is forbidden"); throw CIError.network }
}

struct CIJobDiagnosticTests {
    private func context(authorized: Bool = true) -> (GitLabConnection, CIAnalysisSnapshot, CIJobDiagnosticRequest) {
        let connection = GitLabConnection(baseURL: URL(string: "https://ci.example.invalid")!, projectID: 272, projectPath: "fixture/app")
        let pipeline = CIPipeline(id: 2886895, status: "failed", sha: "pinned", ref: "fixture", webURL: connection.baseURL, createdAt: nil, projectID: 272)
        let snapshot = CIAnalysisSnapshot(summary: .init(entry: .init(pipeline: pipeline), context: .init(project: .init(path: "/fixture"), connection: connection), accountID: 1, checks: nil, updatedAt: nil, stale: false), connection: connection)
        return (connection, snapshot, .init(snapshotID: snapshot.taskID, projectID: 272, pipelineID: 2886895, jobID: 18335835, sha: "pinned", userAuthorized: authorized))
    }
    @Test(arguments: [DiagnosticHTTPFixture.Mode.success, .partial]) func emptyJUnitBuildFailureReturnsOnlyBoundedSanitizedSourceLines(mode: DiagnosticHTTPFixture.Mode) async throws {
        let (connection, snapshot, input) = context(), transport = DiagnosticHTTPFixture(mode)
        let result = try await GitLabClient(transport: transport).diagnostic(input, snapshot: snapshot, connection: connection, token: "fixture-token")
        #expect(result.status == "ready" && result.truncated)
        #expect(result.scanComplete == (mode == .success))
        #expect(result.lines.contains { $0.number == 1777 && $0.text.contains("UnitTestsFoundation") })
        #expect(result.lines.count <= 25 && result.lines.reduce(0) { $0 + $1.text.utf8.count } <= 16 * 1024)
        let text = result.lines.map(\.text).joined(separator: "\n")
        for secret in ["opaque-value", "private-value", "secret key bytes", "fixture-token", "do not expose", "unfinished", "\u{1B}"] { #expect(!text.contains(secret)) }
        #expect(result.sha == "pinned" && result.snapshotID == snapshot.taskID && result.source.hasSuffix("/projects/272/jobs/18335835/trace"))
        #expect(await transport.paths == ["/api/v4/projects/272/jobs/18335835", "/api/v4/projects/272/jobs/18335835/trace"])
    }
    @Test func reportsSnapshotAssertionInsteadOfFrameworkStartupError() async throws {
        let (connection, snapshot, input) = context()
        let result = try await GitLabClient(transport: DiagnosticHTTPFixture(.snapshotFailure))
            .diagnostic(input, snapshot: snapshot, connection: connection, token: "fixture-token")
        #expect(result.lines.contains { $0.number == 33 && $0.text.contains("Snapshot does not match reference") })
        #expect(!result.lines.contains { $0.text.contains("RawCamera") })
    }
    @Test(arguments: [DiagnosticHTTPFixture.Mode.wrongJob, .wrongPipeline, .wrongProject, .wrongSHA]) func mismatchedMetadataNeverReadsTrace(mode: DiagnosticHTTPFixture.Mode) async throws {
        let (connection, snapshot, input) = context(), transport = DiagnosticHTTPFixture(mode)
        let result = try await GitLabClient(transport: transport).diagnostic(input, snapshot: snapshot, connection: connection, token: "fixture")
        #expect(result.reason == "jobIdentityMismatch" && result.lines.isEmpty)
        #expect(await transport.paths.count == 1)
    }
    @Test(arguments: [DiagnosticHTTPFixture.Mode.oversized, .missing, .forbidden, .noError, .longLine]) func unavailableNeverFallsBackOrReturnsRawOutput(mode: DiagnosticHTTPFixture.Mode) async throws {
        let (connection, snapshot, input) = context(), transport = DiagnosticHTTPFixture(mode)
        let result = try await GitLabClient(transport: transport).diagnostic(input, snapshot: snapshot, connection: connection, token: "fixture")
        #expect(result.status == "unavailable" && result.reason != nil && result.lines.isEmpty)
        #expect(await transport.paths.count <= 2)
    }
    @Test func transportWithoutBoundedCapabilityExplicitlyReportsUnavailable() async throws {
        let (connection, snapshot, input) = context()
        let result = try await GitLabClient(transport: UnboundedOnlyDiagnosticTransport()).diagnostic(input, snapshot: snapshot, connection: connection, token: "fixture")
        #expect(result.status == "unavailable" && result.reason == "boundedRetrievalUnavailable" && result.lines.isEmpty)
    }
    @Test func missingAuthorizationAndWrongSnapshotStopBeforeHTTP() async throws {
        let (connection, snapshot, input) = context(authorized: false), transport = DiagnosticHTTPFixture(.success)
        await #expect(throws: WorkflowFieldError.self) { try await GitLabClient(transport: transport).diagnostic(input, snapshot: snapshot, connection: connection, token: "fixture") }
        let wrong = CIJobDiagnosticRequest(snapshotID: UUID(), projectID: 272, pipelineID: 2886895, jobID: 18335835, sha: "pinned", userAuthorized: true)
        await #expect(throws: BuildError.context) { try await GitLabClient(transport: transport).diagnostic(wrong, snapshot: snapshot, connection: connection, token: "fixture") }
        #expect(await transport.paths.isEmpty)
    }
}
