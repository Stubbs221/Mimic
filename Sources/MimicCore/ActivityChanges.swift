//
//  ActivityChanges.swift
//  MimicCore
//
//  Created by Василий Маслов on 09.10.2026.
import Foundation
import CryptoKit
import Darwin

public struct ActivityChanges: Codable, Equatable, Sendable {
    public struct GitStatus: Codable, Equatable, Sendable {
        public let path: String
        public let index: String
        public let worktree: String
    }
    public var gitBefore: [GitStatus]?
    public var gitAfter: [GitStatus]?
    public struct Change: Codable, Equatable, Sendable {
        public let path: String
        public let beforeDigest: String?
        public let afterDigest: String?
        public let origin: String
    }
    public var preExisting: [String] = []
    public var observed: [Change] = []
    public var truncated = false
    public var unavailable = false
    public init() { }
}

/// Git status and file identities describe observations, never authorship inferred from timing.
public struct GitActivitySnapshot: Sendable {
    public let entries: [SourceEntry]
    public let dirtyPaths: [String]
    public let status: [ActivityChanges.GitStatus]
    public static func capture(path: String) throws -> Self {
        let status = try readStatus(path: path)
        return .init(entries: try SourceRevisionReader.entries(path: path), dirtyPaths: status.paths, status: status.states)
    }

    /// Capture a source revision and Git changes from one pass over the file contents.
    @concurrent package static func observeWithRevision(path: String, exclusions: [String]) async throws -> (revision: SourceRevision, snapshot: Self?) {
        try Task.checkCancellation()
        guard let status = try? readStatus(path: path) else {
            return (try SourceRevisionReader.capture(path: path, exclusions: exclusions), nil)
        }
        let observation = try SourceRevisionReader.captureWithEntries(path: path, exclusions: exclusions)
        let snapshot = observation.entries.map { Self(entries: $0, dirtyPaths: status.paths, status: status.states) }
        return (observation.revision, snapshot)
    }

    private static func readStatus(path: String) throws -> (paths: [String], states: [ActivityChanges.GitStatus]) {
        let status = ReadOnlyProcess.capture("/usr/bin/git", ["-C", path, "status", "--porcelain=v1", "-z", "--untracked-files=all"], timeout: 15, maximumBytes: 1024 * 1024)
        guard status.0 == 0, status.1.utf8.count < 1024 * 1024 else { throw BuildError.sourceUnavailable }
        var paths: [String] = [], states: [ActivityChanges.GitStatus] = [], skipRenameSource = false
        for item in status.1.split(separator: "\0").map(String.init) {
            if skipRenameSource { skipRenameSource = false; continue }
            guard item.count >= 3 else { continue }
            paths.append(String(item.dropFirst(3)))
            states.append(.init(path: String(item.dropFirst(3)), index: String(item.prefix(1)), worktree: String(item.dropFirst().prefix(1))))
            skipRenameSource = item.prefix(2).contains("R") || item.prefix(2).contains("C")
        }
        return (paths.sorted(), states)
    }
    public func changes(after: Self) -> ActivityChanges {
        let before = Dictionary(uniqueKeysWithValues: entries.map { ($0.path, $0) })
        let next = Dictionary(uniqueKeysWithValues: after.entries.map { ($0.path, $0) })
        let paths = Set(before.keys).union(next.keys).sorted().filter { before[$0] != next[$0] }
        var result = ActivityChanges(); result.gitBefore = Array(status.prefix(200)); result.gitAfter = Array(after.status.prefix(200)); result.preExisting = Array(dirtyPaths.prefix(200))
        result.observed = paths.prefix(200).map { .init(path: $0, beforeDigest: before[$0]?.digest, afterDigest: next[$0]?.digest, origin: "observedDuringOperation") }
        result.truncated = paths.count > 200 || dirtyPaths.count > 200 || after.status.count > 200; return result
    }
}

public struct ManagedArtifact: Codable, Equatable, Sendable {
    public let id: String
    public let path: String
    public let bytes: UInt64
    public let digest: String
}

/// Cleanup accepts native-owned artifact identities. Symlinks are never followed and cannot claim ownership.
public enum ManagedArtifactReader {
    package struct RemovalSnapshot: Sendable {
        package let artifact: ManagedArtifact
        fileprivate let versions: [FileStamp]?
    }

    fileprivate struct FileStamp: Sendable {
        let path: String
        let version: SourceRevisionReader.FileVersion
    }

    public static func inspect(_ url: URL, root: URL) throws -> ManagedArtifact {
        try scan(url, root: root, collectingVersions: false).artifact
    }

    @concurrent package static func inspect(_ urls: [URL], root: URL) async throws -> [ManagedArtifact] {
        try urls.map { try inspect($0, root: root) }
    }

    /// Hash the entire manifest before any removal and retain file versions for the final check.
    @concurrent package static func prepareRemoval(_ urls: [URL], root: URL) async throws -> [RemovalSnapshot] {
        try urls.map { try scan($0, root: root, collectingVersions: true) }
    }

    /// Compare every entry and check directories after their children to detect new files without another hash pass.
    @concurrent package static func removeUnchanged(_ snapshot: RemovalSnapshot, root: URL) async throws {
        let url = URL(fileURLWithPath: snapshot.artifact.path)
        let root = root.resolvingSymlinksInPath().standardizedFileURL
        try validate(url, in: root)
        if let versions = snapshot.versions {
            for stamp in versions.reversed() {
                try Task.checkCancellation()
                guard try SourceRevisionReader.FileVersion(stamp.path) == stamp.version else { throw BuildError.sourceChanged }
            }
        } else {
            guard try inspect(url, root: root) == snapshot.artifact else { throw BuildError.sourceChanged }
        }
        try Task.checkCancellation()
        try FileManager.default.removeItem(at: url)
    }

    // MARK: - Artifact fingerprints

    private static func validate(_ url: URL, in root: URL) throws {
        guard url.standardizedFileURL.path.hasPrefix(root.path + "/"),
              url.resolvingSymlinksInPath() == url.standardizedFileURL else { throw BuildError.arguments }
    }

    private static func scan(_ url: URL, root: URL, collectingVersions: Bool) throws -> RemovalSnapshot {
        let root = root.resolvingSymlinksInPath().standardizedFileURL
        try validate(url, in: root)
        let device = collectingVersions ? try SourceRevisionReader.cacheableDevice(root.path) : nil
        let deadline = Date().addingTimeInterval(30)
        var entries: [SourceEntry] = [], bytes: UInt64 = 0
        var versions: [FileStamp]? = device == nil ? nil : []
        @discardableResult func append(_ file: URL) throws -> FileAttributeType {
            try Task.checkCancellation()
            guard Date() < deadline, (file.deletingLastPathComponent().resolvingSymlinksInPath() == root || file.deletingLastPathComponent().resolvingSymlinksInPath().path.hasPrefix(root.path + "/")) else { throw BuildError.arguments }
            guard let version = try SourceRevisionReader.FileVersion(file.path) else { throw BuildError.sourceChanged }
            let kind: FileAttributeType
            switch version.mode & S_IFMT {
            case S_IFREG: kind = .typeRegular
            case S_IFDIR: kind = .typeDirectory
            case S_IFLNK: kind = .typeSymbolicLink
            default: throw BuildError.arguments
            }
            if kind == .typeRegular { bytes += UInt64(version.size) }
            let digest = kind == .typeRegular ? try fileDigest(file, deadline: deadline) : kind == .typeSymbolicLink ? SourceRevisionReader.hash(Data(try FileManager.default.destinationOfSymbolicLink(atPath: file.path).utf8)) : "directory"
            guard try SourceRevisionReader.FileVersion(file.path) == version else { throw BuildError.sourceChanged }
            entries.append(.init(path: String(file.path.dropFirst(url.path.count)), kind: kind.rawValue, mode: Int(version.mode & 0o7777), digest: digest))
            if version.device == device { versions?.append(FileStamp(path: file.path, version: version)) }
            else { versions = nil }
            return kind
        }
        if try append(url) == .typeDirectory {
            var enumerationFailed = false
            guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, errorHandler: { _, _ in enumerationFailed = true; return false }) else { throw BuildError.unavailable }
            for case let file as URL in enumerator { guard entries.count < 100_000 else { throw BuildError.capacity }; try append(file) }
            guard !enumerationFailed else { throw BuildError.unavailable }
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let digest = SourceRevisionReader.hash(try encoder.encode(entries.sorted { $0.path < $1.path }))
        let artifact = ManagedArtifact(id: SourceRevisionReader.hash(Data(url.path.utf8)), path: url.path, bytes: bytes, digest: digest)
        return RemovalSnapshot(artifact: artifact, versions: versions)
    }
    private static func fileDigest(_ file: URL, deadline: Date) throws -> String {
        // Streaming hashes avoid materializing large result bundles or video files.
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw BuildError.sourceChanged }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var hash = CryptoKit.SHA256()
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            guard Date() < deadline else { throw BuildError.unavailable }
            hash.update(data: data)
        }
        return SourceRevisionReader.hex(hash.finalize())
    }
}
