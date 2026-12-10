//
//  CIRepairSource.swift
//  MimicCore
//
//  Created by Василий Маслов on 29.10.2026.
import Foundation

public protocol CIRepairSourceService: Sendable {
    func repairSource(snapshot: CIAnalysisSnapshot, connection: GitLabConnection, token: String) async throws -> CISourceBranch
}

extension GitLabClient: CIRepairSourceService {
    /// Use the pipeline/MR relationship, not a synthetic pipeline ref or the desktop's current branch.
    public func repairSource(snapshot: CIAnalysisSnapshot, connection: GitLabConnection, token: String) async throws -> CISourceBranch {
        let ref = snapshot.summary.branch.split(separator: "/", omittingEmptySubsequences: false)
        guard let pipeline = snapshot.summary.pipelineID, let pipelineSHA = snapshot.summary.sha, !pipelineSHA.isEmpty,
              ref.count == 4, ref[0] == "refs", ref[1] == "merge-requests",
              let iid = Int(ref[2]), iid > 0, String(iid) == ref[2],
              ref[3] == "head" || ref[3] == "merge" else { throw CIRepairError.sourceBranchUnavailable }
        let mergeRequestPath = "projects/\(connection.projectID)/merge_requests/\(iid)"
        try await confirmPipeline(pipeline, sha: pipelineSHA, mergeRequestPath: mergeRequestPath, connection: connection, token: token)

        func object(_ path: String) async throws -> [String: Any] {
            let response = try await request(baseURL: connection.baseURL, credentialID: connection.id, path: path, token: token, maximumBytes: 256 * 1024)
            guard !response.moreData, let value = try JSONSerialization.jsonObject(with: response.data) as? [String: Any] else { throw CIError.invalidResponse }; return value
        }
        let mr = try await object(mergeRequestPath)
        guard mr["iid"] as? Int == iid, mr["target_project_id"] as? Int == connection.projectID,
              mr["state"] as? String == "opened", let project = mr["source_project_id"] as? Int, project > 0,
              let branch = mr["source_branch"] as? String, let sha = mr["sha"] as? String, !sha.isEmpty else { throw CIRepairError.sourceBranchUnavailable }
        let repository = try await object("projects/\(project)")
        guard let remote = repository["ssh_url_to_repo"] as? String ?? repository["http_url_to_repo"] as? String,
              !remote.isEmpty, !remote.hasPrefix("-"), !remote.contains("\n") else { throw CIRepairError.sourceBranchUnavailable }
        let expectedHost = connection.baseURL.host?.lowercased()
        if let url = URLComponents(string: remote), ["ssh", "https"].contains(url.scheme ?? "") {
            guard url.host?.lowercased() == expectedHost, url.password == nil else { throw CIRepairError.context }
        } else {
            guard let host = expectedHost, remote.hasPrefix("git@" + host + ":"), !remote.contains(" ") else { throw CIRepairError.context }
        }
        return .init(projectID: project, branch: branch, headSHA: sha, repositoryURL: remote, mergeRequestURL: mr["web_url"] as? String)
    }

    /// The ref supplies a candidate IID. Only the GitLab MR pipeline list proves the relationship.
    private func confirmPipeline(_ id: Int, sha: String, mergeRequestPath: String, connection: GitLabConnection, token: String) async throws {
        struct PipelineIdentity: Decodable {
            let id: Int
            let sha: String
        }

        var page = "1"
        var visited = Set<String>()
        while visited.count < 20, let number = Int(page), number > 0, visited.insert(page).inserted {
            let response = try await request(
                baseURL: connection.baseURL, credentialID: connection.id, path: mergeRequestPath + "/pipelines",
                query: [URLQueryItem(name: "per_page", value: "100"), URLQueryItem(name: "page", value: page)],
                token: token, maximumBytes: 256 * 1024
            )
            guard !response.moreData else { throw CIError.invalidResponse }
            let pipelines = try decode([PipelineIdentity].self, data: response.data)
            if let pipeline = pipelines.first(where: { $0.id == id }) {
                guard pipeline.sha == sha else { throw CIRepairError.sourceBranchUnavailable }
                return
            }
            guard let next = response.nextPage, !next.isEmpty else { break }
            page = next
        }
        throw CIRepairError.sourceBranchUnavailable
    }
}
