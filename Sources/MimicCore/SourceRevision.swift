//
//  SourceRevision.swift
//  MimicCore
//
//  Created by Василий Маслов on 09.10.2026.
import Foundation
import Darwin
import CryptoKit

/// Content identity, independent of ProjectContext and Git staging. No source bytes are persisted.
public struct SourceRevision: Codable, Equatable, Sendable {
    public let algorithm: String
    public let rulesRevision: String
    public let digest: String
    public let fileCount: Int
    public init(rulesRevision: String, digest: String, fileCount: Int) {
        algorithm = "sha256-working-tree-v1"; self.rulesRevision = rulesRevision; self.digest = digest; self.fileCount = fileCount
    }
}

public struct SourceEntry: Codable, Equatable, Sendable {
    public let path: String
    public let kind: String
    public let mode: Int
    public let digest: String
}

/// A bounded read of tracked and nonignored untracked files, including deletions and symlink text.
/// Explicit profile exclusions use checkout-relative paths, optionally ending in / for a subtree.
public enum SourceRevisionReader {
    public static func hash(_ data: Data) -> String { hex(SHA256.hash(data: data)) }
    public static func validate(exclusions: [String]) throws {
        guard exclusions.count <= 100, exclusions.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("/") && !$0.contains("\0") && !$0.split(separator: "/").contains("..") && !$0.hasPrefix(".git") }) else { throw BuildError.arguments }
    }
    /// Optional inclusions filter paths before hashing; nil keeps complete source capture.
    public static func entries(path: String, exclusions: [String] = [], including: [String]? = nil) throws -> [SourceEntry] {
        try Task.checkCancellation()
        try validate(exclusions: exclusions)
        if let including { guard including.count <= 100, including.allSatisfy(ProfileValidation.relativePath) else { throw BuildError.arguments } }
        let root = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
        let paths = try listedPaths(root: root)
        let deadline = Date().addingTimeInterval(60)
        var entries: [SourceEntry] = []
        for path in paths {
            try Task.checkCancellation()
            if let including, !including.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { continue }
            guard Date() < deadline else { throw BuildError.sourceUnavailable }
            if excluded(path, by: exclusions) { continue }
            guard !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { throw BuildError.sourceUnavailable }
            let file = root.appendingPathComponent(path)
            guard file.deletingLastPathComponent().resolvingSymlinksInPath().path.hasPrefix(root.path + "/") || file.deletingLastPathComponent().resolvingSymlinksInPath() == root else { throw BuildError.sourceUnavailable }
            entries.append(try readEntry(file: file, path: path, deadline: deadline))
        }
        return entries
    }

    private static func listedPaths(root: URL) throws -> [String] {
        let query = ReadOnlyProcess.capture("/usr/bin/git", ["-C", root.path, "ls-files", "--cached", "--others", "--exclude-standard", "-z"], timeout: 15, maximumBytes: 16 * 1024 * 1024)
        try Task.checkCancellation()
        guard query.0 == 0, query.1.utf8.count < 16 * 1024 * 1024 else { throw BuildError.sourceUnavailable }
        let paths = Set(query.1.split(separator: "\0").map(String.init)).sorted()
        guard paths.count <= 100_000 else { throw BuildError.sourceUnavailable }
        return paths
    }

    private static func readEntry(file: URL, path: String, deadline: Date) throws -> SourceEntry {
        let attributes: [FileAttributeKey: Any]
        do { attributes = try FileManager.default.attributesOfItem(atPath: file.path) }
        catch {
            if (error as NSError).code == NSFileReadNoSuchFileError || (error as NSError).code == NSFileNoSuchFileError {
                return .init(path: path, kind: "deleted", mode: 0, digest: "")
            }
            throw BuildError.sourceUnavailable
        }
        let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
        let type = attributes[.type] as? FileAttributeType
        let digest: String, kind: String
        if type == .typeSymbolicLink {
            kind = "symlink"; digest = hash(Data(try FileManager.default.destinationOfSymbolicLink(atPath: file.path).utf8))
        } else if type == .typeRegular {
            kind = "file"
            let handle = try FileHandle(forReadingFrom: file); defer { try? handle.close() }
            var hasher = SHA256()
            while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
                try Task.checkCancellation()
                guard Date() < deadline else { throw BuildError.sourceUnavailable }; hasher.update(data: data)
            }
            digest = hex(hasher.finalize())
            let after = try FileManager.default.attributesOfItem(atPath: file.path)
            guard (after[.modificationDate] as? Date) == (attributes[.modificationDate] as? Date), (after[.size] as? NSNumber) == (attributes[.size] as? NSNumber) else { throw BuildError.sourceUnavailable }
        } else { throw BuildError.sourceUnavailable }
        return .init(path: path, kind: kind, mode: mode, digest: digest)
    }

    public static func capture(path: String, exclusions: [String] = []) throws -> SourceRevision {
        let head = try gitHead(path: path)
        let entries = try entries(path: path, exclusions: exclusions)
        guard try gitHead(path: path) == head else { throw BuildError.sourceUnavailable }
        return try revision(head: head, exclusions: exclusions, entries: entries)
    }

    /// Materialize a revision and the unfiltered change baseline from the same read of the checkout.
    static func captureWithEntries(path: String, exclusions: [String]) throws -> (revision: SourceRevision, entries: [SourceEntry]?) {
        try validate(exclusions: exclusions)
        let head = try gitHead(path: path)
        let entries: [SourceEntry]
        do {
            entries = try self.entries(path: path)
        } catch {
            try Task.checkCancellation()
            guard !exclusions.isEmpty else { throw error }
            // An unreadable excluded entry must only make the unfiltered change baseline unavailable.
            return (try capture(path: path, exclusions: exclusions), nil)
        }
        guard try gitHead(path: path) == head else { throw BuildError.sourceUnavailable }
        let included = exclusions.isEmpty ? entries : entries.filter { !excluded($0.path, by: exclusions) }
        return (try revision(head: head, exclusions: exclusions, entries: included), entries)
    }

    private static func excluded(_ path: String, by exclusions: [String]) -> Bool {
        exclusions.contains { $0.hasSuffix("/") ? path.hasPrefix($0) : path == $0 }
    }

    private static func gitHead(path: String) throws -> String {
        try Task.checkCancellation()
        let head = ReadOnlyProcess.capture("/usr/bin/git", ["-C", path, "rev-parse", "HEAD"], timeout: 15, maximumBytes: 4096)
        try Task.checkCancellation()
        guard head.0 == 0 else { throw BuildError.sourceUnavailable }
        return head.1
    }

    private static func revision(head: String, exclusions: [String], entries: [SourceEntry]) throws -> SourceRevision {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let rules = hash(try encoder.encode(exclusions.sorted()))
        return .init(rulesRevision: rules, digest: hash(Data(head.utf8) + (try encoder.encode(entries))), fileCount: entries.count)
    }

    static func hex(_ digest: SHA256.Digest) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(64)
        for byte in digest {
            bytes.append(digits[Int(byte >> 4)])
            bytes.append(digits[Int(byte & 15)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Runs a full source observation off the caller's actor and propagates its cancellation.
    package static func observe(path: String, exclusions: [String] = []) async throws -> SourceRevision {
        let worker = Task.detached { try capture(path: path, exclusions: exclusions) }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    // MARK: - Incremental observations

    package struct Observation: Sendable {
        package let revision: SourceRevision
        fileprivate let root: URL
        fileprivate let head: String
        fileprivate let exclusions: [String]
        fileprivate let files: [String: ObservedFile]
    }

    fileprivate struct ObservedFile: Sendable {
        let version: FileVersion?
        let entry: SourceEntry
    }

    struct FileVersion: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let mode: mode_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int

        init?(_ path: String) throws {
            var info = stat()
            guard lstat(path, &info) == 0 else {
                if errno == ENOENT || errno == ENOTDIR { return nil }
                throw BuildError.sourceUnavailable
            }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            mode = info.st_mode
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    /// Recheck membership and file identity on every observation. Stable files keep their digests in memory.
    package static func captureIncremental(path: String, exclusions: [String], reusing previous: Observation?) throws -> Observation {
        try validate(exclusions: exclusions)
        let root = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
        let head = try gitHead(path: root.path)
        let paths = try listedPaths(root: root)
        let deadline = Date().addingTimeInterval(60)
        let rootPath = root.path
        let cacheDevice = try cacheableDevice(rootPath)
        let previous = previous.flatMap { $0.root == root && $0.exclusions == exclusions ? $0 : nil }
        var parents = ["": rootPath]
        var files: [String: ObservedFile] = [:]
        var entries: [SourceEntry] = []
        var changed = previous?.head != head
        for path in paths {
            try Task.checkCancellation()
            guard Date() < deadline else { throw BuildError.sourceUnavailable }
            if excluded(path, by: exclusions) { continue }
            guard !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { throw BuildError.sourceUnavailable }

            let separator = path.lastIndex(of: "/")
            let directory = separator.map { String(path[..<$0]) } ?? ""
            let name = separator.map { String(path[path.index(after: $0)...]) } ?? path
            let parent: String
            if let cached = parents[directory] {
                parent = cached
            } else {
                let resolved = root.appendingPathComponent(directory).resolvingSymlinksInPath().path
                guard resolved == rootPath || resolved.hasPrefix(rootPath + "/") else { throw BuildError.sourceUnavailable }
                parents[directory] = resolved
                parent = resolved
            }
            let file = parent + "/" + name
            let version = try FileVersion(file)
            let observation: ObservedFile
            let canReuse = version == nil || (cacheDevice != nil && version?.device == cacheDevice)
            if canReuse, let saved = previous?.files[path], saved.version == version {
                observation = saved
            } else {
                let entry = try readEntry(file: URL(fileURLWithPath: file), path: path, deadline: deadline)
                guard try FileVersion(file) == version else { throw BuildError.sourceUnavailable }
                observation = ObservedFile(version: version, entry: entry)
                changed = true
            }
            files[path] = observation
            entries.append(observation.entry)
        }
        guard try gitHead(path: rootPath) == head else { throw BuildError.sourceUnavailable }
        if let previous, !changed, previous.files.count == files.count { return previous }
        let revision = try revision(head: head, exclusions: exclusions, entries: entries)
        return Observation(revision: revision, root: root, head: head, exclusions: exclusions, files: files)
    }

    /// File versions rely on nanosecond change times from the local APFS volume.
    static func cacheableDevice(_ path: String) throws -> dev_t? {
        var volume = statfs()
        guard statfs(path, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 else { return nil }
        let isAPFS = withUnsafeBytes(of: volume.f_fstypename) { $0.prefix(5).elementsEqual([97, 112, 102, 115, 0]) }
        return isAPFS ? try FileVersion(path)?.device : nil
    }
}

/// Boundary and periodic observations, not an immutable snapshot of the build's inputs.
public struct SourceProvenance: Codable, Sendable {
    public var admitted: SourceRevision?
    public var started: SourceRevision?
    public var finished: SourceRevision?
    public var stability: String = "unknown"
    public var observationCount = 0
    public var changed = false
    public var unavailable = false
    public init(admitted: SourceRevision?) { self.admitted = admitted }
    public mutating func observe(_ revision: SourceRevision?) {
        observationCount += 1
        guard let revision else { unavailable = true; stability = changed ? "changed" : "unknown"; return }
        if let started, started != revision { changed = true }
        finished = revision; stability = changed ? "changed" : unavailable || started == nil ? "unknown" : "unchangedObserved"
    }
}
