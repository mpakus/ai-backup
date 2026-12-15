import BackupCore
import Foundation
import Testing

@Suite struct ArchiveSafetyTests {
    private let password = "test-only long synthetic password"
    private let chat = CapturedChat(providerID: "test", nativeID: "test-id", project: "Sample",
                                    title: "Fixture", archived: false,
                                    messages: [ChatMessage(role: .assistant, text: "Unicode café FINAL_MARKER")],
                                    source: [SourceEntry(name: "test.jsonl", bytes: Data("NATIVE".utf8))],
                                    omissions: ["One attachment was excluded."])

    @Test func verifiedRoundTripIsIndependentOfProvider() throws {
        try withFolder { folder in
            let file = folder.appending(path: "sample.aibackup")
            let snapshot = BackupSnapshot(chats: [chat])
            try ArchiveWriter.write(snapshot, to: file, password: password)
            let ciphertext = try Data(contentsOf: file)
            #expect(!ciphertext.contains(Data("FINAL_MARKER".utf8)))
            #expect(!ciphertext.contains(Data("manifest.json".utf8)))
            let opened = try ArchiveReader.read(from: file, password: password)
            #expect(opened.chats == [chat])
            #expect(opened.isPartial)
            #expect(opened.captureNotes == ["Fixture — One attachment was excluded."])
            #expect(MarkdownExport.render(try #require(opened.chats.first)).contains("Unicode café FINAL_MARKER"))
        }
    }

    @Test func rejectsWrongPasswordTamperingAndTruncation() throws {
        try withFolder { folder in
            let file = folder.appending(path: "sample.aibackup")
            try ArchiveWriter.write(BackupSnapshot(chats: [chat]), to: file, password: password)
            for wrong in ["short", "different but valid length password", String(repeating: "x", count: 257)] {
                #expect(throws: BackupError.archive) { try ArchiveReader.read(from: file, password: wrong) }
            }
            let ciphertext = try Data(contentsOf: file)
            var damaged = ciphertext
            damaged[damaged.count / 2] ^= 0xff
            for bytes in [damaged, Data(ciphertext.dropLast(32)), ciphertext + Data("extra".utf8)] {
                let altered = folder.appending(path: UUID().uuidString)
                try bytes.write(to: altered)
                #expect(throws: (any Error).self) { try ArchiveReader.read(from: altered, password: password) }
            }
        }
    }

    @Test func neverOverwritesAnExistingDestination() throws {
        try withFolder { folder in
            let file = folder.appending(path: "sample.aibackup")
            let existing = Data("older backup".utf8)
            try existing.write(to: file)
            #expect(throws: (any Error).self) {
                try ArchiveWriter.write(BackupSnapshot(chats: [chat]), to: file, password: password)
            }
            #expect(try Data(contentsOf: file) == existing)
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["sample.aibackup"])
        }
    }

    @Test func validatesAppleArchivePasswordByteLimitsBeforeWriting() throws {
        try withFolder { folder in
            let file = folder.appending(path: "sample.aibackup")
            for count in [19, 257] {
                #expect(throws: BackupError.password) {
                    try ArchiveWriter.write(BackupSnapshot(chats: [chat]), to: file, password: String(repeating: "x", count: count))
                }
                #expect(!FileManager.default.fileExists(atPath: file.path))
            }
        }
    }

    @Test func emptyBackupHasNoOutput() throws {
        try withFolder { folder in
            let file = folder.appending(path: "empty.aibackup")
            #expect(throws: (any Error).self) {
                try ArchiveWriter.write(BackupSnapshot(chats: []), to: file, password: password)
            }
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
    }

    private func withFolder(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }
}
