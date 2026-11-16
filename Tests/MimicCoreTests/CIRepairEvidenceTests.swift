//
//  CIRepairEvidenceTests.swift
//  MimicCoreTests
//
//  Created by Василий Маслов on 29.10.2026.
import Foundation
import Testing
@testable import MimicCore

private actor RepairEvidenceHTTP: CIHTTPTransport {
    let partial: Bool
    let ambiguousMR: Bool
    init(partial: Bool = false, ambiguousMR: Bool = false) { self.partial = partial; self.ambiguousMR = ambiguousMR }
    func sendBounded(_ request: URLRequest, maximumBytes: Int) async throws -> CIHTTPResponse {
        let result = try await send(request)
        #expect(result.data.count <= maximumBytes)
        return result
    }
    func send(_ request: URLRequest) async throws -> CIHTTPResponse {
        let url = request.url!, path = url.path
        let body: Any
        if path.hasSuffix("/pipelines/7/merge_requests") { body = ambiguousMR ? [["iid": 3], ["iid": 4]] : [["iid": 3]] }
        else if path.hasSuffix("/merge_requests/3") { body = ["state": "opened", "source_project_id": 2, "source_branch": "feature/source", "sha": String(repeating: "a", count: 40), "web_url": "https://ci.example.invalid/team/app/-/merge_requests/3"] }
        else if path.hasSuffix("/projects/2") { body = ["ssh_url_to_repo": "git@ci.example.invalid:fork/app.git"] }
        else if path.hasSuffix("/jobs") {
            let latest = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "include_retried" })?.value == "false"
            if latest && partial { return .init(data: Data(), status: 403) }
            let pipeline: [String: Any] = ["id": 7, "project_id": 1, "sha": String(repeating: "b", count: 40)]
            var jobs: [[String: Any]] = [["id": 11, "name": "tests: [ios]", "stage": "test", "status": "success", "allow_failure": false, "pipeline": pipeline], ["id": 12, "name": "tests: [other]", "stage": "test", "status": "failed", "allow_failure": false, "pipeline": pipeline]]
            if !latest { jobs.append(["id": 10, "name": "tests: [ios]", "stage": "test", "status": "failed", "allow_failure": false, "pipeline": pipeline]) }
            body = jobs
        } else if path.hasSuffix("/test_report") || path.hasSuffix("/test_report_summary") { body = ["test_suites": []] }
        else if path.hasSuffix("/bridges") { body = [] as [String] }
        else { body = ["id": 7, "project_id": 1, "sha": String(repeating: "b", count: 40), "ref": "refs/merge-requests/3/merge", "status": "failed", "web_url": "https://ci.example.invalid/pipelines/7"] }
        return .init(data: try JSONSerialization.data(withJSONObject: body), status: 200)
    }
}

struct CIRepairEvidenceTests {
    private func snapshot() -> CIAnalysisSnapshot {
        let connection = GitLabConnection(baseURL: URL(string: "https://ci.example.invalid")!, projectID: 1, projectPath: "team/app")
        let context = CIContext(project: .init(path: "/fixture", branch: "local", commit: "local"), connection: connection)
        let pipeline = CIPipeline(id: 7, status: "failed", sha: String(repeating: "b", count: 40), ref: "refs/merge-requests/3/merge", webURL: URL(string: "https://ci.example.invalid/pipelines/7")!, createdAt: nil, projectID: 1)
        return CIAnalysisSnapshot(summary: .init(entry: .init(pipeline: pipeline), context: context, accountID: 1, checks: nil, updatedAt: nil, stale: false), connection: connection, mode: .repairAndPush)
    }
    @Test func resolvesForkSourceBranchAndHeadSeparatelyFromMergePipeline() async throws {
        let snapshot = snapshot(), connection = try #require(snapshot.connection)
        let source = try await GitLabClient(transport: RepairEvidenceHTTP()).repairSource(snapshot: snapshot, connection: connection, token: "fixture")
        #expect(source.projectID == 2 && source.branch == "feature/source")
        #expect(source.headSHA != snapshot.summary.sha && source.repositoryURL == "git@ci.example.invalid:fork/app.git")
        await #expect(throws: (any Error).self) {
            _ = try await GitLabClient(transport: RepairEvidenceHTTP(ambiguousMR: true)).repairSource(snapshot: snapshot, connection: connection, token: "fixture")
        }
    }
    @Test(arguments: [false, true]) func confirmsSuccessfulReplacementOnlyWithCompleteExactCurrentJobListing(partial: Bool) async throws {
        let snapshot = snapshot(), connection = try #require(snapshot.connection)
        let evidence = try await GitLabClient(transport: RepairEvidenceHTTP(partial: partial)).evidence(snapshot: snapshot, connection: connection, token: "fixture")
        let original = try #require(evidence.items.first { $0.kind == "job" && $0.facts["jobID"].integer == 10 })
        #expect((original.facts["confirmedSuccessfulRetryID"].integer == 11) == !partial)
        #expect(evidence.items.first { $0.facts["jobID"].integer == 12 }?.facts["confirmedSuccessfulRetryID"].integer == nil)
    }
    @Test func repairDiagnosticConsentCannotReadAnotherSelectedPipelineJob() throws {
        var snapshot = snapshot(); snapshot.selectedJobIDs = [10]
        let connection = try #require(snapshot.connection)
        let input = CIJobDiagnosticRequest(snapshotID: snapshot.taskID, projectID: 1, pipelineID: 7, jobID: 12, sha: snapshot.summary.sha!, userAuthorized: true)
        #expect(throws: (any Error).self) { try input.validate(snapshot: snapshot, connection: connection) }
    }
}
