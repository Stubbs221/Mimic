//
//  BuildResultStore.swift
//  MimicCore
//
//  Created by Василий Маслов on 28.10.2026.
import Darwin
import Foundation

/// Persisted extraction belongs to one activity. Freshness is evaluated independently at read time.
public struct BuildResultStore: Sendable {
    package static let maximumBytes = 128 * 1024 * 1024

    fileprivate struct FileVersion: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let bytes: Int
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int

        init(_ status: stat) {
            device = status.st_dev
            inode = status.st_ino
            bytes = Int(status.st_size)
            modifiedSeconds = status.st_mtimespec.tv_sec
            modifiedNanoseconds = status.st_mtimespec.tv_nsec
            changedSeconds = status.st_ctimespec.tv_sec
            changedNanoseconds = status.st_ctimespec.tv_nsec
        }
    }

    /// A decoded result pinned to the identity and revision of the file it came from.
    package final class Snapshot: Sendable {
        package let id: UUID
        package let result: BuildResult
        fileprivate let version: FileVersion
        package var bytes: Int { version.bytes }

        fileprivate init(id: UUID, result: BuildResult, version: FileVersion) {
            self.id = id
            self.result = result
            self.version = version
        }
    }

    public let root: URL
    public init(root: URL) { self.root = root }
    public func url(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString + ".result.json") }
    public func load(_ id: UUID) throws -> BuildResult? {
        try loadSnapshot(id, reusing: nil)?.result
    }
    public func save(_ result: BuildResult, id: UUID) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(result)
        guard data.count <= Self.maximumBytes else { throw BuildError.capacity }
        try data.write(to: url(id), options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url(id).path)
    }

    package func loadAsync(_ id: UUID, reusing snapshot: Snapshot?) async throws -> Snapshot? {
        try await Self.onDisk { try loadSnapshot(id, reusing: snapshot) }
    }

    package func saveAsync(_ result: BuildResult, id: UUID) async throws {
        try await Self.onDisk { try save(result, id: id) }
    }

    private func loadSnapshot(_ id: UUID, reusing snapshot: Snapshot?) throws -> Snapshot? {
        // Open and stat the same descriptor so a replacement cannot give older bytes the new file's version.
        let descriptor = open(url(id).path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        if descriptor < 0 {
            let error = errno
            if error == ENOENT { return nil }
            if error == ELOOP { throw BuildError.arguments }
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard status.st_mode & S_IFMT == S_IFREG, (0...Self.maximumBytes).contains(Int(status.st_size)) else { throw BuildError.arguments }
        let version = FileVersion(status)
        if let snapshot, snapshot.id == id, snapshot.version == version { return snapshot }
        let data = try file.read(upToCount: version.bytes + 1) ?? Data()
        guard data.count == version.bytes else { throw BuildError.sourceChanged }
        return Snapshot(id: id, result: try JSONDecoder().decode(BuildResult.self, from: data), version: version)
    }

    /// A large result can spend significant time both in filesystem I/O and in JSON coding.
    private static func onDisk<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try work() })
            }
        }
    }
}
