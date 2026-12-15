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

extension SnapshotReader {
    public static func cleanAbandonedSQLiteCopies() {
        SQLiteHistory.cleanup(in: FileManager.default.temporaryDirectory.resolvingSymlinksInPath())
    }
}

package final class SQLiteHistory {
    private static let marker = ".aib-stage"
    private static let prefix = "aib-sqlite-"
    private let lock: Int32

    // The app and schedule runner can stage separate databases at the same time.
    package static func cleanup(in root: URL) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return }
        for name in names where name.hasPrefix(prefix) && UUID(uuidString: String(name.dropFirst(prefix.count))) != nil {
            let path = root.appending(path: name).path
            let dir = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard dir >= 0 else { continue }
            defer { close(dir) }
            var info = stat()
            guard fstat(dir, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { continue }
            let lock = openat(dir, marker, O_RDONLY | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | O_CLOEXEC)
            guard lock >= 0 else { continue }
            defer { close(lock) }
            guard fstat(lock, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid() else { continue }
            var removed = true
            for database in ["history.sqlite", "snapshot.sqlite"] {
                for suffix in ["", "-wal", "-shm", "-journal"] {
                    if unlinkat(dir, database + suffix, 0) != 0 && errno != ENOENT { removed = false }
                }
            }
            if removed && unlinkat(dir, marker, 0) == 0 { rmdir(path) }
        }
    }

    private let folder: URL
    package let database: OpaquePointer

    package init(_ path: String, reader: SnapshotReader, expected: SQLiteFiles) throws {
        guard try SQLiteFiles(path, reader: reader) == expected else { throw BackupError.changed }
        // shortcut: stage a bounded file family for this layout, including WAL, so SQLite cannot create SHM in the source.
        // Revisit the acquisition method for databases larger than this limit.
        let limit = 1024 * 1024 * 1024
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: Self.prefix + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        var keep = false
        var handle: OpaquePointer?
        let lock = open(folder.appending(path: Self.marker).path, O_WRONLY | O_CREAT | O_EXCL | O_EXLOCK | O_CLOEXEC, 0o600)
        defer {
            if !keep {
                sqlite3_close(handle)
                try? FileManager.default.removeItem(at: folder)
                if lock >= 0 { close(lock) }
            }
        }
        guard lock >= 0 else { throw BackupError.unsafeFile }
        self.lock = lock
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
        close(lock)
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
