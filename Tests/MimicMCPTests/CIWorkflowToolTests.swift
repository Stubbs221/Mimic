//
//  CIWorkflowToolTests.swift
//  MimicMCPTests
//
//  Created by Василий Маслов on 28.10.2026.
import Foundation
import MCP
import Testing
import MimicCore
@testable import MimicMCP

struct CIWorkflowToolTests {
    @Test func sharedRulesArePublishedWithCorrectRequiredFieldsAndReadSemantics() throws {
        let tools = MimicMCPMain.tools()
        for (name, rule) in WorkflowContract.rules {
            let tool = try #require(tools.first { $0.name == name }), schema = try #require(tool.inputSchema.objectValue)
            #expect(Set(schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? []) == rule.required)
            #expect(Set(schema["properties"]?.objectValue?.keys ?? Dictionary<String, Value>().keys) == Set(rule.fields.keys))
            #expect(schema["additionalProperties"] == .bool(false))
        }
        let catalogue = try #require(tools.first { $0.name == "start_test_catalogue" })
        #expect(catalogue.inputSchema.objectValue?["properties"]?.objectValue?["parameters"]?.objectValue?["properties"]?.objectValue?["backend"]?.objectValue?["enum"] == .array([.string("cli")]))
        let run = try #require(tools.first { $0.name == "run_verified_tests" })
        #expect(run.inputSchema.objectValue?["required"]?.arrayValue?.contains(.string("enqueue")) == false)
        #expect(AgentWorkflow.schemaRevision == 7)
    }

    @Test func catalogueChangesUpdateTheStableMacroTools() async throws {
        let watch = MacroCatalogueWatch()
        let tools = MimicMCPMain.tools()
        #expect(!(await watch.record("first")))
        #expect(!(await watch.record("first")))
        #expect(!(await watch.record(nil)))
        #expect(await watch.record("second"))
        let updated = await watch.tools(tools)
        #expect(updated.map(\.name) == tools.map(\.name))
        let launch = try #require(updated.first { $0.name == WorkflowContract.startMacro })
        #expect(launch._meta?["mimic/catalogueRevision"] == .string("second"))
        #expect(launch.annotations.readOnlyHint == false && launch.annotations.openWorldHint == true)
        #expect(updated.first { $0.name == "get_state" }?._meta?["mimic/catalogueRevision"] == nil)
        #expect(!(await watch.record("second")))
    }

    @Test @MainActor func connectedMCPGetsToolListChangedWithoutReconnect() async throws {
        @MainActor final class Catalogue {
            var marker = "first"
        }
        let directory = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("mimic-mcp-" + UUID().uuidString)
        let path = directory.appendingPathComponent("mcp.sock").path
        let listener = MimicBridgeListener(path: path)
        let catalogue = Catalogue()
        try listener.start { request in .init(id: request.id, result: .object(["marker": .string(catalogue.marker)])) }
        defer { listener.stop(); try? FileManager.default.removeItem(at: directory) }
        let (clientTransport, serverTransport) = await InMemoryTransport.createConnectedPair()
        let server = Server(name: "Mimic fixture", version: "1", capabilities: .init(tools: .init(listChanged: true)))
        let client = Client(name: "Codex fixture", version: "1")
        let watcher = MacroCatalogueWatch()
        _ = await watcher.record(catalogue.marker)
        await server.withMethodHandler(ListTools.self) { _ in await .init(tools: watcher.tools(MimicMCPMain.tools())) }
        let (events, continuation) = AsyncStream<Void>.makeStream()
        defer { continuation.finish() }
        await client.onNotification(ToolListChangedNotification.self) { _ in continuation.yield(()) }
        try await server.start(transport: serverTransport)
        _ = try await client.connect(transport: clientTransport)
        let task = Task { await watcher.run(server: server, socketPath: path) }
        defer { task.cancel() }

        let initial = try await client.listTools()
        #expect(initial.tools.first { $0.name == WorkflowContract.listMacros }?._meta?["mimic/catalogueRevision"] == .string("first"))
        catalogue.marker = "second"
        let delivered = try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                var iterator = events.makeAsyncIterator()
                return await iterator.next() != nil
            }
            group.addTask {
                try await Task.sleep(for: .seconds(6))
                return false
            }
            let first = try await group.next() ?? false
            group.cancelAll()
            return first
        }
        #expect(delivered)
        let listing = try await client.listTools()
        #expect(listing.tools.first { $0.name == WorkflowContract.startMacro }?._meta?["mimic/catalogueRevision"] == .string("second"))
        await client.disconnect()
        await server.stop()
    }
    @Test func diagnosticRequiresExplicitConsentAndBuildForTestingIsCLIMutation() throws {
        let tools = MimicMCPMain.tools()
        let diagnostic = try #require(tools.first { $0.name == "get_ci_job_diagnostic" })
        #expect(diagnostic.annotations.readOnlyHint == true)
        let build = try #require(tools.first { $0.name == "build_for_testing" })
        #expect(build.annotations.readOnlyHint == false)
        #expect(build.inputSchema.objectValue?["properties"]?.objectValue?["parameters"]?.objectValue?["properties"]?.objectValue?["backend"]?.objectValue?["enum"] == .array([.string("cli")]))
        let fields: [String: BridgeValue] = ["snapshotID": .string(UUID().uuidString), "projectID": .number(272), "pipelineID": .number(2886895), "jobID": .number(18335835), "sha": .string("pinned"), "userAuthorized": .bool(true)]
        try WorkflowContract.validate(fields, method: "get_ci_job_diagnostic")
        for key in fields.keys {
            var missing = fields; missing[key] = nil
            #expect(throws: WorkflowFieldError.self) { try WorkflowContract.validate(missing, method: "get_ci_job_diagnostic") }
        }
        var denied = fields; denied["userAuthorized"] = .bool(false)
        #expect(throws: WorkflowFieldError.self) { try WorkflowContract.validate(denied, method: "get_ci_job_diagnostic") }
    }
    @Test func blockedFieldErrorsAreErrorsAndRetainStructuredRecovery() throws {
        let payload = WorkflowFieldError("busy", field: "enqueue", existingActivityID: UUID()).payload
        let result = try MimicMCPMain.toolReply(.init(id: UUID(), result: payload), name: "run_verified_tests")
        #expect(result.isError == true)
        #expect(result.structuredContent?.objectValue?["field"] == .string("enqueue"))
    }
    @Test func admissionContextRoundTripsWithoutResolvedXcodeSubstitution() {
        var record = BuildActivity(project: .init(path: "/fixture", branch: "main", commit: "one"), parameters: .init(), source: "Fixture")
        record.selectedDeveloperDirectory = "/resolved/Developer"
        let metadata = BuildBridge.metadata(record)
        #expect(metadata["context"] == metadata["admissionContext"])
        #expect(metadata["context"]["xcode"] == .string(""))
        #expect(metadata["executionContext"]["xcode"] == .string("/resolved/Developer"))
    }
    @Test func deliveryReportsMeasuredPreparationWithoutClaimingHostReceipt() throws {
        let reply = MimicBridgeReply(id: UUID(), result: .object(["verdict": .string("passed")]))
        let result = try MimicMCPMain.toolReply(reply, name: "get_build_result", requestStartedAt: .now)
        let timing = try #require(result.structuredContent?.objectValue?["mcpDelivery"]?.objectValue)
        #expect(timing["hostReceipt"] == .string("unknown"))
        #expect(timing["preparationMilliseconds"]?.doubleValue ?? -1 >= 0)
        #expect(timing["nativePayloadBytes"]?.intValue ?? 0 > 0)
    }
}
