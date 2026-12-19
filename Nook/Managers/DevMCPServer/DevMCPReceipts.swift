// Licensed under GPL-3.0. See LICENSE.
import CryptoKit
import SQLite3
import Foundation

struct DevMCPReceipt: Codable, Sendable {
    enum Outcome: String, Codable { case pending, verified, failed }
    enum Evidence: String, Codable {
        case reserved, actionReturned, dispatchUncertain, preflightFailed, expectationPassed, expectationUnmet
        case sequenceRunning, sequenceCompleted, sequenceStopped
    }

    let id: UUID
    let workspace: String
    let tab: UUID?
    let action: String
    let created: Date
    var outcome: Outcome = .pending
    var evidence: Evidence = .reserved

    struct Progress: Codable, Equatable {
        let completed: Int
        let inFlight: Int?
        let reason: String?
    }

    var progress: Progress? = nil

    var response: [String: String] {
        var fields = ["actionId": id.uuidString, "action": action, "outcome": outcome.rawValue, "evidence": evidence.rawValue]
        if let progress {
            fields["completedSteps"] = String(progress.completed)
            fields["inFlightStep"] = progress.inFlight.map { String($0) }
            fields["stopReason"] = progress.reason
        }
        return fields
    }
}

actor DevMCPReceipts {
    enum StoreError: Error { case unavailable, missing }

    let file: URL
    init(file: URL) { self.file = file }
    private let retention: TimeInterval = 7 * 24 * 60 * 60

    static func workspaceKey(name: String?, folder: UUID) -> String {
        let scope = name.map { "name:" + $0.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX")) }
            ?? "folder:" + folder.uuidString
        return SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func lookup(_ id: UUID, workspace: String, now: Date = Date()) throws -> DevMCPReceipt? {
        try access(id, workspace: workspace, now: now) { $0 }
    }

    /// Reserve before dispatch. A retry must find the original ID even after an interrupted request.
    func reserve(_ receipt: DevMCPReceipt, now: Date = Date()) throws -> (DevMCPReceipt, inserted: Bool) {
        try access(receipt.id, workspace: receipt.workspace, now: now) { row in
            if let row { return (row, false) }
            row = receipt
            return (receipt, true)
        }
    }

    func record(_ receipt: DevMCPReceipt, evidence: DevMCPReceipt.Evidence, progress: DevMCPReceipt.Progress? = nil, now: Date = Date()) throws -> DevMCPReceipt {
        try access(receipt.id, workspace: receipt.workspace, now: now) { row in
            guard var current = row, current.created == receipt.created else { throw StoreError.missing }
            guard current.outcome == .pending else { return current }
            current.evidence = evidence
            current.progress = progress
            if evidence == .expectationPassed || evidence == .sequenceCompleted { current.outcome = .verified }
            if evidence == .preflightFailed || (evidence == .sequenceStopped && progress?.inFlight == nil) { current.outcome = .failed }
            row = current
            return current
        }
    }

    /// A single indexed row per action keeps unrelated workspaces out of the read/write path.
    private func access<T>(_ id: UUID, workspace: String, now: Date,
                           _ operation: (inout DevMCPReceipt?) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        let status = sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        defer { sqlite3_close_v2(handle) }
        guard status == SQLITE_OK, let db = handle else { throw StoreError.unavailable }
        sqlite3_busy_timeout(db, 1000)
        let setup = """
            BEGIN IMMEDIATE;
            CREATE TABLE IF NOT EXISTS receipts(key TEXT PRIMARY KEY, created REAL NOT NULL, payload BLOB NOT NULL);
            CREATE INDEX IF NOT EXISTS receipts_created ON receipts(created);
            """
        guard sqlite3_exec(db, setup, nil, nil, nil) == SQLITE_OK else { throw StoreError.unavailable }
        // Closing the connection rolls back any uncommitted changes.
        let key = workspace + ":" + id.uuidString
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        func prepare(_ sql: String) throws -> OpaquePointer {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw StoreError.unavailable }
            return stmt
        }
        let expire = try prepare("DELETE FROM receipts WHERE created <= ?")
        defer { sqlite3_finalize(expire) }
        guard sqlite3_bind_double(expire, 1, now.timeIntervalSince1970 - retention) == SQLITE_OK,
              sqlite3_step(expire) == SQLITE_DONE else { throw StoreError.unavailable }

        let select = try prepare("SELECT payload FROM receipts WHERE key = ?")
        defer { sqlite3_finalize(select) }
        guard sqlite3_bind_text(select, 1, key, -1, transient) == SQLITE_OK else { throw StoreError.unavailable }
        var row: DevMCPReceipt?
        switch sqlite3_step(select) {
        case SQLITE_ROW:
            guard let bytes = sqlite3_column_blob(select, 0) else { throw StoreError.unavailable }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(select, 0)))
            row = try JSONDecoder().decode(DevMCPReceipt.self, from: data)
            guard row?.id == id, row?.workspace == workspace else { throw StoreError.unavailable }
        case SQLITE_DONE: break
        default: throw StoreError.unavailable
        }
        sqlite3_reset(select)
        let previous = row?.evidence
        let previousProgress = row?.progress
        let result = try operation(&row)
        if let row, row.evidence != previous || row.progress != previousProgress {
            let save = try prepare("INSERT OR REPLACE INTO receipts(key,created,payload) VALUES (?,?,?)")
            defer { sqlite3_finalize(save) }
            let data = try JSONEncoder().encode(row)
            let bound = data.withUnsafeBytes { sqlite3_bind_blob(save, 3, $0.baseAddress, Int32($0.count), transient) }
            guard bound == SQLITE_OK, sqlite3_bind_text(save, 1, key, -1, transient) == SQLITE_OK,
                  sqlite3_bind_double(save, 2, row.created.timeIntervalSince1970) == SQLITE_OK,
                  sqlite3_step(save) == SQLITE_DONE else { throw StoreError.unavailable }
        }
        guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else { throw StoreError.unavailable }
        return result
    }
}
