//
//  CIJobDiagnostic.swift
//  MimicCore
//
//  Created by Василий Маслов on 29.10.2026.
import Foundation

/// A caller must explicitly authorize one pinned job; this never broadens CI evidence to raw logs.
public struct CIJobDiagnosticRequest: Sendable {
    public let snapshotID: UUID
    public let projectID: Int
    public let pipelineID: Int
    public let jobID: Int
    public let sha: String
    public let userAuthorized: Bool
    public init(snapshotID: UUID, projectID: Int, pipelineID: Int, jobID: Int, sha: String, userAuthorized: Bool) {
        self.snapshotID = snapshotID; self.projectID = projectID; self.pipelineID = pipelineID; self.jobID = jobID; self.sha = sha; self.userAuthorized = userAuthorized
    }
    public func validate(snapshot: CIAnalysisSnapshot, connection: GitLabConnection) throws {
        if snapshot.requestMode == .repairAndPush, snapshot.selectedJobIDs?.contains(jobID) != true { throw BuildError.context }
        guard userAuthorized else { throw WorkflowFieldError("explicitAuthorizationRequired", field: "userAuthorized") }
        guard snapshotID == snapshot.taskID, snapshot.connection == connection, projectID == connection.projectID,
              pipelineID == snapshot.summary.pipelineID, sha == snapshot.summary.sha, !sha.isEmpty, jobID > 0 else { throw BuildError.context }
    }
}

/// Returned text is transient, sanitized, line-addressed and bounded independently of the trace scan.
public struct CIJobDiagnostic: Encodable, Sendable {
    public let snapshotID: UUID
    public let projectID: Int
    public let pipelineID: Int
    public let jobID: Int
    public let sha: String
    public let source: String
    public let checkedAt: Date
    public var status = "unavailable"
    public var reason: String?
    public var lines: [Line] = []
    public var truncated = false
    public var scanComplete = false
    public let maximumScanBytes = 2 * 1024 * 1024
    public let maximumOutputBytes = 16 * 1024
    public struct Line: Encodable, Sendable {
        public let number: Int
        public let text: String
    }
}

public protocol CIJobDiagnosticService: Sendable {
    func diagnostic(_ request: CIJobDiagnosticRequest, snapshot: CIAnalysisSnapshot, connection: GitLabConnection, token: String) async throws -> CIJobDiagnostic
}

extension GitLabClient: CIJobDiagnosticService {
    public func diagnostic(_ input: CIJobDiagnosticRequest, snapshot: CIAnalysisSnapshot, connection: GitLabConnection, token: String) async throws -> CIJobDiagnostic {
        try input.validate(snapshot: snapshot, connection: connection)
        let path = "projects/\(input.projectID)/jobs/\(input.jobID)"
        var result = CIJobDiagnostic(snapshotID: input.snapshotID, projectID: input.projectID, pipelineID: input.pipelineID, jobID: input.jobID, sha: input.sha, source: connection.baseURL.absoluteString + "/api/v4/" + path + "/trace", checkedAt: Date())
        do {
            // Fetch only this job. A newer pipeline or a similarly named job cannot substitute its identity.
            let metadata = try await request(baseURL: connection.baseURL, credentialID: connection.id, path: path, token: token, maximumBytes: 128 * 1024)
            guard !metadata.moreData, metadata.data.count <= 128 * 1024,
                  let job = try JSONSerialization.jsonObject(with: metadata.data) as? [String: Any],
                  let pipeline = job["pipeline"] as? [String: Any], let commit = job["commit"] as? [String: Any],
                  job["id"] as? Int == input.jobID, pipeline["id"] as? Int == input.pipelineID,
                  pipeline["project_id"] as? Int == input.projectID, pipeline["sha"] as? String == input.sha,
                  commit["id"] as? String == input.sha else { result.reason = "jobIdentityMismatch"; return result }
            let trace = try await request(baseURL: connection.baseURL, credentialID: connection.id, path: path + "/trace", token: token, maximumBytes: result.maximumScanBytes)
            guard trace.data.count <= result.maximumScanBytes else { throw CIError.boundedRetrievalUnavailable }
            result.scanComplete = !trace.moreData; result.truncated = trace.moreData
            // Drop an incomplete final line before sanitation so a cut credential cannot escape filtering.
            var bytes = trace.data
            if trace.moreData {
                if let newline = bytes.lastIndex(of: 10) { bytes = bytes.prefix(through: newline) }
                else { result.reason = "boundedDiagnosticNotFound"; return result }
            }
            // Clean the complete bounded block first, including multiline keys, while preserving original line numbers.
            let text = String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "")
            let original = text.components(separatedBy: "\n")
            let cleaned = DiagnosticText.clean(text.replacingOccurrences(of: token, with: "[REDACTED]"), preservingLineNumbers: true)
            // Fail closed if sanitation cannot preserve the source addresses.
            let safeLines = cleaned.components(separatedBy: "\n")
            guard safeLines.count == original.count else { result.reason = "lineMappingUnavailable"; return result }
            let pattern = #"(?i)(\berror:|\bfatal error\b|undefined symbols|linker command failed|\*{2,}\s*(?:TEST|BUILD)(?: BUILD)? FAILED|cannot be built dynamically)"#
            let testFailure = #"(?i)(Test Case ['"].*['"] failed\b|\.(?:swift|m|mm):\d+(?::\d+)?:\s*error:.*failed -|✘ Test .* (?:failed after|recorded an issue))"#
            // Once a test fails, framework startup output is less useful than the assertion or test name.
            let failedTest = safeLines.firstIndex { $0.range(of: testFailure, options: .regularExpression) != nil }
            let match = failedTest ?? safeLines.firstIndex { line in
                guard let error = line.range(of: pattern, options: .regularExpression) else { return false }
                // A tool can describe a recoverable error inside a warning, e.g. SwiftPM cache fallback.
                return line[..<error.lowerBound].range(of: #"(?i)\bwarning:"#, options: .regularExpression) == nil
            }
            guard let match else { result.reason = "boundedDiagnosticNotFound"; return result }
            let lower = max(0, match - 8), upper = min(safeLines.count, match + 17)
            var count = 0
            for index in lower..<upper {
                let line = safeLines[index]
                guard count + line.utf8.count <= result.maximumOutputBytes else { result.truncated = true; break }
                result.lines.append(.init(number: index + 1, text: line)); count += line.utf8.count
            }
            guard result.lines.contains(where: { $0.number == match + 1 }) else { result.lines = []; result.reason = "diagnosticLineTooLarge"; return result }
            result.status = "ready"
            result.truncated = result.truncated || lower > 0 || upper < safeLines.count
            return result
        } catch {
            if error is CancellationError { throw error }
            switch error {
            case CIError.boundedRetrievalUnavailable: result.reason = "boundedRetrievalUnavailable"
            case CIError.forbidden: result.reason = "forbidden"
            case CIError.authentication, CIError.credential: result.reason = "authentication"
            case CIError.notFound: result.reason = "notFound"
            case CIError.rateLimited: result.reason = "rateLimited"
            default: result.reason = "diagnosticUnavailable"
            }
            return result
        }
    }
}
