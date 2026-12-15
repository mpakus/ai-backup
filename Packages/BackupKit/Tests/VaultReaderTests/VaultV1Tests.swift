@testable import BackupCore
import Foundation
import Testing
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

// Encrypted known-answer records produced by the 0.3.0 writer. No live profile or database.
struct Vector: Decodable {
    let header: Data
    let objects: [[Data]]
    let versions: [[Data]]
    let sourceSHA256: String
    let messageSHA256: [String]

    static func load() throws -> Self {
        let url = try #require(Bundle.module.url(forResource: "v1", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    func populate(_ file: URL) throws {
        try Data().write(to: file, options: .withoutOverwriting)
        let db = try VaultDatabase(file, writable: true)
        try db.run("CREATE TABLE header (body BLOB NOT NULL)")
        try db.run("INSERT INTO header VALUES (?)", [header])
        try db.run("CREATE TABLE objects (id BLOB PRIMARY KEY, body BLOB NOT NULL)")
        for record in objects { try db.run("INSERT INTO objects VALUES (?,?)", record) }
        try db.run("CREATE TABLE versions (id BLOB PRIMARY KEY, summary BLOB NOT NULL, body BLOB NOT NULL)")
        for record in versions { try db.run("INSERT INTO versions VALUES (?,?,?)", record) }
    }
}

private func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

@Test func readsFrozenMacVaultV1() throws {
    let fixture = try Vector.load()
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try fixture.populate(file)
    let original = try Data(contentsOf: file)
    let key = try BackupVault.unlock(file, password: String(repeating: "🧰", count: 6))
    let history = try BackupVault.history(in: file, key: key)
    let expected = vaultFixtureSnapshots()
    #expect(history.damaged == 0)
    #expect(history.versions.map(\.id) == expected.reversed().map(\.id))
    #expect(history.versions.map(\.newChunks) == [1, 5])
    #expect(history.versions.map(\.partial) == [true, false])
    for (index, snapshot) in expected.enumerated() {
        let decoded = try BackupVault.read(file, id: snapshot.id, key: key)
        #expect(decoded == snapshot)
        let entries = try Manifest.encode(decoded)
        for (i, chat) in decoded.chats.enumerated() {
            let path = "chats/\(chat.id.uuidString.lowercased())/messages.jsonl"
            let payload = try #require(entries[path])
            #expect(digest(payload) == fixture.messageSHA256[index == 0 && i == 0 ? 0 : i + 1])
        }
        #expect(digest(try #require(decoded.chats.first?.source.first?.bytes)) == fixture.sourceSHA256)
    }
    #expect(try Data(contentsOf: file) == original)
}

func vaultFixtureSnapshots() -> [BackupSnapshot] {
    let providers = ["claude-code", "codex", "cursor", "antigravity"]
    return [1, 2].map { version in
        let chats = providers.enumerated().map { i, provider in
            CapturedChat(id: UUID(uuidString: "aaaaaaaa-0000-0000-0000-00000000000\(i)")!,
                         providerID: provider, nativeID: "fixture-\(i)", project: "Demo", title: "Chat \(i)",
                         archived: i == 2,
                         messages: [ChatMessage(role: .user, text: "Café ☕\nAgain"),
                                    ChatMessage(role: .user, text: "Café ☕\nAgain"),
                                    ChatMessage(role: .assistant, text: version == 1 && i == 0 ? "First version only" : "Reply \(i)")],
                         source: i == 0 ? [SourceEntry(name: "synthetic.bin", bytes: Data([0, 10, 127, 255]))] : [],
                         omissions: version == 2 && i == 3 ? ["Missing image"] : [],
                         forkedFromID: i == 1 ? "unselected-parent" : nil)
        }
        return BackupSnapshot(id: UUID(uuidString: "bbbbbbbb-0000-0000-0000-00000000000\(version)")!,
                              createdAt: Date(timeIntervalSinceReferenceDate: 800_000_000 + Double(version)),
                              chats: chats, skipped: version == 2 ? ["Skipped fixture"] : [],
                              warnings: version == 2 ? ["Partial fixture"] : [])
    }
}
