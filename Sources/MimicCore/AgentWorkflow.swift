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
    public static let schemaRevision = 7
    public static let tools = ["get_agent_state", "list_activity_history", "start_test_catalogue", "get_test_catalogue", "validate_selected_tests", "run_verified_tests", "get_preparation_state", "get_activity_changes", "preview_artifact_cleanup", "cleanup_activity_artifacts", "get_build_products", "select_build_product", "run_simulator_app", "open_simulator_deeplink", "prepare_simulator_scenario", "start_simulator_check", "get_simulator_check", "finish_simulator_check", "start_simulator_recording", "stop_simulator_recording"] + WorkflowContract.tools + WorkflowContract.macroReads + [WorkflowContract.startMacro]
    public static let mutations: Set<String> = Set(["build_for_testing", "start_test_catalogue", "run_verified_tests", "cleanup_activity_artifacts", "select_build_product", "run_simulator_app", "open_simulator_deeplink", "prepare_simulator_scenario", "start_simulator_check", "finish_simulator_check", "start_simulator_recording", "stop_simulator_recording"]).union(WorkflowContract.mutations)
    public static var capabilities: BridgeValue {
        .object(["serviceToolWorkflowVersion": .number(1), "atlassianWorkflowVersion": .number(1), "buildWorkflowVersion": .number(1), "agentWorkflowVersion": .number(2), "toolSchemaRevision": .number(Double(schemaRevision)), "projectBinding": .bool(true), "buildReadiness": .bool(true), "workflowDiscovery": .bool(true), "macroRead": .bool(true), "macroLaunch": .bool(true), "macroCatalogueUpdates": .bool(true), "buildResourceRecovery": .bool(true), "buildForTesting": .bool(true), "ciJobDiagnostic": .bool(true), "ciRepair": .bool(true), "buildWait": .bool(true), "buildResults": .bool(true), "workflowCorrelation": .bool(true), "testCatalogue": .bool(true), "verifiedTestsCLI": .bool(true), "verifiedTestsXcodeMCP": .bool(false), "sourceRevision": .bool(true), "compactState": .bool(true), "preparationReceipts": .bool(true), "simulatorChecks": .bool(true), "artifactCleanup": .bool(true)])
    }

    /// Optional navigation for the common agent catalogue. A route does not grant access to its tools.
    public static let workflows: BridgeValue = {
        func route(_ id: String, _ entry: [String], _ action: [String], _ result: [String]) -> BridgeValue {
            .object(["id": .string(id), "entryTools": .array(entry.map(BridgeValue.string)),
                     "actionTools": .array(action.map(BridgeValue.string)), "resultTools": .array(result.map(BridgeValue.string))])
        }
        return .array([
            route("build", ["start_build_configuration", "get_build_configuration_state", "get_build_readiness"], ["build_project", "build_for_testing"], ["wait_build_activity", "get_build_result"]),
            route("buildResourceRecovery", ["get_build_readiness"], [WorkflowContract.restoreBuildResources], ["get_task", "get_build_readiness"]),
            route("verifiedTests", ["get_build_readiness", "get_test_catalogue"], ["start_test_catalogue", "validate_selected_tests", "run_verified_tests"], ["wait_build_activity", "get_build_result", "get_test_facts"]),
            route("simulator", ["get_simulator_configuration", "observe_simulator"], ["start_simulator_session", "perform_simulator_action", "install_simulator_app"], ["get_simulator_activity", "observe_simulator"]),
            route("ciEvidence", ["start_ci_evidence"], [], ["get_ci_evidence"]),
            route("ciRepair", ["get_ci_repair"], ["claim_ci_repair", "record_ci_repair", "publish_ci_repair"], ["get_ci_repair"]),
            route("remoteActions", ["get_action_configuration", "list_remote_branches"], ["run_remote_action"], ["get_remote_run"]),
            route("branchSwitch", ["get_branch_switch"], ["claim_branch_switch", "complete_branch_switch", "cancel_branch_switch"], ["get_branch_switch"]),
            route("jiraConfluence", ["get_work_context", "jira_search", "confluence_search"], [], ["jira_get_issue", "jira_get_comments", "confluence_get_page", "get_work_report"]),
            route("profileActions", ["get_agent_state"], ["run_local_action"], ["get_task"]),
            route("macros", [WorkflowContract.listMacros, WorkflowContract.previewMacro], [WorkflowContract.startMacro], [WorkflowContract.getMacro]),
            route("serviceActions", ["get_service_tool_configuration"], ["run_service_tool_action"], ["get_service_tool_result"]),
            route("generators", ["preview_generator", "get_generator_preview"], ["generate_files"], ["get_task"])
        ])
    }()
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
        var classes: [String: [String]]?
        var lookup: SuggestionLookup?
        var selected = Set<String>(), unknown: [String] = [], suggestions: [String: [String]] = [:]
        for id in ids {
            let parts = id.split(separator: "/", omittingEmptySubsequences: false)
            if parts.count == 2 && scope == "class" {
                if classes == nil {
                    classes = Dictionary(grouping: known) { method in
                        method.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false).dropLast().joined(separator: "/")
                    }
                }
                if let methods = classes?[id] { selected.formUnion(methods) } else { unknown.append(id) }
            } else if parts.count == 3 && known.contains(id) { selected.insert(id) }
            else {
                unknown.append(id)
                if lookup == nil { lookup = SuggestionLookup(tests: catalogue.tests, requested: ids) }
                suggestions[id] = lookup?.matches(id: id, parts: parts, tests: catalogue.tests)
            }
        }
        guard selected.count <= WorkflowContract.maximumMethods else { throw BuildError.capacity }
        return (selected.sorted(), unknown, suggestions)
    }

    private struct SuggestionLookup {
        struct Suite: Hashable {
            let target: String
            let name: String

            init(target: String, name: String) { self.target = target; self.name = name }

            init?(_ parts: [Substring]) {
                guard parts.count >= 2 else { return nil }
                self.init(target: String(parts[0]), name: String(parts[1]))
            }
        }
        var byID: [String: [Int]] = [:]
        var bySuite: [Suite: [Int]] = [:]

        init(tests: [BuildTest], requested: [String]) {
            let aliases = Set(requested.map { $0 + "()" })
            let suites = Set(requested.compactMap { Suite($0.split(separator: "/", omittingEmptySubsequences: false)) })
            for (index, test) in tests.enumerated() {
                if aliases.contains(test.id), byID[test.id, default: []].count < 10 { byID[test.id, default: []].append(index) }
                let suite = Suite(target: test.target, name: test.className)
                if suites.contains(suite), bySuite[suite, default: []].count < 10 { bySuite[suite, default: []].append(index) }
            }
        }

        /// Keep catalogue order even when an exact alias and a suite match point to the same test.
        func matches(id: String, parts: [Substring], tests: [BuildTest]) -> [String] {
            let exact = byID[id + "()"] ?? []
            let suite = Suite(parts).flatMap { bySuite[$0] } ?? []
            return Set(exact).union(suite).sorted().prefix(10).map { tests[$0].id }
        }
    }
}
