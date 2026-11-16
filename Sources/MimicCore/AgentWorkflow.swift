//
//  AgentWorkflow.swift
//  MimicCore
//
//  Created by Василий Маслов on 09.10.2026.
import Foundation

/// Product and tool revisions are separate from the socket/MCP protocol versions.
public struct AgentHelperIdentity: Codable, Equatable, Sendable {
    public let version: String
    public let build: String
    public let toolSchemaRevision: Int
    public var executableDigest: String?
    public var identitySource: String?
    public var executableOrigin: String?
    public var panelResourceDigest: String?
    /// Process-local provenance; the path is never encoded into MCP metadata.
    public static var mappedExecutableURL: URL? { ExecutableProvenance.mappedURL }
    public static let current: Self = {
        var value = Self(version: MimicVersion.version, build: MimicVersion.build, toolSchemaRevision: AgentWorkflow.schemaRevision)
        let mapped = ExecutableProvenance.mappedURL
        if let mapped {
            let contents = mapped.deletingLastPathComponent().deletingLastPathComponent()
            let plist = contents.appendingPathComponent("Resources/Mimic_MimicCore.bundle/Version.plist")
            if let data = try? Data(contentsOf: plist), let values = try? PropertyListDecoder().decode([String: String].self, from: data), let version = values["version"], let build = values["build"] {
                value = Self(version: version, build: build, toolSchemaRevision: AgentWorkflow.schemaRevision)
            }
        }
        value.executableDigest = ExecutableProvenance.digest(mapped)
        value.panelResourceDigest = mapped.flatMap { ExecutableProvenance.digest($0.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Mimic_MimicMCP.bundle/panel.html")) }
        value.identitySource = mapped == nil ? nil : "mappedExecutable"
        value.executableOrigin = mapped.map { $0.path.contains("/Mimic.backup.") ? "backup" : $0.path.hasPrefix("/Applications/Mimic.app/") ? "installed" : "development" }

        return value
    }()
    public init(version: String, build: String, toolSchemaRevision: Int) { self.version = version; self.build = build; self.toolSchemaRevision = toolSchemaRevision }
}

public enum AgentWorkflow {
    public static let schemaRevision = 6
    public static let tools = ["get_agent_state", "list_activity_history", "start_test_catalogue", "get_test_catalogue", "validate_selected_tests", "run_verified_tests", "get_preparation_state", "get_activity_changes", "preview_artifact_cleanup", "cleanup_activity_artifacts", "get_build_products", "select_build_product", "run_simulator_app", "open_simulator_deeplink", "prepare_simulator_scenario", "start_simulator_check", "get_simulator_check", "finish_simulator_check", "start_simulator_recording", "stop_simulator_recording"] + WorkflowContract.tools
    public static let mutations: Set<String> = Set(["build_for_testing", "start_test_catalogue", "run_verified_tests", "cleanup_activity_artifacts", "select_build_product", "run_simulator_app", "open_simulator_deeplink", "prepare_simulator_scenario", "start_simulator_check", "finish_simulator_check", "start_simulator_recording", "stop_simulator_recording"]).union(WorkflowContract.mutations)
    public static var capabilities: BridgeValue {
        .object(["serviceToolWorkflowVersion": .number(1), "atlassianWorkflowVersion": .number(1), "buildWorkflowVersion": .number(1), "agentWorkflowVersion": .number(2), "toolSchemaRevision": .number(Double(schemaRevision)), "projectBinding": .bool(true), "buildReadiness": .bool(true), "buildForTesting": .bool(true), "ciJobDiagnostic": .bool(true), "ciRepair": .bool(true), "buildWait": .bool(true), "buildResults": .bool(true), "workflowCorrelation": .bool(true), "testCatalogue": .bool(true), "verifiedTestsCLI": .bool(true), "verifiedTestsXcodeMCP": .bool(false), "sourceRevision": .bool(true), "compactState": .bool(true), "preparationReceipts": .bool(true), "simulatorChecks": .bool(true), "artifactCleanup": .bool(true)])
    }
    /// Compare helper-to-helper digests; the native executable necessarily has another digest.
    public static func helperFreshness(_ helper: AgentHelperIdentity?, native: AgentHelperIdentity, expectedDigest: String?, expectedPanelDigest: String? = nil) -> String {
        guard let helper else { return "unknown" }
        if helper.version != native.version || helper.build != native.build { return "outdated" }
        guard let actual = helper.executableDigest, let expectedDigest else { return "unknown" }
        if actual != expectedDigest { return "outdated" }
        if let expectedPanelDigest, let panel = helper.panelResourceDigest, panel != expectedPanelDigest { return "outdated" }
        guard helper.identitySource == "mappedExecutable", expectedPanelDigest == nil || helper.panelResourceDigest != nil else { return "unknown" }
        return "current"
    }
    private static let expectedHelperDigest: String? = {
        guard let executable = Bundle.main.executableURL, executable.lastPathComponent == "Mimic" else { return nil }
        return ExecutableProvenance.digest(executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Helpers/MimicMCP"))
    }()
    public static func delivery(_ helper: AgentHelperIdentity?) -> BridgeValue {
        let native = AgentHelperIdentity.current
        let compatible = helper?.toolSchemaRevision == schemaRevision
        let freshness = helperFreshness(helper, native: native, expectedDigest: expectedHelperDigest, expectedPanelDigest: native.panelResourceDigest)
        let reconnect = !compatible || freshness == "outdated"
        return .object(["native": (try? .encode(native)) ?? .null, "helper": (try? .encode(helper)) ?? .null,
                        "expectedHelperDigest": expectedHelperDigest.map(BridgeValue.string) ?? .null,
                        "helperFreshness": .string(freshness), "requiredToolSchemaRevision": .number(Double(schemaRevision)),
                        "compatibility": .string(helper == nil ? "unknown" : compatible ? "compatible" : "incompatible"),
                        "hostCatalogueVerified": .bool(false), "nextStep": reconnect ? .object([
                            "code": .string("reconnectPlugin"), "target": .string("Mimic"), "panelReopenRestartsMCP": .bool(false),
                            "instructions": .string("Reconnect the Mimic plugin in Codex settings. If reconnect is unavailable, fully quit Codex and open it again. Reopening the panel only reloads HTML; it does not restart MCP. Then read get_agent_state to compare native/helper versions, builds and toolSchemaRevision, and inspect the host tools/list names and input schemas separately. Matching revisions do not verify the host catalogue.")]) : .null])
    }
}

/// A native validation handle owns the exact expanded selection and code identity.
public struct VerifiedTestSelection: Codable, Sendable {
    public let id: UUID
    public let catalogueID: UUID
    public let project: ProjectContext
    public var parameters: BuildParameters
    public let developer: String
    public let profileRevision: String?
    public let revision: SourceRevision
    public let owner: String?
    public var expectedCases: [String: [String]]
    public var createdAt: Date?
    public var state: String?
    public var pageReceipts: [String: String]?
    public var digest: String?
    public var expired: Bool { createdAt.map { Date().timeIntervalSince($0) >= 24 * 60 * 60 } ?? true }
    public init(id: UUID = UUID(), catalogueID: UUID, project: ProjectContext, parameters: BuildParameters, developer: String, profileRevision: String?, revision: SourceRevision, owner: String?, expectedCases: [String: [String]] = [:]) {
        self.createdAt = Date(); self.state = "finalized"
        self.digest = SourceRevisionReader.hash((try? JSONEncoder().encode(parameters.testIdentifiers.sorted())) ?? Data())
        self.id = id; self.catalogueID = catalogueID; self.project = project; self.parameters = parameters; self.developer = developer; self.profileRevision = profileRevision; self.revision = revision; self.owner = owner; self.expectedCases = expectedCases
    }
    public static func expand(_ ids: [String], scope: String, catalogue: BuildTestCatalogue) throws -> (selected: [String], unknown: [String], suggestions: [String: [String]]) {
        guard ["method", "class"].contains(scope), !ids.isEmpty, ids.count <= 100 else { throw BuildError.arguments }
        let known = Set(catalogue.tests.map(\.id))
        var selected = Set<String>(), unknown: [String] = [], suggestions: [String: [String]] = [:]
        for id in ids {
            let parts = id.split(separator: "/", omittingEmptySubsequences: false)
            if parts.count == 2 && scope == "class" {
                let leaves = known.filter { $0.hasPrefix(id + "/") }
                if leaves.isEmpty { unknown.append(id) } else { selected.formUnion(leaves) }
            } else if parts.count == 3 && known.contains(id) { selected.insert(id) }
            else {
                unknown.append(id)
                suggestions[id] = catalogue.tests.filter { test in
                    test.id == id + "()" || parts.count >= 2 && test.target == String(parts[0]) && test.className == String(parts[1])
                }.prefix(10).map(\.id)
            }
        }
        guard selected.count <= WorkflowContract.maximumMethods else { throw BuildError.capacity }
        return (selected.sorted(), unknown, suggestions)
    }
}
