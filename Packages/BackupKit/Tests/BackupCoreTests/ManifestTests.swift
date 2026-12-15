@testable import BackupCore
import Foundation
import Testing

@Suite struct ManifestTests {
    private let chat = CapturedChat(providerID: "test", nativeID: "test-id", project: "Sample",
                                    title: "Fixture", archived: false,
                                    messages: [ChatMessage(role: .user, text: "Original marker")],
                                    source: [], omissions: [])

    @Test func rejectsModifiedPayloadAndUndeclaredEntries() throws {
        let entries = try Manifest.encode(BackupSnapshot(chats: [chat]))
        let messagePath = "chats/\(chat.id.uuidString.lowercased())/messages.jsonl"
        var tampered = entries
        tampered[messagePath] = Data("{\"role\":\"user\",\"text\":\"Replaced marker\"}\n".utf8)
        #expect(throws: (any Error).self) { try Manifest.decode(tampered) }
        var extra = entries
        extra["chats/\(UUID().uuidString.lowercased())/messages.jsonl"] = Data("other chat".utf8)
        #expect(throws: (any Error).self) { try Manifest.decode(extra) }
    }

    @Test func rejectsNoncanonicalArchiveNames() {
        let id = chat.id.uuidString.lowercased()
        #expect(Manifest.isAllowedPath("chats/\(id)/messages.jsonl"))
        let invalid = ["Manifest.json", "/manifest.json", "../manifest.json",
                       "chats//\(id)/messages.jsonl", "chats/\(id.uppercased())/messages.jsonl",
                       "chats/\(id)/source/../manifest.json"]
        for path in invalid { #expect(!Manifest.isAllowedPath(path)) }
    }
}
