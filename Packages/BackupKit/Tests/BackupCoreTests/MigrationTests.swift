import BackupCore
import Foundation
import Testing

@Suite struct MigrationTests {
    private let password = String(repeating: "é", count: 12)

    private func snapshot(_ text: String, provider: String = "claude-code") -> BackupSnapshot {
        let chat = CapturedChat(providerID: provider, nativeID: "fixture", project: "Project",
                                title: text, archived: true,
                                messages: [ChatMessage(role: .assistant, text: text)],
                                source: [SourceEntry(name: "chat.jsonl", bytes: Data(text.utf8))],
                                omissions: ["Attachment excluded"])
        return BackupSnapshot(chats: [chat], skipped: ["Missing chat"], warnings: ["Partial scan"])
    }

    @Test func exportsOnlyTheOpenedVersionWithAFreshKey() throws {
        try withFolder { folder in
            let original = folder.appending(path: "original.aivault")
            let destination = folder.appending(path: BackupVault.filename)
            let selected = BackupSnapshot(chats: snapshot("Exported reply").chats + snapshot("Second reply", provider: "codex").chats,
                                          skipped: ["Missing chat"], warnings: ["Partial scan"])
            let other = snapshot("Unrelated version", provider: "cursor")
            _ = try BackupVault.append(selected, to: original, password: password)
            let oldKey = try BackupVault.unlock(original, password: password)
            _ = try BackupVault.append(other, to: original, key: oldKey)
            let before = try Data(contentsOf: original)
            let opened = try BackupVault.read(original, id: selected.id, key: oldKey)
            let version = try BackupVault.create(opened, at: destination, password: password)
            #expect(version.partial)
            #expect(try Data(contentsOf: original) == before)
            try FileManager.default.removeItem(at: original)
            let key = try BackupVault.unlock(destination, password: password)
            #expect(key != oldKey)
            let listing = try BackupVault.history(in: destination, key: key)
            #expect(listing.versions == [version])
            #expect(listing.damaged == 0)
            #expect(try BackupVault.read(destination, id: selected.id, key: key) == selected)
            #expect(throws: BackupError.archive) { try BackupVault.read(destination, id: other.id, key: key) }
            #expect(throws: BackupError.archive) { try BackupVault.unlock(destination, password: String(repeating: "x", count: 24)) }
            let next = try BackupVault.append(other, to: destination, key: key)
            #expect(try BackupVault.history(in: destination, key: key).versions == [next, version])
        }
    }

    @Test func convertsStandaloneArchiveOfflineAndNeverAppendsAtACollision() throws {
        try withFolder { folder in
            let archive = folder.appending(path: "original.aibackup")
            let destination = folder.appending(path: BackupVault.filename)
            let selected = snapshot("Archive reply")
            try ArchiveWriter.write(selected, to: archive, password: password)
            let opened = try ArchiveReader.read(from: archive, password: password)
            try FileManager.default.removeItem(at: archive)
            _ = try BackupVault.create(opened, at: destination, password: password)
            let original = try Data(contentsOf: destination)
            #expect(throws: BackupError.exists) {
                try BackupVault.create(snapshot("Never append"), at: destination, password: password)
            }
            #expect(try Data(contentsOf: destination) == original)
            let key = try BackupVault.unlock(destination, password: password)
            #expect(try BackupVault.read(destination, id: selected.id, key: key) == selected)
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [BackupVault.filename])
        }
    }

    @Test func failedMigrationNeverPublishesOrLeavesStagingFiles() throws {
        try withFolder { folder in
            let target = folder.appending(path: BackupVault.filename)
            #expect(throws: BackupError.password) { try BackupVault.create(snapshot("hi"), at: target, password: "short") }
            #expect(throws: BackupError.noMessages) { try BackupVault.create(BackupSnapshot(chats: []), at: target, password: password) }
            let remaining = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            #expect(remaining.isEmpty)
        }
    }

    @Test func cancelledMigrationDoesNotPublish() async throws {
        let target = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: target) }
        let snapshot = snapshot("Cancelled")
        let operation = Task.detached { [password] in
            withUnsafeCurrentTask { $0?.cancel() }
            return try BackupVault.create(snapshot, at: target, password: password)
        }
        await #expect(throws: CancellationError.self) { try await operation.value }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    @Test func previewCountsJSONLEvenForTinyMessagesWithoutSourceFiles() throws {
        let chat = CapturedChat(providerID: "cursor", nativeID: "one", project: "Demo",
                                title: "Small turns", archived: false,
                                messages: Array(repeating: ChatMessage(role: .user, text: "x"), count: 20_000),
                                source: [], omissions: [])
        let snapshot = BackupSnapshot(chats: [chat])
        let estimate = try BackupVault.estimatedBytes(for: snapshot)
        #expect(estimate > 500_000)
    }

    @Test func cancellingAfterStagingCleansUp() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: BackupVault.filename)
        let payload = snapshot(String(repeating: "x", count: 4 * 1024 * 1024))
        let task = Task.detached { [password] in
            try BackupVault.create(payload, at: file, password: password)
        }
        defer { task.cancel() }
        for _ in 0..<3000 {
            let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            if files.contains(where: { $0.hasPrefix(".ai-vault-") }) { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        let remaining = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(remaining.isEmpty)
    }

    @Test func preservesOrphanedSQLiteCompanions() throws {
        try withFolder { folder in
            let target = folder.appending(path: BackupVault.filename)
            let marker = Data("older vault".utf8)
            for suffix in ["-journal", "-wal", "-shm"] {
                let companion = folder.appending(path: BackupVault.filename + suffix)
                try marker.write(to: companion)
                #expect(throws: BackupError.exists) {
                    try BackupVault.create(snapshot("new"), at: target, password: password)
                }
                #expect(!FileManager.default.fileExists(atPath: target.path))
                #expect(try Data(contentsOf: companion) == marker)
                try FileManager.default.removeItem(at: companion)
            }
        }
    }

    private func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }
}
