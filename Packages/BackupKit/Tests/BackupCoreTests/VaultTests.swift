import BackupCore
import Foundation
import SQLite3
import Testing

@Suite struct VaultTests {
    private let password = "vault synthetic test password"

    private func chat(_ text: String, provider: String = "codex", file: Data = Data()) -> CapturedChat {
        CapturedChat(providerID: provider, nativeID: "test", project: "Sensitive project",
                     title: "Private chat title", archived: true,
                     messages: [ChatMessage(role: .user, text: text)],
                     source: file.isEmpty ? [] : [SourceEntry(name: "secret.jsonl", bytes: file)],
                     omissions: [])
    }

    @Test func reusesContentAcrossNewIDsChangedFilesAndAgents() throws {
        try withFile { file in
            let block = Data(repeating: 97, count: 256 * 1024)
            let first = BackupSnapshot(chats: [chat("Private question", file: block + Data("tail".utf8))])
            let original = try BackupVault.append(first, to: file, password: password)
            #expect(original.newChunks == 3)
            let key = try BackupVault.unlock(file, password: password)
            let duplicate = BackupSnapshot(chats: [chat("Private question", provider: "claude-code", file: block + Data("tail".utf8))])
            let reused = try BackupVault.append(duplicate, to: file, key: key)
            #expect(reused.newChunks == 0)
            #expect(reused.reusedChunks == 3)
            let changed = BackupSnapshot(chats: [chat("Edited", file: block + Data("tail and more".utf8))],
                                         skipped: ["missing fixture"], warnings: ["limited"])
            let last = try BackupVault.append(changed, to: file, key: key)
            #expect(last.newChunks == 2)
            #expect(last.reusedChunks == 1)
            #expect(last.partial)
            #expect(try BackupVault.history(in: file, key: key).versions.map(\.id) == [changed.id, duplicate.id, first.id])
            let copy = file.deletingLastPathComponent().appending(path: "relocated.aivault")
            try FileManager.default.moveItem(at: file, to: copy)
            for snapshot in [first, duplicate, changed] {
                #expect(try BackupVault.read(copy, id: snapshot.id, key: key) == snapshot)
            }
            let bytes = try Data(contentsOf: copy)
            for term in ["Sensitive project", "Private chat title", "Private question", "tail and more",
                         "secret.jsonl", "claude-code", "missing fixture", password] {
                #expect(!bytes.contains(Data(term.utf8)))
            }
        }
    }

    @Test func rejectsWrongPasswordMissingVaultAndDuplicateSnapshots() throws {
        try withFile { file in
            let first = BackupSnapshot(chats: [chat("one")])
            _ = try BackupVault.append(first, to: file, password: password)
            let key = try BackupVault.unlock(file, password: password)
            #expect(throws: (any Error).self) { try BackupVault.unlock(file, password: "a different long password") }
            #expect(throws: (any Error).self) { try BackupVault.append(first, to: file, key: key) }
            #expect(throws: (any Error).self) { try BackupVault.append(BackupSnapshot(chats: []), to: file, key: key) }
            #expect(try BackupVault.history(in: file, key: key).versions.count == 1)
            #expect(try BackupVault.read(file, id: first.id, key: key) == first)
            try FileManager.default.removeItem(at: file)
            #expect(throws: (any Error).self) { try BackupVault.append(first, to: file, key: key) }
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
    }

    @Test func damagedObjectCannotBeReadOrSilentlyReused() throws {
        try withFile { file in
            let first = BackupSnapshot(chats: [chat("first")])
            _ = try BackupVault.append(first, to: file, password: password)
            let key = try BackupVault.unlock(file, password: password)
            var db: OpaquePointer?
            #expect(sqlite3_open(file.path, &db) == SQLITE_OK)
            #expect(sqlite3_exec(db, "UPDATE objects SET body=zeroblob(length(body))", nil, nil, nil) == SQLITE_OK)
            sqlite3_close(db)
            #expect(throws: (any Error).self) { try BackupVault.read(file, id: first.id, key: key) }
            let other = BackupSnapshot(chats: [chat("new"), chat("first")])
            #expect(throws: (any Error).self) { try BackupVault.append(other, to: file, key: key) }
            #expect(try BackupVault.history(in: file, key: key).versions.count == 1)
        }
    }

    @Test func damagedListingDoesNotHideOtherVersions() throws {
        try withFile { file in
            let first = BackupSnapshot(chats: [chat("first")])
            _ = try BackupVault.append(first, to: file, password: password)
            let key = try BackupVault.unlock(file, password: password)
            _ = try BackupVault.append(BackupSnapshot(chats: [chat("second")]), to: file, key: key)
            var db: OpaquePointer?
            #expect(sqlite3_open(file.path, &db) == SQLITE_OK)
            #expect(sqlite3_exec(db, "UPDATE versions SET summary=(SELECT summary FROM versions WHERE rowid=1) WHERE rowid=2",
                                 nil, nil, nil) == SQLITE_OK)
            sqlite3_close(db)
            let listing = try BackupVault.history(in: file, key: key)
            #expect(listing.damaged == 1)
            #expect(listing.versions.map(\.id) == [first.id])
            #expect(try BackupVault.read(file, id: first.id, key: key) == first)
        }
    }

    @Test func differentVaultWithSamePasswordRejectsScheduledKey() throws {
        try withFile { file in
            let other = file.deletingLastPathComponent().appending(path: "other.aivault")
            let first = BackupSnapshot(chats: [chat("private")])
            _ = try BackupVault.append(first, to: file, password: password)
            _ = try BackupVault.append(first, to: other, password: password)
            let key = try BackupVault.unlock(file, password: password)
            let next = BackupSnapshot(chats: [chat("new")])
            let before = try Data(contentsOf: other)
            #expect(throws: BackupError.archive) { try BackupVault.append(next, to: other, key: key) }
            #expect(try Data(contentsOf: other) == before)
        }
    }

    @Test func rejectsSymlinksAndLeavesUnknownFilesAlone() throws {
        try withFile { file in
            let existing = Data("An unrelated document".utf8)
            try existing.write(to: file)
            let link = file.deletingLastPathComponent().appending(path: "link.aivault")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
            for target in [file, link] {
                #expect(throws: (any Error).self) {
                    try BackupVault.append(BackupSnapshot(chats: [chat("a")]), to: target, password: password)
                }
            }
            #expect(try Data(contentsOf: file) == existing)
        }
    }

    private func withFile(_ body: (URL) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: base) }
        try body(base.appending(path: "test.aivault"))
    }
}
