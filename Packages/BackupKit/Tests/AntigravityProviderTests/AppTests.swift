import AntigravityProvider
import BackupCore
import Foundation
import SQLite3
import Testing

private let id = "87159a9e-d72d-4cb8-83ef-2ac997e74569"
private let logs = "brain/\(id)/.system_generated/logs/"
private let question = #"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","content":"<USER_REQUEST>\nFind the café\n</USER_REQUEST>\n<ADDITIONAL_METADATA>private</ADDITIONAL_METADATA>"}"#
private let answer = #"{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","content":"Across the street."}"#
private let conversation = [answer,
    #"{"step_index":1,"source":"MODEL","type":"GENERIC","status":"DONE","content":"tool output"}"#,
    #"{"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","thinking":"internal"}"#,
    question].joined(separator: "\n")

@Suite struct AppTests {
    let provider = AntigravityProvider()

    @Test func scheduledAntigravityRescanReusesAllPayloads() throws {
        try fixture { root in
            try database(root)
            try log(root, conversation)
            let source = provider
            let job = BackupSchedule(providerID: source.id, cadence: .daily, selected: nil)
            let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: file) }
            let password = "synthetic test password"
            let first = try job.capture(using: source, in: SourceScope(projects: root))
            _ = try BackupVault.append(first, to: file, password: password)
            let key = try BackupVault.unlock(file, password: password)
            let next = try job.capture(using: source, in: SourceScope(projects: root))
            let version = try BackupVault.append(next, to: file, key: key)
            #expect(version.newChunks == 0)
            #expect(version.reusedChunks > 0)
            #expect(try BackupVault.read(file, id: first.id, key: key) == first)
            #expect(try BackupVault.read(file, id: next.id, key: key) == next)
        }
    }

    @Test func ignoresSpacingAroundLogWrapperButPreservesOriginalDatabaseText() throws {
        try fixture { root in
            try database(root, prompt: " Find the café\n")
            try log(root, conversation)
            let chat = try capture(root)
            #expect(chat.omissions.isEmpty)
            #expect(chat.messages.first?.text == " Find the café\n")
        }
    }

    @Test func separateProductRootsAreRejected() throws {
        try fixture { root in
            for name in ["antigravity-cli", "antigravity-ide"] {
                let other = root.appending(path: name)
                try log(other, conversation)
                let scope = try SourceScope(projects: other)
                #expect(throws: BackupError.unsupported) { try provider.probe(scope) }
            }
        }
    }

    @Test func verifiedDatabaseIncludesWALAndDoesNotDuplicateLogs() throws {
        try fixture { root in
            try database(root)
            try log(root, conversation)
            try log(root, question, full: false)
            let path = root.appending(path: "conversations/\(id).db")
            let wal = URL(fileURLWithPath: path.path + "-wal")
            let before = try [path, wal].map { try Data(contentsOf: $0) }
            let scope = try SourceScope(projects: root)
            let discovery = try provider.discover(provider.probe(scope), in: scope)
            #expect(discovery.chats.count == 1)
            let selected = try #require(discovery.chats.first)
            #expect(selected.title == "Find the café")
            let snapshot = try Selection.capture([selected], using: provider, in: scope)
            #expect(!snapshot.isPartial)
            let chat = try #require(snapshot.chats.first)
            #expect(chat.source.map(\.name) == ["conversations/\(id).db"])
            #expect(try [path, wal].map { try Data(contentsOf: $0) } == before)
            #expect(!FileManager.default.fileExists(atPath: path.path + "-shm"))
            let file = root.appending(path: "copy.aibackup")
            let secret = "test antigravity archive only"
            try ArchiveWriter.write(snapshot, to: file, password: secret)
            for name in ["brain", "conversations"] { try FileManager.default.removeItem(at: root.appending(path: name)) }
            let opened = try ArchiveReader.read(from: file, password: secret)
            #expect(opened == snapshot)
            #expect(chat.messages.map(\.role) == [.user, .assistant])
            #expect(chat.messages.map(\.text) == ["Find the café", "Across the street."])
            #expect(!MarkdownExport.render(chat).contains("private"))
            // The standalone database must also include the final, WAL-only reply.
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try chat.source[0].bytes.write(to: path)
            let restored = try capture(root)
            #expect(restored.messages == chat.messages)
        }
    }

    @Test func transcriptFallbackOrdersStepsAndReportsMediaAndCorruption() throws {
        try fixture { root in
            try log(root, conversation + "\n{bad\n" + #"{"step_index":4,"type":"USER_INPUT","source":"USER_EXPLICIT","status":"DONE","content":"Image","media":[{"uri":"file:///never-read"}]}"#)
            try log(root, answer, full: false)
            let chat = try capture(root)
            #expect(chat.messages.map(\.text) == ["Find the café", "Across the street.", "Image"])
            #expect(chat.source.map(\.name) == [logs + "transcript_full.jsonl"])
            #expect(chat.omissions.contains { $0.contains("media") })
            #expect(chat.omissions.contains { $0.contains("unreadable") })
        }
    }

    @Test func shortLogAndDatabaseDisagreementCannotLookComplete() throws {
        try fixture { root in
            try log(root, question, full: false)
            let fallback = try capture(root)
            #expect(!fallback.omissions.isEmpty)
            try database(root, child: true)
            try log(root, question)
            let chat = try capture(root)
            #expect(chat.messages.last?.text == "Across the street.")
            #expect(chat.omissions.contains { $0.contains("disagree") })
            #expect(chat.omissions.contains { $0.contains("child") })
        }
    }

    @Test func rejectsChangedCompanionsEvenWhenChosenLogIsUnchanged() throws {
        try fixture { root in
            try log(root, conversation)
            let scope = try SourceScope(projects: root)
            let chat = try #require(provider.discover(provider.probe(scope), in: scope).chats.first)
            try log(root, answer, full: false)
            #expect(throws: BackupError.changed) { try provider.capture(chat, in: scope) }
        }
    }

    @Test func skipsWrongIdentityInvalidPayloadAndLinkedTranscripts() throws {
        for mode in ["identity", "invalid", "link", "metadata"] {
            try fixture { root in
                switch mode {
                case "identity": try database(root, cascade: UUID().uuidString)
                case "invalid": try database(root, corrupt: true)
                case "link":
                    try log(root, conversation)
                    let file = root.appending(path: logs + "transcript_full.jsonl")
                    let other = root.appending(path: "other.jsonl")
                    try FileManager.default.moveItem(at: file, to: other)
                    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: other)
                default: try log(root, #"{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","content":"hidden"}"#)
                }
                let scope = try SourceScope(projects: root)
                let discovery = try provider.discover(provider.probe(scope), in: scope)
                #expect(discovery.chats.isEmpty)
                #expect(!discovery.warnings.isEmpty)
            }
        }
    }

    @Test func staleOrUnsafeDatabaseDoesNotHideReadableLogs() throws {
        try fixture { root in
            try database(root, corrupt: true)
            try log(root, conversation)
            let chat = try capture(root)
            #expect(chat.messages.count == 2)
            #expect(chat.source.first?.name == logs + "transcript_full.jsonl")
            #expect(!chat.omissions.isEmpty)
        }
    }

    private func capture(_ root: URL) throws -> CapturedChat {
        let scope = try SourceScope(projects: root)
        let candidate = try #require(provider.discover(provider.probe(scope), in: scope).chats.first)
        return try provider.capture(candidate, in: scope)
    }
}

private func fixture(_ body: (URL) throws -> Void) throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    try body(root)
}

private func log(_ root: URL, _ content: String, full: Bool = true) throws {
    let directory = root.appending(path: logs)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data(content.utf8).write(to: directory.appending(path: full ? "transcript_full.jsonl" : "transcript.jsonl"))
}

private func database(_ root: URL, cascade: String = id, child: Bool = false, corrupt: Bool = false,
                      prompt: String = "Find the café") throws {
    let folder = root.appending(path: "conversations")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var handle: OpaquePointer?
    let original = root.appending(path: "writer.db")
    guard sqlite3_open(original.path, &handle) == SQLITE_OK else { throw BackupError.unsafeFile }
    defer { sqlite3_close(handle) }
    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw BackupError.unsafeFile }
    }
    func payload(_ type: UInt8, _ text: String) -> String {
        if corrupt { return "080E20039A01FFFFFFFFFFFFFFFFFFFF" }
        let content = Array(text.utf8)
        let nested: [UInt8] = [type == 14 ? 18 : 10, UInt8(content.count)] + content
        let bytes: [UInt8] = [8, type, 32, 3, type == 14 ? 154 : 162, 1, UInt8(nested.count)] + nested
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
    try execute("""
        PRAGMA journal_mode=WAL;
        PRAGMA wal_autocheckpoint=0;
        CREATE TABLE trajectory_meta(trajectory_id TEXT, cascade_id TEXT);
        INSERT INTO trajectory_meta VALUES ('\(UUID())','\(cascade)');
        CREATE TABLE steps(idx INTEGER PRIMARY KEY, step_type INTEGER, status INTEGER, step_format INTEGER,
                           has_subtrajectory INTEGER, step_payload BLOB);
        INSERT INTO steps VALUES(0,14,3,0,0,X'\(payload(14, prompt))');
        PRAGMA wal_checkpoint(TRUNCATE);
        INSERT INTO steps VALUES(3,15,3,0,\(child ? 1 : 0),X'\(payload(15, "Across the street."))');
        """)
    for suffix in ["", "-wal"] {
        try FileManager.default.copyItem(at: URL(fileURLWithPath: original.path + suffix),
                                        to: folder.appending(path: id + ".db" + suffix))
    }
}
