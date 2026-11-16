//
//  RuntimeConnectionTests.swift
//  MimicCoreTests
//
//  Created by Василий Маслов on 29.10.2026.
import Foundation
import Testing
@testable import MimicCore

struct RuntimeConnectionTests {
    @Test func olderPanelCanConnectAfterSelectionWithoutChangingPublicAuthorizationFacts() {
        let discovery: BridgeValue = .object(["workspaceSelected": .bool(true), "workspaceAuthorized": .bool(false), "sessionReady": .bool(false)])
        let privateUI = SimulatorBridge.viewerConfiguration(discovery)
        #expect(privateUI["workspaceAuthorized"] == .bool(true))
        #expect(privateUI["appleAccessAuthorized"] == .bool(false))
        #expect(discovery["workspaceAuthorized"] == .bool(false))
    }
    @Test func deliverySeparatesCompatibilityFromHostCatalogueAndBuildFreshness() {
        let old = AgentWorkflow.delivery(.init(version: "1.10.0", build: "201", toolSchemaRevision: 4))
        #expect(old["compatibility"] == .string("incompatible"))
        #expect(old["nextStep"]["code"] == .string("reconnectPlugin"))
        #expect(old["nextStep"]["panelReopenRestartsMCP"] == .bool(false))
        #expect(old["nextStep"]["instructions"].string?.contains("fully quit Codex") == true)
        for build in ["201", AgentHelperIdentity.current.build] {
            let current = AgentWorkflow.delivery(.init(version: "1.10.0", build: build, toolSchemaRevision: AgentWorkflow.schemaRevision))
            #expect(current["compatibility"] == .string("compatible"))
            #expect(current["helper"]["build"] == .string(build))
            #expect(current["hostCatalogueVerified"] == .bool(false))
        }
        #expect(AgentWorkflow.delivery(nil)["compatibility"] == .string("unknown"))
    }
    @Test func genericNativeErrorsAreNotPermissionDenialsAndNeverSaveServerSecrets() async throws {
        let text = "Failed to start workspace. interactionSessionKey=private-fixture-secret"
        let generic = SimulatorConnectionDiagnostic.nativeFailure(step: .startSession, text: text)
        #expect(generic.category == .unavailable)
        let denied = SimulatorConnectionDiagnostic.nativeFailure(step: .authorize, text: "Permission denied: " + text)
        #expect(denied.category == .authorization && denied.errorCode == "requiresNativeAccess")
        let session = AppleSimulatorSession { _, _ in throw generic }
        await #expect(throws: generic) { _ = try await session.start(deviceID: UUID()) }
        #expect(await session.connectionIsLost)
        #expect(!String(decoding: try JSONEncoder().encode(generic), as: UTF8.self).contains("private-fixture-secret"))
    }
    @Test func legacySimulatorHistoryStillDecodesWithoutDiagnostics() throws {
        let record = SimulatorActivity(id: UUID(), project: .init(path: "/fixture/ivi-ios", branch: "fixture", commit: "one"), developer: "/fixture/Xcode", deviceID: UUID(), sessionID: nil, kind: .start)
        var fields = try #require(BridgeValue.encode(record).object)
        fields["connectionDiagnostic"] = nil
        let restored = try JSONDecoder().decode(SimulatorActivity.self, from: JSONEncoder().encode(BridgeValue.object(fields)))
        #expect(restored.connectionDiagnostic == nil && restored.id == record.id)
    }
}
