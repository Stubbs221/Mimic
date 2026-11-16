// Created by Василий Маслов on 06.10.2026.
import Foundation

/// Per-chat navigation and ordinary form drafts. Secrets and terminal input never belong in this value.
public struct PanelWorkspace: Codable, Equatable, Sendable {
    /// A successfully opened viewer may be recreated when the chat's panel is mounted again.
    public struct SimulatorView: Codable, Equatable, Sendable {
        public var deviceID: UUID?
        public var compact: Bool
    }
    public var checkout: String?
    /// Last directory reported by OpenCode, separate from explicit workflow bindings.
    public var openCodeDirectory: String?
    public var expanded: PanelBlockKind?
    public var simulatorView: SimulatorView?
    public var selection: String?
    public var toolSelection: ProjectTool?
    public var toolGenerator: GeneratorKind?
    public var drafts: [String: [String: String]]
    public init(checkout: String? = nil, expanded: PanelBlockKind? = nil, selection: String? = nil, drafts: [String: [String: String]] = [:], toolSelection: ProjectTool? = nil, toolGenerator: GeneratorKind? = nil) {
        self.toolSelection = toolSelection; self.toolGenerator = toolGenerator
        self.checkout = checkout; self.expanded = expanded; self.selection = selection; self.drafts = drafts
    }
    public func validate() throws {
        guard drafts.count <= 50, selection?.utf8.count ?? 0 <= 100,
              drafts.allSatisfy({ $0.key.utf8.count <= 100 && $0.value.count <= 50 && $0.value.allSatisfy({ $0.key.utf8.count <= 100 && $0.value.utf8.count <= 16384 }) }) else { throw PanelLayoutError.invalid }
    }
}

/// Thread IDs come from host call metadata, not action arguments. Bindings never change desktop selection.
@MainActor public final class PanelWorkspaceStore {
    private let defaults: UserDefaults
    private var workspaces: [String: PanelWorkspace]
    public init(defaults: UserDefaults = .standard, compatibility: ProfileCompatibility? = nil) {
        self.defaults = defaults
        workspaces = defaults.data(forKey: "panelWorkspaces").flatMap { try? ProfileCompatibility.decoder(compatibility).decode([String: PanelWorkspace].self, from: $0) } ?? [:]
    }
    public func load(_ threadID: String) -> PanelWorkspace {
        var workspace = workspaces[threadID] ?? PanelWorkspace()
        if workspace.expanded?.isLegacyCleanup == true || workspace.expanded?.supportsExpansion == false { workspace.expanded = nil }
        return workspace
    }
    /// A unique saved binding can open a related chat; it does not establish that the chat is idle or owns the tree.
    public func relatedThread(checkout: String) -> String? {
        let path = URL(fileURLWithPath: checkout).resolvingSymlinksInPath().standardizedFileURL.path
        let matches = workspaces.filter { entry in
            guard !entry.key.hasPrefix("mcp-session:"), let saved = entry.value.checkout else { return false }
            return URL(fileURLWithPath: saved).resolvingSymlinksInPath().standardizedFileURL.path == path
        }.map(\.key)
        return matches.count == 1 ? matches.first : nil
    }
    public func save(_ workspace: PanelWorkspace, for threadID: String) throws {
        guard !threadID.isEmpty, threadID.utf8.count <= 256, workspaces.count < 10000 || workspaces[threadID] != nil else { throw PanelLayoutError.invalid }
        try workspace.validate()
        var workspace = workspace
        if workspace.expanded?.isLegacyCleanup == true || workspace.expanded?.supportsExpansion == false { workspace.expanded = nil }
        var next = workspaces; next[threadID] = workspace
        let data = try JSONEncoder().encode(next)
        defaults.set(data, forKey: "panelWorkspaces"); workspaces = next
    }
}
