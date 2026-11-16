//
//  SimulatorViewerPreferences.swift
//  MimicCore
//
//  Created by Василий Маслов on 29.10.2026.
import Foundation

/// Selection only: Apple grants, viewer identities and live sessions never enter this store.
public struct SimulatorViewerPreferences: Sendable {
    public struct Selection: Codable, Equatable, Sendable {
        public var workspace: String?
        public var deviceID: UUID?
        public init(workspace: String? = nil, deviceID: UUID? = nil) { self.workspace = workspace; self.deviceID = deviceID }
    }
    public struct Resolution: Sendable {
        public var workspace: URL?
        public var source: String?
        public var issue: String?
        public var deviceID: UUID?
    }
    public let directory: URL
    public init(directory: URL) { self.directory = directory }
    private var file: URL { directory.appendingPathComponent("SimulatorViewers.json") }
    private struct Store: Codable { var version = 1; var selections: [String: Selection] = [:] }
    private func key(_ project: ProjectContext?, _ developer: String) -> String {
        SourceRevisionReader.hash(Data(((project?.path ?? "standalone") + "\0" + developer).utf8))
    }
    private func read() throws -> Store {
        guard FileManager.default.fileExists(atPath: file.path) else { return Store() }
        let data = try Data(contentsOf: file)
        guard data.count <= 1024 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
        let store = try JSONDecoder().decode(Store.self, from: data)
        guard store.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
        return store
    }
    /// Explicit replacement may repair corrupt preferences, retaining the original bytes first.
    public func save(project: ProjectContext?, developer: String, workspace: URL? = nil, deviceID: UUID? = nil) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var store: Store
        do { store = try read() }
        catch {
            guard workspace != nil else { throw error }
            // Never overwrite an unreadable file, or discard recoverable choices without a backup.
            _ = try Data(contentsOf: file)
            try FileManager.default.copyItem(at: file, to: directory.appendingPathComponent("SimulatorViewers.corrupt-" + UUID().uuidString + ".json"))
            store = Store()
        }
        let identity = key(project, developer)
        var selection = store.selections[identity] ?? Selection()
        if let workspace {
            let path = workspace.resolvingSymlinksInPath().path
            selection.workspace = project.map { path.hasPrefix($0.path + "/") ? String(path.dropFirst($0.path.count + 1)) : path } ?? path
        }
        if let deviceID { selection.deviceID = deviceID }
        store.selections[identity] = selection
        let data = try JSONEncoder().encode(store)
        try data.write(to: file, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    private func valid(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return ["xcworkspace", "xcodeproj"].contains(url.pathExtension) && FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }
    private func resolve(_ path: String, project: ProjectContext?) -> URL? {
        if path.hasPrefix("/") { return URL(fileURLWithPath: path).resolvingSymlinksInPath() }
        guard let project, !path.split(separator: "/").contains("..") else { return nil }
        return URL(fileURLWithPath: project.path).appendingPathComponent(path).resolvingSymlinksInPath()
    }
    /// Lookup is read-only. Legacy migration is committed on explicit selection or connection.
    public func resolution(project: ProjectContext?, developer: String) -> Resolution {
        let store: Store
        do { store = try read() }
        catch { return Resolution(issue: error is DecodingError || (error as NSError).code == NSFileReadCorruptFileError ? "preferencesCorrupt" : "preferencesUnreadable") }
        let saved = store.selections[key(project, developer)]
        var result = Resolution(deviceID: saved?.deviceID)
        if let path = saved?.workspace {
            guard let url = resolve(path, project: project), valid(url) else { result.issue = "workspaceMissing"; return result }
            result.workspace = url; result.source = "saved"; return result
        }
        if let project {
            let legacy = directory.appendingPathComponent("SimulatorAccess.json")
            if FileManager.default.fileExists(atPath: legacy.path) {
                do {
                    let values = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: legacy))
                    if let path = values[developer], let url = resolve(path, project: project), url.path.hasPrefix(project.path + "/"), valid(url) {
                        result.workspace = url; result.source = "legacy"; return result
                    }
                } catch { result.issue = "legacyUnreadable" }
            }
            if let target = project.appleTarget {
                guard let url = resolve(target.path, project: project), url.path.hasPrefix(project.path + "/"), valid(url) else { result.issue = "targetMissing"; return result }
                result.workspace = url; result.source = "target"; return result
            }
            do {
                let children = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: project.path), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                for ext in ["xcworkspace", "xcodeproj"] {
                    let candidates = children.filter { $0.pathExtension == ext && valid($0) }
                    if candidates.count > 1 { result.issue = "workspaceAmbiguous"; return result }
                    if let url = candidates.first { result.workspace = url.resolvingSymlinksInPath(); result.source = "discovered"; return result }
                }
            } catch { result.issue = "checkoutUnreadable"; return result }
        }
        result.issue = result.issue ?? "workspaceNotSelected"; return result
    }
}
