import Foundation
import Testing

@Suite struct HistoryTests {
    @Test func legacyHistoryNeedsTheCommittedWALForTheFinalTurn() throws {
        try withLegacyHistoryFixture { fixture in
            let base = try FixtureDatabase(fixture.beforeDivergence, access: .baseOnly)
            let snapshot = try FixtureDatabase(fixture.stagedCopy())
            #expect(try base.rows("SELECT key FROM cursorDiskKV WHERE key = 'bubbleId:fixture-chat:final-turn'").isEmpty)
            #expect(try snapshot.rows("SELECT json_extract(value, '$.text') FROM cursorDiskKV WHERE key = 'bubbleId:fixture-chat:final-turn'") == ["WAL-only final turn · café"])
            #expect(try snapshot.rows("PRAGMA quick_check") == ["ok"])
            #expect(try Data(contentsOf: fixture.wal).count > 0)
            #expect(!FileManager.default.fileExists(atPath: fixture.database.path + "-shm"))
        }
    }

    @Test func syntheticDivergentVersionsShareIdentityButRetainDifferentOrder() throws {
        try withLegacyHistoryFixture { fixture in
            let base = try FixtureDatabase(fixture.beforeDivergence, access: .baseOnly)
            let snapshot = try FixtureDatabase(fixture.stagedCopy())
            let identity = """
            SELECT composerId || ':' || workspaceId || ':' || isArchived
            FROM composerHeaders WHERE composerId = 'fixture-chat'
            """
            #expect(try base.rows(identity) == ["fixture-chat:fixture-workspace:1"])
            #expect(try snapshot.rows(identity) == ["fixture-chat:fixture-workspace:1"])

            let order = """
            SELECT json_extract(turn.value, '$.bubbleId')
            FROM cursorDiskKV, json_each(cursorDiskKV.value, '$.fullConversationHeadersOnly') AS turn
            WHERE cursorDiskKV.key = 'composerData:fixture-chat' ORDER BY turn.key
            """
            #expect(try base.rows(order) == ["prompt-z", "answer-m"])
            #expect(try snapshot.rows(order) == ["prompt-z", "answer-m", "final-turn"])
        }
    }

    @Test func databaseIncludesOffScopeDataAndHistoryHasNoJSONLFallback() throws {
        try withLegacyHistoryFixture { fixture in
            let snapshot = try FixtureDatabase(fixture.stagedCopy())
            #expect(try snapshot.rows("SELECT value FROM ItemTable WHERE key = 'fixture.settings'") == ["SETTINGS_SENTINEL_DO_NOT_EXPORT"])
            #expect(try snapshot.rows("SELECT value FROM cursorDiskKV WHERE key = 'fixture.unrelated'") == ["CURSOR_KV_SENTINEL_DO_NOT_EXPORT"])
            #expect(try snapshot.rows("SELECT composerId FROM composerHeaders WHERE isSubagent = 1") == ["fixture-unlinked-child"])
            #expect(try snapshot.rows("SELECT key FROM cursorDiskKV WHERE key = 'composerData:fixture-unlinked-child'").isEmpty)
            let paths = try FileManager.default.subpathsOfDirectory(atPath: fixture.profile.path)
            #expect(!paths.contains { $0.hasSuffix(".jsonl") })
        }
    }
}
