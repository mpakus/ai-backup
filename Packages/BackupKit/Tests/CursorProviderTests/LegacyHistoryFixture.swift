import Foundation
import SQLite3

struct LegacyHistoryFixture {
    let root: URL

    var profile: URL { root.appending(path: "profile") }
    var database: URL { profile.appending(path: "User/globalStorage/state.vscdb") }
    var wal: URL { URL(fileURLWithPath: database.path + "-wal") }
    var beforeDivergence: URL { root.appending(path: "before-late-turn.vscdb") }

    func stagedCopy() throws -> URL {
        let directory = root.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let copy = directory.appending(path: database.lastPathComponent)
        try FileManager.default.copyItem(at: database, to: copy)
        try FileManager.default.copyItem(at: wal, to: URL(fileURLWithPath: copy.path + "-wal"))
        return copy
    }
}

func withLegacyHistoryFixture(_ run: (LegacyHistoryFixture) throws -> Void) throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "ai-backup-cursor-\(UUID().uuidString)")
    let fixture = LegacyHistoryFixture(root: root)
    try files.createDirectory(at: fixture.database.deletingLastPathComponent(), withIntermediateDirectories: true)
    defer { try? files.removeItem(at: root) }

    let original = root.appending(path: "writer.vscdb")
    let writer = try FixtureDatabase(original, access: .create)
    try writer.execute("PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0;")
    try writer.execute(fixtureSQL("legacy-base"))
    try writer.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    try files.copyItem(at: original, to: fixture.beforeDivergence)
    try writer.execute(fixtureSQL("legacy-wal"))

    // SQLite checkpoints when the last writer closes. Preserve the WAL before that happens.
    try withExtendedLifetime(writer) {
        try files.copyItem(at: original, to: fixture.database)
        try files.copyItem(at: URL(fileURLWithPath: original.path + "-wal"), to: fixture.wal)
    }
    try run(fixture)
}

private func fixtureSQL(_ name: String) throws -> String {
    guard let url = Bundle.module.url(forResource: name, withExtension: "sql", subdirectory: "Fixtures") else {
        throw FixtureDatabase.Failure(message: "Missing resource: \(name).sql")
    }
    return try String(contentsOf: url, encoding: .utf8)
}

final class FixtureDatabase {
    struct Failure: Error {
        let message: String
    }

    enum Access {
        case create, readOnly, baseOnly
    }

    private let handle: OpaquePointer

    init(_ url: URL, access: Access = .readOnly) throws {
        var database: OpaquePointer?
        let location: String
        let flags: Int32
        switch access {
        case .create:
            location = url.path
            flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        case .readOnly:
            location = url.path
            flags = SQLITE_OPEN_READONLY
        case .baseOnly:
            // The deliberately incomplete copy has no WAL. The staged data must use .readOnly.
            location = url.absoluteString + "?immutable=1"
            flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI
        }
        let status = sqlite3_open_v2(location, &database, flags, nil)
        guard status == SQLITE_OK, let database else {
            let message = database.map { String(cString: sqlite3_errmsg($0)) }
            sqlite3_close(database)
            throw Failure(message: message ?? "Unable to open fixture database")
        }
        handle = database
    }

    deinit { sqlite3_close(handle) }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw error() }
    }

    func rows(_ sql: String) throws -> [String] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw error() }
        defer { sqlite3_finalize(statement) }
        var result: [String] = []
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            guard let text = sqlite3_column_text(statement, 0) else {
                throw Failure(message: "Fixture query returned NULL")
            }
            result.append(String(cString: text))
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw error() }
        return result
    }

    private func error() -> Failure { Failure(message: String(cString: sqlite3_errmsg(handle))) }
}
