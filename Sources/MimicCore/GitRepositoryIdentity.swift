//
//  GitRepositoryIdentity.swift
//  MimicCore
//
//  Created by Василий Маслов on 29.10.2026.
import Foundation

/// Worktrees share Git's common directory, while independent clones and submodules do not.
/// Reading the small metadata files avoids launching Git during UI and panel refreshes.
enum GitRepositoryIdentity {
    static func commonDirectory(for checkout: String) -> String? {
        guard checkout.hasPrefix("/") else { return nil }
        let root = URL(fileURLWithPath: checkout, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let entry = root.appendingPathComponent(".git")
        let directory: URL
        if self.isDirectory(entry) { directory = entry }
        else {
            guard let pointer = self.metadata(entry), pointer.hasPrefix("gitdir: ") else { return nil }
            directory = self.resolve(String(pointer.dropFirst(8)), relativeTo: root)
        }
        guard self.isDirectory(directory) else { return nil }
        let commonFile = directory.appendingPathComponent("commondir")
        let common: URL
        if FileManager.default.fileExists(atPath: commonFile.path) {
            guard let pointer = self.metadata(commonFile), !pointer.isEmpty else { return nil }
            common = self.resolve(pointer, relativeTo: directory)
        } else { common = directory }
        guard self.isDirectory(common) else { return nil }
        return common.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private static func resolve(_ path: String, relativeTo directory: URL) -> URL {
        let base = URL(fileURLWithPath: directory.path, isDirectory: true)
        return URL(fileURLWithPath: path, isDirectory: true, relativeTo: base).standardizedFileURL.resolvingSymlinksInPath()
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    private static func metadata(_ url: URL) -> String? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 4097), data.count <= 4096,
              let value = String(data: data, encoding: .utf8) else { return nil }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
