//
//  BuildRequestJournal.swift
//  MimicCore
//
//  Created by Василий Маслов on 17.11.2026.
import Darwin
import Foundation
import SQLite3

/// Stores changed request IDs independently of the immutable legacy JSON archive and visible history.
package struct BuildRequestJournal<Entry: Codable & Sendable>: Sendable {
    private let directory: URL

    package init(directory: URL) { self.directory = directory }

    package func load() throws -> [String: Entry] {
        try load(from: .requests)
    }

    package func loadWorkflowCancellations() throws -> [String: BridgeValue] {
        try load(from: .workflowCancellations)
    }

    private enum Table: String {
        case requests
        case workflowCancellations = "workflow_cancellations"
    }

    private func load<Value: Decodable>(from table: Table) throws -> [String: Value] {
        let path = directory.appendingPathComponent(BuildHistoryStore.requestJournalName)
        do { _ = try FileManager.default.attributesOfItem(atPath: path.path) }
        catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile { return [:] }
        // A writable connection can recover a hot rollback journal left by an interrupted app.
        return try withDatabase(create: false) { database in
            if table == .workflowCancellations {
                let exists = try Self.prepare("SELECT 1 FROM sqlite_schema WHERE type = 'table' AND name = 'workflow_cancellations'", in: database)
                defer { sqlite3_finalize(exists) }
                let status = sqlite3_step(exists)
                if status == SQLITE_DONE { return [:] }
                guard status == SQLITE_ROW else { throw Failure(code: status) }
            }
            let statement = try Self.prepare("SELECT id, payload FROM \(table.rawValue)", in: database)
            defer { sqlite3_finalize(statement) }
            let decoder = JSONDecoder()
            var entries: [String: Value] = [:]
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { return entries }
                guard status == SQLITE_ROW, let id = sqlite3_column_text(statement, 0),
                      let payload = sqlite3_column_blob(statement, 1) else { throw Failure(code: status) }
                entries[String(cString: id)] = try decoder.decode(Value.self, from: Data(bytes: payload, count: Int(sqlite3_column_bytes(statement, 1))))
            }
        }
    }

    /// Admission inserts a new ID without replacing an existing receipt.
    /// Workflow cancellation receipts commit with their affected request rows.
    /// Returns the existing entries kept by the conflict check inside the write transaction.
    @discardableResult
    package func save(_ entries: [String: Entry], admission: Bool = false, keepExisting: [String: (Entry) -> Bool] = [:],
                      workflowCancellations: [String: BridgeValue] = [:]) throws -> [String: Entry] {
        guard !entries.isEmpty || !workflowCancellations.isEmpty else { return [:] }
        return try withDatabase(create: true) { database in
            try Self.execute("CREATE TABLE IF NOT EXISTS requests (id TEXT PRIMARY KEY NOT NULL, payload BLOB NOT NULL) WITHOUT ROWID", in: database)
            try Self.execute("BEGIN IMMEDIATE", in: database)
            do {
                let insert = "INSERT INTO requests (id, payload) VALUES (?, ?)"
                let statement = try Self.prepare(admission ? insert : insert + " ON CONFLICT(id) DO UPDATE SET payload = excluded.payload", in: database)
                defer { sqlite3_finalize(statement) }
                let lookup: OpaquePointer? = if !keepExisting.isEmpty && !admission {
                    try Self.prepare("SELECT payload FROM requests WHERE id = ?", in: database)
                } else { nil }
                defer { sqlite3_finalize(lookup) }
                let encoder = JSONEncoder()
                var retained: [String: Entry] = [:]
                for (id, entry) in entries {
                    if let lookup, let keep = keepExisting[id], let existing = try Self.lookup(Entry.self, id: id, with: lookup), keep(existing) {
                        retained[id] = existing
                        continue
                    }
                    try Self.insert(encoder.encode(entry), id: id, into: statement, admission: admission)
                }
                if !workflowCancellations.isEmpty {
                    try Self.execute("CREATE TABLE IF NOT EXISTS workflow_cancellations (id TEXT PRIMARY KEY NOT NULL, payload BLOB NOT NULL) WITHOUT ROWID", in: database)
                    let insertReceipt = try Self.prepare("INSERT INTO workflow_cancellations (id, payload) VALUES (?, ?) ON CONFLICT(id) DO NOTHING", in: database)
                    defer { sqlite3_finalize(insertReceipt) }
                    let lookupReceipt = try Self.prepare("SELECT payload FROM workflow_cancellations WHERE id = ?", in: database)
                    defer { sqlite3_finalize(lookupReceipt) }
                    for (id, receipt) in workflowCancellations {
                        try Self.insert(encoder.encode(receipt), id: id, into: insertReceipt)
                        if sqlite3_changes(database) == 0,
                           try Self.lookup(BridgeValue.self, id: id, with: lookupReceipt) != receipt { throw BuildError.duplicate }
                    }
                }
                try Self.execute("COMMIT", in: database)
                return retained
            } catch {
                try? Self.execute("ROLLBACK", in: database)
                throw error
            }
        }
    }

    private static func insert(_ payload: Data, id: String, into statement: OpaquePointer, admission: Bool = false) throws {
        try id.withCString { key in
            try payload.withUnsafeBytes { bytes in
                defer { sqlite3_reset(statement); sqlite3_clear_bindings(statement) }
                try check(sqlite3_bind_text(statement, 1, key, -1, nil))
                try check(sqlite3_bind_blob64(statement, 2, bytes.baseAddress, UInt64(bytes.count), nil))
                let status = sqlite3_step(statement)
                if admission, status == SQLITE_CONSTRAINT { throw BuildError.duplicate }
                guard status == SQLITE_DONE else { throw Failure(code: status) }
            }
        }
    }

    private static func lookup<Value: Decodable>(_ type: Value.Type, id: String, with statement: OpaquePointer) throws -> Value? {
        try id.withCString { key in
            defer { sqlite3_reset(statement); sqlite3_clear_bindings(statement) }
            try check(sqlite3_bind_text(statement, 1, key, -1, nil))
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return nil }
            guard status == SQLITE_ROW, let payload = sqlite3_column_blob(statement, 0) else { throw Failure(code: status) }
            return try JSONDecoder().decode(type, from: Data(bytes: payload, count: Int(sqlite3_column_bytes(statement, 0))))
        }
    }

    // MARK: - SQLite connection

    private struct Failure: Error { let code: Int32 }

    private func withDatabase<Value>(create: Bool, _ use: (OpaquePointer) throws -> Value) throws -> Value {
        if create { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        // SQLite's no-follow flag also rejects symlinked parent paths such as /var.
        guard let resolved = realpath(directory.path, nil) else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { free(resolved) }
        let path = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent(BuildHistoryStore.requestJournalName)
        let exists = FileManager.default.fileExists(atPath: path.path)
        if exists {
            let kind = try path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard kind.isRegularFile == true, kind.isSymbolicLink != true else { throw BuildError.arguments }
        }
        var connection: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | (create ? SQLITE_OPEN_CREATE : 0) | SQLITE_OPEN_NOFOLLOW
        let status = sqlite3_open_v2(path.path, &connection, flags, nil)
        defer { sqlite3_close(connection) }
        try Self.check(status)
        guard let connection else { throw Failure(code: SQLITE_CANTOPEN) }
        if !exists { try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path) }
        try Self.check(sqlite3_busy_timeout(connection, 1000))
        return try use(connection)
    }

    private static func execute(_ sql: String, in database: OpaquePointer) throws {
        try check(sqlite3_exec(database, sql, nil, nil, nil))
    }
    private static func prepare(_ sql: String, in database: OpaquePointer) throws -> OpaquePointer {
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(database, sql, -1, &statement, nil))
        guard let statement else { throw Failure(code: SQLITE_ERROR) }
        return statement
    }
    private static func check(_ status: Int32) throws {
        guard status == SQLITE_OK else { throw Failure(code: status) }
    }
}
