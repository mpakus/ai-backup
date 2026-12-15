import Foundation
import SQLite3

package struct SQLiteFiles: Equatable {
    package let database: FileFingerprint
    package let companions: [String: FileFingerprint]

    package init(_ path: String, reader: SnapshotReader) throws {
        database = try reader.fingerprint(path)
        // A rollback journal may hold data needed to undo a partial transaction.
        if try Self.optional(path + "-journal", reader: reader) != nil { throw BackupError.changed }
        let walPath = path + "-wal"
        companions = try Self.optional(walPath, reader: reader).map { [walPath: $0] } ?? [:]
    }

    package init(_ chat: ChatCandidate) {
        database = chat.fingerprint
        companions = chat.companions
    }

    private static func optional(_ path: String, reader: SnapshotReader) throws -> FileFingerprint? {
        do { return try reader.fingerprint(path) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { return nil }
    }
}

package final class SQLiteHistory {
    private let folder: URL
    package let database: OpaquePointer

    package init(_ path: String, reader: SnapshotReader, expected: SQLiteFiles) throws {
        guard try SQLiteFiles(path, reader: reader) == expected else { throw BackupError.changed }
        // shortcut: stage a bounded file family for this layout, including WAL, so SQLite cannot create SHM in the source.
        // Revisit the acquisition method for databases larger than this limit.
        let limit = 1024 * 1024 * 1024
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "aib-sqlite-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        var keep = false
        var handle: OpaquePointer?
        defer {
            if !keep {
                sqlite3_close(handle)
                try? FileManager.default.removeItem(at: folder)
            }
        }
        let copy = folder.appending(path: "history.sqlite")
        try reader.copy(path, to: copy, expected: expected.database, limit: limit)
        if let wal = expected.companions[path + "-wal"] {
            try reader.copy(path + "-wal", to: folder.appending(path: "history.sqlite-wal"), expected: wal,
                            limit: limit - Int(expected.database.bytes))
        }
        guard try SQLiteFiles(path, reader: reader) == expected else { throw BackupError.changed }
        // A WAL-mode database with no sidecar may need SQLite to initialize it locally.
        guard sqlite3_open_v2(copy.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              let handle else { throw HistoryError.reading("open", handle.map(sqlite3_extended_errcode) ?? -1) }
        sqlite3_progress_handler(handle, 5_000, { _ in Task<Never, Never>.isCancelled ? 1 : 0 }, nil)
        sqlite3_limit(handle, SQLITE_LIMIT_LENGTH, 16 * 1024 * 1024)
        guard sqlite3_exec(handle, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON;", nil, nil, nil) == SQLITE_OK
        else { throw HistoryError.reading("configure", sqlite3_extended_errcode(handle)) }
        self.folder = folder
        database = handle
        keep = true
    }

    deinit {
        sqlite3_close(database)
        try? FileManager.default.removeItem(at: folder)
    }

    // Produce one consistent database containing committed WAL pages, without the live sidecars.
    package func snapshot(limit: Int) throws -> Data {
        let file = folder.appending(path: "snapshot.sqlite")
        var output: OpaquePointer?
        defer { sqlite3_close(output) }
        guard sqlite3_open(file.path, &output) == SQLITE_OK,
              let backup = sqlite3_backup_init(output, "main", database, "main") else { throw BackupError.unsafeFile }
        var status: Int32
        repeat {
            if Task.isCancelled {
                sqlite3_backup_finish(backup)
                throw CancellationError()
            }
            status = sqlite3_backup_step(backup, 128)
        } while status == SQLITE_OK
        guard sqlite3_backup_finish(backup) == SQLITE_OK, status == SQLITE_DONE else { throw BackupError.unsafeFile }
        return try SnapshotReader(root: folder).read("snapshot.sqlite", limit: limit)
    }

    package func rows(_ sql: String, key: String? = nil, limit: Int = 10_001) throws -> [[String?]] {
        try Task.checkCancellation()
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement
        else { throw HistoryError.reading("prepare", sqlite3_extended_errcode(database)) }
        defer { sqlite3_finalize(statement) }
        if let key {
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_bind_text(statement, 1, key, -1, transient) == SQLITE_OK
            else { throw HistoryError.reading("bind", sqlite3_extended_errcode(database)) }
        }
        var result: [[String?]] = []
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            try Task.checkCancellation()
            guard result.count < limit else { throw BackupError.limit }
            result.append((0..<sqlite3_column_count(statement)).map { index in
                guard let text = sqlite3_column_text(statement, index) else { return nil }
                return String(bytes: UnsafeBufferPointer(start: text,
                    count: Int(sqlite3_column_bytes(statement, index))), encoding: .utf8)
            })
            status = sqlite3_step(statement)
        }
        try Task.checkCancellation()
        guard status == SQLITE_DONE else { throw HistoryError.reading("read", sqlite3_extended_errcode(database)) }
        return result
    }
}

package enum HistoryError: LocalizedError {
    case integrity
    case reading(String, Int32)

    package var errorDescription: String? {
        switch self {
        case .integrity: "The SQLite history failed its integrity check."
        case .reading(let operation, let code): "The SQLite history could not be read (\(operation), SQLite \(code))."
        }
    }
}
