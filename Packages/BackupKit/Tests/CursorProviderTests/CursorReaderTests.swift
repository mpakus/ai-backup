import BackupCore
import CursorProvider
import Foundation
import Testing

@Suite struct CursorReaderTests {
    @Test func scheduledCursorRescanReusesAllPayloads() throws {
        try withLegacyHistoryFixture { fixture in
            let source = CursorProvider()
            let job = BackupSchedule(providerID: source.id, cadence: .daily, selected: nil)
            let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: file) }
            let password = "synthetic test password"
            let first = try job.capture(using: source, in: SourceScope(projects: fixture.profile))
            _ = try BackupVault.append(first, to: file, password: password)
            let key = try BackupVault.unlock(file, password: password)
            let next = try job.capture(using: source, in: SourceScope(projects: fixture.profile))
            let version = try BackupVault.append(next, to: file, key: key)
            #expect(version.newChunks == 0)
            #expect(version.reusedChunks > 0)
            #expect(try BackupVault.read(file, id: first.id, key: key) == first)
            #expect(try BackupVault.read(file, id: next.id, key: key) == next)
        }
    }

    @Test func backsUpOrderedWALHistoryWithoutArchivingSettingsOrMutatingSource() throws {
        try withLegacyHistoryFixture { fixture in
            let provider = CursorProvider()
            let scope = try SourceScope(projects: fixture.profile)
            let before = try [fixture.database, fixture.wal].map { try Data(contentsOf: $0) }
            let discovery = try provider.discover(provider.probe(scope), in: scope)
            let candidate = try #require(discovery.chats.only)
            #expect(candidate.title == "Synthetic archived chat")
            #expect(candidate.project == "fixture-workspace")
            #expect(candidate.archived)
            #expect(discovery.warnings.contains { $0.contains("1 Cursor subagent history had") })

            let snapshot = try provider.captureSelection(discovery.chats, in: scope, warnings: discovery.warnings)
            let archive = fixture.root.appending(path: "cursor.aibackup")
            let password = "synthetic cursor fixture password"
            try ArchiveWriter.write(snapshot, to: archive, password: password)
            let chat = try #require(ArchiveReader.read(from: archive, password: password).chats.only)
            #expect(chat.providerID == "cursor")
            #expect(chat.messages.map(\.role) == [.user, .assistant, .assistant])
            #expect(chat.messages.map(\.text) == ["Synthetic prompt", "Before migration", "WAL-only final turn · café"])
            #expect(chat.source.isEmpty)
            #expect(!MarkdownExport.render(chat).contains("SENTINEL_DO_NOT_EXPORT"))
            #expect(try [fixture.database, fixture.wal].map { try Data(contentsOf: $0) } == before)
            #expect(!FileManager.default.fileExists(atPath: fixture.database.path + "-shm"))
        }
    }

    @Test func keepsDivergentHistoriesWithTheSameChatAndWorkspaceIDs() throws {
        try withLegacyHistoryFixture { fixture in
            let workspace = fixture.profile.appending(path: "User/workspaceStorage/test-id")
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: fixture.beforeDivergence, to: workspace.appending(path: "state.vscdb"))
            let provider = CursorProvider()
            let scope = try SourceScope(projects: fixture.profile)
            let discovery = try provider.discover(provider.probe(scope), in: scope)
            #expect(discovery.chats.count == 2)
            #expect(Set(discovery.chats.map(\.id)).count == 2)
            #expect(Set(discovery.chats.map(\.nativeID)) == ["fixture-chat"])
            let backup = try provider.captureSelection(discovery.chats, in: scope, warnings: discovery.warnings)
            #expect(Set(backup.chats.compactMap { $0.messages.last?.text }) == ["Before migration", "WAL-only final turn · café"])
            #expect(Set(backup.chats.map(\.title)).count == 2)
        }
    }

    @Test func rejectsUnknownSchemasAndReportsASidecarChange() throws {
        try withLegacyHistoryFixture { fixture in
            let provider = CursorProvider()
            let scope = try SourceScope(projects: fixture.profile)
            let candidate = try #require(provider.discover(provider.probe(scope), in: scope).chats.only)
            try FileManager.default.removeItem(at: fixture.wal)
            #expect(throws: BackupError.changed) { try provider.capture(candidate, in: scope) }

            let db = try FixtureDatabase(fixture.database, access: .create)
            try db.execute("DROP TABLE composerHeaders")
            #expect(throws: BackupError.unsupported) { try provider.discover(provider.probe(scope), in: scope) }
        }
    }

    @Test func reportsMissingAndUnsupportedMessagesWithoutLosingReadableTurns() throws {
        try withLegacyHistoryFixture { fixture in
            do {
                let db = try FixtureDatabase(fixture.database, access: .create)
                try db.execute("""
                    DELETE FROM cursorDiskKV WHERE key = 'bubbleId:fixture-chat:answer-m';
                    UPDATE cursorDiskKV SET value = '{"bubbleId":"final-turn","type":99,"text":"uninterpreted"}'
                    WHERE key = 'bubbleId:fixture-chat:final-turn';
                    """)
            }
            let provider = CursorProvider()
            let scope = try SourceScope(projects: fixture.profile)
            let discovery = try provider.discover(provider.probe(scope), in: scope)
            let chat = try provider.capture(try #require(discovery.chats.only), in: scope)
            #expect(chat.messages.map(\.text) == ["Synthetic prompt"])
            #expect(chat.omissions.contains { $0.contains("missing") })
            #expect(chat.omissions.contains { $0.contains("unsupported") })
        }
    }

    @Test func rejectsWhitespaceOnlyCursorHistory() throws {
        try withLegacyHistoryFixture { fixture in
            do {
                let db = try FixtureDatabase(fixture.database, access: .create)
                try db.execute("""
                    UPDATE cursorDiskKV SET value = json_set(value, '$.text', '   ')
                    WHERE key LIKE 'bubbleId:fixture-chat:%';
                    """)
            }
            let provider = CursorProvider()
            let scope = try SourceScope(projects: fixture.profile)
            let candidate = try #require(provider.discover(provider.probe(scope), in: scope).chats.only)
            #expect(throws: BackupError.noMessages) { try provider.capture(candidate, in: scope) }
        }
    }

    @Test func readsTheUserFolderWhenWorkspaceStorageCannotBeOpened() throws {
        try withLegacyHistoryFixture { fixture in
            let user = fixture.profile.appending(path: "User")
            try FileManager.default.createSymbolicLink(at: user.appending(path: "workspaceStorage"),
                                                       withDestinationURL: fixture.root)
            let provider = CursorProvider()
            let scope = try SourceScope(projects: user)
            let discovery = try provider.discover(provider.probe(scope), in: scope)
            #expect(discovery.chats.only?.nativeID == "fixture-chat")
            #expect(discovery.warnings.contains { $0.contains("workspace history") })
        }
    }

    @Test func rejectsTheNewDesktopStoreEvenWhenItContainsSQLiteFiles() throws {
        try withLegacyHistoryFixture { fixture in
            let session = fixture.root.appending(path: "agent-host-daemon/sessions/fixture-chat")
            try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: fixture.beforeDivergence,
                                             to: session.appending(path: "session.sqlite"))
            let provider = CursorProvider()
            let scope = try SourceScope(projects: session.deletingLastPathComponent())
            #expect(throws: BackupError.unsupported) { try provider.probe(scope) }
        }
    }
}

private extension Array {
    var only: Element? { count == 1 ? first : nil }
}
