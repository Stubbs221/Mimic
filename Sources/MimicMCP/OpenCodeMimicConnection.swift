//
//  OpenCodeMimicConnection.swift
//  MimicMCP
//
//  Created by Василий Маслов on 15.11.2026.
import CryptoKit
import Foundation
import MCP
import MimicCore

/// OpenCode uses separate stdio clients for tool execution and its isolated desktop panel.
enum OpenCodeMimicConnection: String {
    case agent = "--opencode-agent"
    case panel = "--opencode-panel"

    var serverName: String { "mimic-" + String(self.rawValue.dropFirst(2)) }

    static let appTools = Set(PanelBridge.appTools + SimulatorBridge.appTools + BranchSwitchBridge.appTools + ["open_panel"])

    func permits(_ name: String) -> Bool {
        MimicMCPMain.names.contains(name) && (self == .panel || !Self.appTools.contains(name))
    }

    /// Both clients derive the same owner from the local OpenCode sidecar's session ID.
    /// Host metadata is added by the plugin and never appears in a model tool schema.
    func context(_ metadata: Metadata?) -> (thread: String, directory: String)? {
        guard let session = metadata?["mimic/openCodeSession"]?.stringValue,
              !session.isEmpty, session.utf8.count <= 128,
              session.utf8.allSatisfy({ byte in (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45 || byte == 95 }),
              let directory = metadata?["mimic/openCodeDirectory"]?.stringValue,
              directory.hasPrefix("/"), directory.utf8.count <= 4096, !directory.contains("\0") else { return nil }
        let digest = SHA256.hash(data: Data(session.utf8)).map { String(format: "%02x", $0) }.joined()
        return (OpenCodeMimic.threadPrefix + digest, directory)
    }
}
