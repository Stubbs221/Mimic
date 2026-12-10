//
//  MacroLauncher.swift
//  MimicCore
//
//  Created by Василий Маслов on 15.11.2026.
import CryptoKit
import Foundation

/// Appearance belongs to a published macro revision. Palette IDs are mapped to each panel theme.
public struct MacroLauncherAppearance: Codable, Equatable, Sendable {
    public enum Tone: String, CaseIterable, Codable, Sendable {
        case lavender, teal, amber, blue, rose, olive, peach, green, indigo, pink

        /// The launcher prototype uses the same selected Figma palette in native and web.
        public var previewRGB: Int {
            switch self {
            case .lavender: 0xd9c7ff
            case .teal: 0xbde6df
            case .amber: 0xfad29f
            case .blue: 0xc5ddff
            case .rose: 0xf2c5dd
            case .olive: 0xdbe7af
            case .peach: 0xf8dcbf
            case .green: 0xc9e6c5
            case .indigo: 0xcbd1f7
            case .pink: 0xf5dce3
            }
        }
    }

    public static let standard = Self(validatedEmoji: "⚡", tone: .lavender)
    public let emoji: String
    public let tone: Tone

    public init(emoji: String, tone: Tone) throws {
        guard Self.accepts(emoji) else { throw MacroLauncherError.invalidEmoji }
        self.init(validatedEmoji: emoji, tone: tone)
    }

    private init(validatedEmoji: String, tone: Tone) {
        emoji = validatedEmoji
        self.tone = tone
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let candidate = try container.decodeIfPresent(String.self, forKey: .emoji)
        let rawTone = try container.decodeIfPresent(String.self, forKey: .tone)
        self.init(
            validatedEmoji: candidate.flatMap { Self.accepts($0) ? $0 : nil } ?? Self.standard.emoji,
            tone: rawTone.flatMap(Tone.init(rawValue:)) ?? Self.standard.tone
        )
    }

    private enum CodingKeys: String, CodingKey { case emoji, tone }

    private static func accepts(_ value: String) -> Bool {
        guard value.utf8.count <= 128, value.count == 1 else { return false }
        let scalars = value.unicodeScalars
        guard let first = scalars.first, let last = scalars.last, first.properties.isEmoji,
              !first.properties.isEmojiModifier, last.value != 0x200D else { return false }
        if first.value <= 127 {
            let suffix = Array(scalars.dropFirst().map(\.value))
            return suffix == [0x20E3] || suffix == [0xFE0F, 0x20E3]
        }
        let regionalIndicators: ClosedRange<UInt32> = 0x1F1E6...0x1F1FF
        if regionalIndicators.contains(first.value) {
            return scalars.count == 2 && regionalIndicators.contains(last.value)
        }
        return scalars.allSatisfy {
            ($0.value > 127 && $0.properties.isEmoji) || [0x200D, 0xFE0F].contains($0.value)
                || (0xE0020...0xE007F).contains($0.value)
        }
    }
}

/// The native owner supplies a verified account. Profile revision and chat identity are deliberately absent.
public struct MacroLauncherScope: Equatable, Sendable {
    private let profileID: String
    private let gitLabBase: URL
    private let userID: Int

    public init(profileID: String, gitLabBase: URL, userID: Int) throws {
        guard !profileID.isEmpty, userID > 0,
              var components = URLComponents(url: gitLabBase, resolvingAgainstBaseURL: true),
              components.scheme?.lowercased() == "https", let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil
        else { throw MacroLauncherError.invalidScope }
        components.scheme = "https"
        components.host = host.lowercased()
        if components.port == 443 { components.port = nil }
        while components.path.hasSuffix("/") { components.path.removeLast() }
        guard let canonical = components.url else { throw MacroLauncherError.invalidScope }
        self.profileID = profileID
        self.gitLabBase = canonical
        self.userID = userID
    }

    fileprivate func preferencesKey(_ setting: String) -> String {
        let identity = [profileID, gitLabBase.absoluteString, String(userID)]
        let bytes = Data(identity.flatMap { field in Array("\(field.utf8.count):\(field)".utf8) })
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return "macroLauncher." + setting + "." + digest
    }
}

public enum MacroLauncherError: Error, Equatable, Sendable {
    case invalidEmoji, invalidScope, invalidPins, limit, conflict, corruptPreferences
}

public struct MacroLauncherPins: Codable, Equatable, Sendable {
    public static let limit = 20
    public let revision: UInt64
    public let ids: [String]

    fileprivate init(revision: UInt64 = 0, ids: [String] = []) {
        self.revision = revision
        self.ids = ids
    }

    package func retaining(_ macroID: String) -> Self {
        Self(revision: revision, ids: ids.filter { $0 == macroID })
    }

    fileprivate static func validID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 && !value.contains(where: { $0.isWhitespace })
    }

    fileprivate var isValid: Bool {
        ids.count <= Self.limit && Set(ids).count == ids.count && ids.allSatisfy(Self.validID)
    }
}

/// macOS and all panels use this single native compare-and-save path.
@MainActor
public final class MacroLauncherPreferences {
    public enum Edit: Sendable {
        case pin(String)
        case unpin(String)
        case reorder([String])
    }

    private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load(for scope: MacroLauncherScope) throws -> MacroLauncherPins {
        guard let stored = defaults.object(forKey: scope.preferencesKey("pins")) else { return MacroLauncherPins() }
        guard let data = stored as? Data,
              let pins = try? JSONDecoder().decode(MacroLauncherPins.self, from: data), pins.isValid
        else { throw MacroLauncherError.corruptPreferences }
        return pins
    }

    /// Reorder changes presentation only. Missing or archived catalog entries remain pinned until explicit removal.
    @discardableResult
    public func apply(_ edit: Edit, to scope: MacroLauncherScope, expectedRevision: UInt64) throws -> MacroLauncherPins {
        let current = try load(for: scope)
        guard current.revision == expectedRevision else { throw MacroLauncherError.conflict }
        var ids = current.ids
        switch edit {
        case let .pin(id):
            guard MacroLauncherPins.validID(id) else { throw MacroLauncherError.invalidPins }
            if ids.contains(id) { return current }
            guard ids.count < MacroLauncherPins.limit else { throw MacroLauncherError.limit }
            ids.append(id)
        case let .unpin(id):
            ids.removeAll { $0 == id }
        case let .reorder(order):
            guard order.count == ids.count, Set(order) == Set(ids) else { throw MacroLauncherError.invalidPins }
            ids = order
        }
        guard current.ids != ids else { return current }
        guard current.revision < UInt64.max else { throw MacroLauncherError.corruptPreferences }
        let updated = MacroLauncherPins(revision: current.revision + 1, ids: ids)
        defaults.set(try JSONEncoder().encode(updated), forKey: scope.preferencesKey("pins"))
        return updated
    }

    /// Only explicitly enabled macro IDs are stored in this profile and account scope.
    public func alwaysOnMacroIDs(for scope: MacroLauncherScope) -> Set<String> {
        Set(defaults.stringArray(forKey: scope.preferencesKey("alwaysOn")) ?? [])
    }

    /// Sets a local display preference independently of pins and catalog revisions.
    @discardableResult
    public func setAlwaysOn(_ enabled: Bool, macroID: String, for scope: MacroLauncherScope) throws -> Set<String> {
        guard MacroLauncherPins.validID(macroID) else { throw MacroLauncherError.invalidPins }
        var ids = alwaysOnMacroIDs(for: scope)
        if enabled { ids.insert(macroID) } else { ids.remove(macroID) }
        defaults.set(ids.sorted(), forKey: scope.preferencesKey("alwaysOn"))
        return ids
    }
}

/// Shared projection for native and Codex. An active run is already scoped to the bound checkout by its owner.
public struct MacroLauncherTile: Equatable, Sendable {
    public enum Size: String, Codable, Sendable {
        case mini, wide
        public var columns: Int { self == .mini ? 4 : 10 }
        public var capacity: Int { 2 * columns }
        public var gap: Double { self == .mini ? 8 : 7 }

        /// Two rows keep the same order when the host is narrower than the selected tile size.
        public func columns(fitting width: Double) -> Int {
            let minimumEdge: Double = self == .mini ? 42 : 38
            return min(columns, max(1, Int((max(0, width) + gap) / (minimumEdge + gap))))
        }
    }

    public enum Slot: Equatable, Sendable {
        /// Availability gates starting a new run. An existing run remains controllable by its ID.
        case macro(id: String, available: Bool, runID: UUID?)
        case add
    }

    public struct ActiveRun: Equatable, Sendable {
        public let macroID: String
        public let runID: UUID

        public init(macroID: String, runID: UUID) {
            self.macroID = macroID
            self.runID = runID
        }
    }

    public let slots: [Slot]
    public let headerRunID: UUID?

    public init(size: Size, pins: MacroLauncherPins, availableIDs: Set<String>, active: ActiveRun? = nil,
                contentWidth: Double? = nil, offset: Int = 0) {
        let capacity = contentWidth.map { 2 * size.columns(fitting: $0) } ?? size.capacity
        let visible = pins.ids.dropFirst(max(0, offset)).prefix(capacity)
        var slots = visible.map { id in
            Slot.macro(id: id, available: availableIDs.contains(id), runID: active?.macroID == id ? active?.runID : nil)
        }
        if slots.count < capacity { slots.append(.add) }
        self.slots = slots
        headerRunID = active.flatMap { visible.contains($0.macroID) ? nil : $0.runID }
    }
}
