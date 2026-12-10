//
//  BuildAdmissionPayload.swift
//  Mimic
//
//  Created by Василий Маслов on 28.10.2026.
import Foundation
import MimicCore

/// Source evidence is either best effort, required at admission, or pinned by a prior selection.
enum BuildAdmissionSource: Equatable, Sendable {
    case optional
    case required
    case matching(SourceRevision)

    func accepts(_ revision: SourceRevision?) -> Bool {
        switch self {
        case .optional: return true
        case .required: return revision != nil
        case let .matching(expected): return revision == expected
        }
    }
}

/// Identity reserved synchronously before admission suspends; source labels are presentation only.
struct BuildAdmissionPayload: Equatable, Sendable {
    let project: ProjectContext
    let parameters: BuildParameters
    let owner: String?
    let workflowID: String?
    let selectionID: UUID?
    let sourceRequirement: BuildAdmissionSource
    let expectedCases: [String: [String]]?
    let cleanupArtifacts: [ManagedArtifact]?
    let cleanupActivityID: UUID?
    let cleanupPreviewID: UUID?
    let simulatorConfirmed: Bool
    let enqueue: Bool
    let preserveProducts: Bool
}
