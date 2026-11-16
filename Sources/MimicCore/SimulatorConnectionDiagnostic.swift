//
//  SimulatorConnectionDiagnostic.swift
//  MimicCore
//
//  Created by Василий Маслов on 29.10.2026.
import Foundation

/// Connection facts contain fixed categories only: Apple's replies can include private session values.
public struct SimulatorConnectionDiagnostic: Error, Codable, Equatable, Sendable {
    public enum Step: String, Codable, Sendable { case connect, authorize, startSession, capture }
    public enum Category: String, Codable, Sendable { case unsupported, transport, authorization, invalidResponse, context, unavailable }
    public let step: Step
    public let category: Category
    public init(step: Step, category: Category) { self.step = step; self.category = category }
    public var errorCode: String {
        switch category {
        case .unsupported: "unsupported"
        case .transport: "connectionLost"
        case .authorization: "requiresNativeAccess"
        case .invalidResponse: "invalidResponse"
        case .context: "context"
        case .unavailable: "unavailable"
        }
    }
    public var metadata: BridgeValue { .object(["step": .string(step.rawValue), "category": .string(category.rawValue)]) }
    /// A generic failed native tool is not a permission denial or proof that a prompt appeared.
    public static func nativeFailure(step: Step, text: String) -> Self {
        let value = text.lowercased()
        let denied = ["permission denied", "access denied", "not authorized", "not authorised", "requires approval", "requires permission", "user denied"]
        return .init(step: step, category: denied.contains(where: value.contains) ? .authorization : value.contains("unsupported") ? .unsupported : .unavailable)
    }
    public static func wrapping(_ error: any Error, step: Step) -> Self {
        if let diagnostic = error as? Self { return diagnostic }
        let category: Category
        switch error {
        case AppleSimulatorError.unsupported: category = .unsupported
        case AppleSimulatorError.connectionLost: category = .transport
        case AppleSimulatorError.invalidResponse, AppleSimulatorError.wrongDevice, AppleSimulatorError.arguments: category = .invalidResponse
        case is BuildError: category = .context
        default: category = .unavailable
        }
        return .init(step: step, category: category)
    }
}
