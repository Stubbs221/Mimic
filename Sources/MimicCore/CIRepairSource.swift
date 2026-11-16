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
        guard let pipeline = snapshot.summary.pipelineID else { throw CIRepairError.sourceBranchUnavailable }
        func object(_ path: String) async throws -> [String: Any] {
            let response = try await request(baseURL: connection.baseURL, credentialID: connection.id, path: path, token: token, maximumBytes: 256 * 1024)
            guard !response.moreData, let value = try JSONSerialization.jsonObject(with: response.data) as? [String: Any] else { throw CIError.invalidResponse }; return value
        }
        let response = try await request(baseURL: connection.baseURL, credentialID: connection.id, path: "projects/\(connection.projectID)/pipelines/\(pipeline)/merge_requests", token: token, maximumBytes: 256 * 1024)
        guard !response.moreData, response.nextPage == nil || response.nextPage == "", let requests = try JSONSerialization.jsonObject(with: response.data) as? [[String: Any]], requests.count == 1,
              let iid = requests.first?["iid"] as? Int else { throw CIRepairError.sourceBranchUnavailable }
        let mr = try await object("projects/\(connection.projectID)/merge_requests/\(iid)")
        guard mr["state"] as? String == "opened", let project = mr["source_project_id"] as? Int,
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
}
