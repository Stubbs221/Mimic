//
//  SimulatorViewerPreferencesTests.swift
//  MimicCoreTests
//
//  Created by Василий Маслов on 29.10.2026.
import Foundation
import Testing
@testable import MimicCore

struct SimulatorViewerPreferencesTests {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("MimicViewer-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func workspace(_ root: URL, _ name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    @Test func selectionSurvivesRestartAndIsIsolatedByCheckoutAndXcode() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let a = try workspace(root, "A"), b = try workspace(root, "B")
        let wa = try workspace(a, "A.xcworkspace"), wb = try workspace(b, "B.xcworkspace")
        let pa = ProjectContext(path: a.path), pb = ProjectContext(path: b.path), device = UUID()
        let store = SimulatorViewerPreferences(directory: root)
        try store.save(project: pa, developer: "xcode", workspace: wa, deviceID: device)
        try store.save(project: pb, developer: "xcode", workspace: wb)
        let restarted = SimulatorViewerPreferences(directory: root)
        #expect(restarted.resolution(project: pa, developer: "xcode").deviceID == device)
        #expect(restarted.resolution(project: pb, developer: "xcode").deviceID == nil)
        #expect(restarted.resolution(project: pa, developer: "other").source == "discovered")
        let json = try String(contentsOf: root.appendingPathComponent("SimulatorViewers.json"), encoding: .utf8)
        #expect(json.contains("A.xcworkspace") && !json.contains(a.path))
        try FileManager.default.removeItem(at: wa)
        #expect(restarted.resolution(project: pa, developer: "xcode").issue == "workspaceMissing")
    }
    @Test func explicitChoiceWinsAndDiscoveryDoesNotDescendIntoProjects() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let first = try workspace(root, "First.xcworkspace"), second = try workspace(root, "Second.xcworkspace")
        let target = ProjectContext(path: root.path, appleTarget: AppleTarget(path: "Second.xcworkspace"))
        let store = SimulatorViewerPreferences(directory: root.appendingPathComponent("settings"))
        #expect(store.resolution(project: target, developer: "x").workspace?.path == second.resolvingSymlinksInPath().path)
        #expect(store.resolution(project: ProjectContext(path: root.path), developer: "x").issue == "workspaceAmbiguous")
        try store.save(project: target, developer: "x", workspace: first)
        #expect(store.resolution(project: target, developer: "x").workspace?.path == first.resolvingSymlinksInPath().path)
        try FileManager.default.removeItem(at: first); try FileManager.default.removeItem(at: second)
        let project = try workspace(root, "Only.xcodeproj")
        _ = try workspace(project, "project.xcworkspace")
        #expect(store.resolution(project: ProjectContext(path: root.path), developer: "new").workspace?.path == project.resolvingSymlinksInPath().path)
        #expect(store.resolution(project: nil, developer: "x").workspace == nil)
    }
    @Test func legacyMigrationPreservesOriginalAndRejectsAnotherCheckout() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let a = try workspace(root, "A"), b = try workspace(root, "B"), wa = try workspace(a, "A.xcworkspace")
        let legacy = try JSONEncoder().encode(["x": wa.path]); try legacy.write(to: root.appendingPathComponent("SimulatorAccess.json"))
        let store = SimulatorViewerPreferences(directory: root), pa = ProjectContext(path: a.path)
        #expect(store.resolution(project: pa, developer: "x").source == "legacy")
        #expect(store.resolution(project: ProjectContext(path: b.path), developer: "x").workspace == nil)
        try store.save(project: pa, developer: "x", workspace: wa, deviceID: UUID())
        #expect(store.resolution(project: pa, developer: "x").source == "saved")
        #expect(try Data(contentsOf: root.appendingPathComponent("SimulatorAccess.json")) == legacy)
    }
    @Test func corruptPreferencesRequireExplicitRepairAndKeepOriginalBytes() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("SimulatorViewers.json"), original = Data("corrupt".utf8)
        try original.write(to: file)
        let store = SimulatorViewerPreferences(directory: root), project = ProjectContext(path: root.path)
        #expect(store.resolution(project: project, developer: "x").issue == "preferencesCorrupt")
        #expect(try Data(contentsOf: file) == original)
        let chosen = try workspace(root, "Chosen.xcworkspace")
        try store.save(project: project, developer: "x", workspace: chosen)
        let backup = try #require(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix("SimulatorViewers.corrupt-") })
        #expect(try Data(contentsOf: backup) == original)
        #expect(store.resolution(project: project, developer: "x").workspace?.path == chosen.resolvingSymlinksInPath().path)
    }
    @Test func writeFailureDoesNotClaimPersistence() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("not-a-directory"); try Data().write(to: file)
        let store = SimulatorViewerPreferences(directory: file)
        #expect(throws: (any Error).self) { try store.save(project: nil, developer: "x", deviceID: UUID()) }
    }
    @Test func helperFreshnessDoesNotConfuseSchemaCompatibilityWithBuildIdentity() {
        let native = AgentHelperIdentity(version: "1", build: "2", toolSchemaRevision: 6)
        var helper = native; helper.identitySource = "mappedExecutable"; helper.executableDigest = "same"
        #expect(AgentWorkflow.helperFreshness(helper, native: native, expectedDigest: "same") == "current")
        #expect(AgentWorkflow.helperFreshness(helper, native: native, expectedDigest: "other") == "outdated")
        #expect(AgentWorkflow.helperFreshness(AgentHelperIdentity(version: "1", build: "1", toolSchemaRevision: 6), native: native, expectedDigest: nil) == "outdated")
        helper.panelResourceDigest = "old-panel"
        #expect(AgentWorkflow.helperFreshness(helper, native: native, expectedDigest: "same", expectedPanelDigest: "new-panel") == "outdated")
        helper.identitySource = nil
        #expect(AgentWorkflow.helperFreshness(helper, native: native, expectedDigest: "same") == "unknown")
        #expect(AgentWorkflow.helperFreshness(nil, native: native, expectedDigest: "same") == "unknown")
        #expect(AgentWorkflow.delivery(AgentHelperIdentity(version: "1", build: "2", toolSchemaRevision: 0))["compatibility"] == .string("incompatible"))
    }
}
