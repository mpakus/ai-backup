import BackupCore
import Foundation
import Testing

@Suite struct ProviderContractTests {
    @Test func recognizesEmptyAndBackupOnlyDestinationsWithoutMistakingAProfileForOne() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let reader = try SnapshotReader(root: root)
        #expect(try reader.isEmptyOrBackupOnly())
        try Data().write(to: root.appending(path: ".DS_Store"))
        try Data().write(to: root.appending(path: "last.aibackup"))
        try Data().write(to: root.appending(path: BackupVault.filename))
        #expect(try reader.isEmptyOrBackupOnly())
        try FileManager.default.createDirectory(at: root.appending(path: "archived_sessions"), withIntermediateDirectories: false)
        #expect(try !reader.isEmptyOrBackupOnly())
    }

    @Test func rescanNeverExpandsSelectionOrKeepsMissingChats() throws {
        let stamp = try SnapshotReader(root: FileManager.default.temporaryDirectory).directoryFingerprint()
        let discovery = Discovery(chats: ["old", "new"].map {
            ChatCandidate(file: "database", fingerprint: stamp, nativeID: $0,
                          project: "Demo", title: $0, selectionID: $0)
        })
        #expect(discovery.selection(preserving: nil) == ["old", "new"])
        #expect(discovery.selection(preserving: ["old", "removed"]) == ["old"])
        #expect(discovery.selection(preserving: []) == [])
    }

    @Test func registryRejectsDuplicateProviderIDs() throws {
        let one = FixtureProvider(id: "same")
        let two = FixtureProvider(id: "same")
        #expect(throws: (any Error).self) { try ProviderRegistry([one, two]) }
        let registry = try ProviderRegistry([one])
        #expect(registry.provider(id: "same")?.id == "same")
        #expect(registry.provider(id: "unknown") == nil)
    }

    @Test func snapshotDoesNotFollowLinksOrGoAboveTheRoot() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let root = base.appending(path: "projects")
        let outside = base.appending(path: "other")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        try Data("secret".utf8).write(to: outside.appending(path: "source.jsonl"))
        let unicodeName = "\u{0301}source.jsonl"
        try Data("outside".utf8).write(to: outside.appending(path: unicodeName))
        try Data("inside".utf8).write(to: root.appending(path: unicodeName))
        try FileManager.default.createSymbolicLink(at: root.appending(path: "link"), withDestinationURL: outside)
        let reader = try SnapshotReader(root: root)
        #expect(try reader.read(unicodeName, limit: 1024) == Data("inside".utf8))
        for path in ["link/source.jsonl", "link/" + unicodeName, "../other/source.jsonl", outside.appending(path: "source.jsonl").path] {
            #expect(throws: (any Error).self) { try reader.read(path, limit: 1024) }
        }
    }

    @Test func largeProfilesUseASeparateBoundedOriginalFileBudget() throws {
        let reader = try SnapshotReader(root: FileManager.default.temporaryDirectory)
        let stamp = try reader.directoryFingerprint()
        let candidates = (0..<49).map { ChatCandidate(file: "\($0)", fingerprint: stamp, nativeID: "\($0)",
                                                    project: "Demo", title: "Fixture") }
        let data = Data(repeating: 0, count: 16 * 1024 * 1024)
        let result = try Selection.capture(candidates, warnings: []) { chat in
            CapturedChat(providerID: "fixture", nativeID: chat.nativeID, project: chat.project,
                         title: chat.title, archived: false, messages: [ChatMessage(role: .user, text: "Hi")],
                         source: [SourceEntry(name: chat.file, bytes: data)], omissions: [])
        }
        #expect(result.chats.count == 48)
        #expect(result.skipped.count == 1)
    }

    private struct FixtureProvider: ChatProvider {
        let id: String
        var name: String { id }
        func probe(_ scope: SourceScope) throws -> SourceLayout { throw BackupError.unsupported }
        func discover(_ layout: SourceLayout, in scope: SourceScope) throws -> Discovery { throw BackupError.unsupported }
        func capture(_ chat: ChatCandidate, in scope: SourceScope) throws -> CapturedChat { throw BackupError.unsupported }
    }
}
