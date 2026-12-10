//
//  MacroCatalogueWatch.swift
//  MimicMCP
//
//  Created by Василий Маслов on 03.12.2026.
import Foundation
import MCP
import MimicCore

/// Each live MCP connection observes definition changes without replacing its helper or exposing macro contents.
actor MacroCatalogueWatch {
    private var marker: String?
    private var listedWithoutMarker = false

    func run(server: Server, socketPath: String = MimicSocket.path) async {
        while !Task.isCancelled {
            if let reply = try? await MimicSocket.call(.init(method: WorkflowContract.macroCatalogueMarker), path: socketPath),
               !Task.isCancelled, record(reply.result["marker"].string) {
                try? await server.notify(ToolListChangedNotification.message())
            }
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
        }
    }

    /// A transient socket failure carries no evidence of a changed catalogue.
    func record(_ observed: String?) -> Bool {
        guard let observed else { return false }
        defer { marker = observed }
        return marker == nil ? listedWithoutMarker : marker != observed
    }

    func tools(_ tools: [Tool]) -> [Tool] {
        guard let marker else { listedWithoutMarker = true; return tools }
        return tools.map { tool in
            guard (WorkflowContract.macroReads + [WorkflowContract.startMacro]).contains(tool.name) else { return tool }
            var tool = tool
            var metadata = tool._meta ?? Metadata()
            metadata.fields["mimic/catalogueRevision"] = .string(marker)
            tool._meta = metadata
            return tool
        }
    }
}
