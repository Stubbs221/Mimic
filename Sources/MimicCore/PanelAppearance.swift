// Created by Василий Маслов on 08.10.2026.
import Foundation
import Observation

/// Presentation only: native and Codex share the selection, never their surface layouts.
public enum PanelAppearance: String, Codable, CaseIterable, Sendable {
    case tileGrid, windows95, windowsXP
    public var isRetro: Bool { self == .windows95 || self == .windowsXP }
    /// The existing Tile Grid content graph also hosts retro, retaining forms and renderers.
    public var compatibleAppearance: Self { isRetro ? .tileGrid : self }
    public var panelWidth: Double { PanelDesignTokens.shared.metrics[self == .tileGrid ? "panelWidth" : "compactPanelWidth"]! }
}

/// The same approved design values are bundled in native and in the generated Web resource.
public struct PanelDesignTokens: Decodable, Sendable {
    public let palettes: [String: [String: String]]
    public let metrics: [String: Double]
    public let retroPalettes: [String: [String: String]]
    public let typography: [String: PanelTextToken]
    public let states: [String: Double]
    public let fonts: [String: [String: String]]
    public let motion: PanelMotionTokens
    public static let shared: Self = {
        guard let url = MimicCoreResources.bundle.url(forResource: "panel-design-tokens", withExtension: "json"),
              let data = try? Data(contentsOf: url), let tokens = try? JSONDecoder().decode(Self.self, from: data) else {
            preconditionFailure("Missing bundled panel design tokens")
        }
        return tokens
    }()
}

/// Standalone stores retain UserDefaults compatibility; the app connects to its atomic shared owner.
@MainActor @Observable public final class PanelAppearanceStore {
    private var localSelection: PanelAppearance
    private var shared: CodexPanelAppearanceStore?
    private var deferredPresentation: PanelAppearance?
    public private(set) var saveFailed = false
    public var selection: PanelAppearance {
        deferredPresentation ?? shared.flatMap { PanelAppearance(rawValue: $0.value.selection.rawValue) } ?? localSelection
    }
    public var revision: Int? { shared?.value.revision }
    public var persistenceFailed: Bool { shared?.persistenceFailed ?? false }
    @ObservationIgnored private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.localSelection = defaults.string(forKey: "panelAppearance").flatMap(Self.decodePreference) ?? .tileGrid
        if defaults.string(forKey: "panelAppearance") == "legacy" { defaults.set(PanelAppearance.tileGrid.rawValue, forKey: "panelAppearance") }
    }
    private static func decodePreference(_ value: String) -> PanelAppearance? {
        value == "legacy" ? .tileGrid : PanelAppearance(rawValue: value)
    }

    /// The JSON's confirmed selection takes precedence. Connecting never writes or migrates layouts.
    public func connect(to store: CodexPanelAppearanceStore) {
        self.shared = store
        self.saveFailed = false
    }
    /// Hold only native presentation while a field editor owns marked text; shared selection is already saved.
    public func deferPresentation() { deferredPresentation = selection }
    public func resumePresentation() { deferredPresentation = nil }
    public func select(_ appearance: PanelAppearance) {
        if let shared {
            do {
                guard let choice = CodexPanelAppearance(rawValue: appearance.rawValue) else { return }
                try shared.select(choice, expectedRevision: shared.value.revision)
                saveFailed = false
            } catch { saveFailed = true }
            return
        }
        guard selection != appearance else { return }
        defaults.set(appearance.rawValue, forKey: "panelAppearance")
        localSelection = appearance
    }
}
