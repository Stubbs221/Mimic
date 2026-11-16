//
//  XcodeRunDiagnostic.swift
//  MimicCore
//
//  Created by Василий Маслов on 29.10.2026.
import Foundation

/// Facts from this Run request, never from Xcode's unrelated latest-build log.
public struct XcodeRunDiagnostic: Codable, Equatable, Sendable {
    public enum Category: String, Codable, Sendable { case build, launch, debugger, connection, context }
    public let category: Category
    public let step: String
    public let message: String
    public init(category: Category, step: String, message: String) {
        self.category = category
        self.step = String(DiagnosticText.clean(step).prefix(120))
        self.message = String(DiagnosticText.clean(message).replacingOccurrences(of: "\n", with: " ").prefix(480))
    }
}

/// A queue check is observation, not proof of the historical Run outcome.
public struct XcodeRecoveryObservation: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case idle, busy, unavailable }
    public let state: State
    public let message: String
    public let checkedAt: Date
    public init(_ state: State, message: String = "", checkedAt: Date = Date()) {
        self.state = state
        self.message = String(DiagnosticText.clean(message).replacingOccurrences(of: "\n", with: " ").prefix(480))
        self.checkedAt = checkedAt
    }
}
