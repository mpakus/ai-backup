import Foundation
import SQLite3

// A vault owns a single connection and never shares it across workers.
final class VaultDatabase {
    private let db: OpaquePointer

    init(_ file: URL, writable: Bool) throws {
        #if os(Windows)
        let path = file.path
        #else
        // Foundation shortens /private/var to /var. SQLite NOFOLLOW requires the physical parent.
        guard let parent = realpath(file.deletingLastPathComponent().path, nil) else { throw BackupError.archive }
        defer { free(parent) }
        let path = String(cString: parent) + "/" + file.lastPathComponent
        #endif
        var handle: OpaquePointer?
        let mode = writable ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY
        guard sqlite3_open_v2(path, &handle, mode | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
              let handle else {
            sqlite3_close(handle)
            throw BackupError.archive
        }
        db = handle
        sqlite3_busy_timeout(db, 5000)
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 32 * 1024 * 1024)
        try run("PRAGMA trusted_schema=OFF")
        if writable {
            guard try value("PRAGMA journal_mode") == Data("delete".utf8) else { throw BackupError.archive }
            try run("PRAGMA synchronous=FULL")
        }
    }

    deinit { sqlite3_close(db) }

    func transaction<T>(readOnly: Bool = false, _ body: () throws -> T) throws -> T {
        try run(readOnly ? "BEGIN" : "BEGIN IMMEDIATE")
        do {
            if !readOnly {
                // Vault v1 never runs triggers. Reject them under the same writer lock as the append.
                try run("SELECT name FROM sqlite_schema WHERE type='trigger' LIMIT 1") { _ in
                    throw BackupError.unsupported
                }
            }
            let result = try body()
            try Task.checkCancellation()
            try run("COMMIT")
            return result
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    func value(_ sql: String, _ parameters: [Data] = []) throws -> Data {
        var data: Data?
        try run(sql, parameters) { row in
            guard data == nil else { throw BackupError.archive }
            data = row
        }
        guard let data else { throw BackupError.archive }
        return data
    }

    func run(_ sql: String, _ parameters: [Data] = [], row: ((Data) throws -> Void)? = nil) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw BackupError.archive
        }
        defer { sqlite3_finalize(statement) }
        for (offset, data) in parameters.enumerated() {
            let code = data.withUnsafeBytes {
                sqlite3_bind_blob(statement, Int32(offset + 1), $0.baseAddress, Int32($0.count),
                                  unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            guard code == SQLITE_OK else { throw BackupError.archive }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                try Task.checkCancellation()
                guard let row, let bytes = sqlite3_column_blob(statement, 0) else { throw BackupError.archive }
                try row(Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0))))
            case SQLITE_DONE: return
            case SQLITE_FULL: throw POSIXError(.ENOSPC)
            case SQLITE_BUSY, SQLITE_LOCKED: throw POSIXError(.EBUSY)
            default: throw BackupError.archive
            }
        }
    }
}
