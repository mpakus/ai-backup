import BackupCore
import ClaudeCodeProvider
import Foundation
import Testing

private let session = "d851626f-f497-4a5d-b02d-c80735624b60"
private let project = "-Users-demo-Checkout"
private let transcript = project + "/" + session + ".jsonl"
private let messages = """
{"sessionId":"\(session)","type":"user","message":{"role":"user","content":"Where is the café?"}}
{"sessionId":"\(session)","type":"assistant","message":{"role":"assistant","content":[{"type":"thinking","thinking":"HIDDEN"},{"type":"text","text":"final marker\\n```sh\\npwd\\n```"},{"type":"tool_use","id":"tool1","name":"Bash"}]}}
{"sessionId":"\(session)","type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"tool1","content":"<persisted-output>Full output saved to: /fixture/tool-results/tool1.txt</persisted-output>"}]}}
""" + "\n"

@Suite struct DesktopTests {
    @Test func scheduledClaudeCodeRescanReusesAllPayloads() throws {
        try withFixture { projects, desktop in
            let source = ClaudeCodeProvider()
            let job = BackupSchedule(providerID: source.id, cadence: .daily, selected: nil)
            let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: file) }
            let password = "synthetic test password"
            let first = try job.capture(using: source, in: SourceScope(projects: projects, desktop: desktop))
            _ = try BackupVault.append(first, to: file, password: password)
            let key = try BackupVault.unlock(file, password: password)
            let next = try job.capture(using: source, in: SourceScope(projects: projects, desktop: desktop))
            let version = try BackupVault.append(next, to: file, key: key)
            #expect(version.newChunks == 0)
            #expect(version.reusedChunks > 0)
            #expect(try BackupVault.read(file, id: first.id, key: key) == first)
            #expect(try BackupVault.read(file, id: next.id, key: key) == next)
        }
    }

    @Test func profileRootUsesOnlyProjectsAndKeepsDesktopMatches() throws {
        try withFixture { projects, desktop in
            let profile = projects.deletingLastPathComponent()
            try write("private", to: profile.appending(path: "settings.json"))
            try write(messages, to: profile.appending(path: "other/" + transcript))
            let scope = try SourceScope(projects: profile, desktop: desktop)
            let provider = ClaudeCodeProvider()
            let discovery = try provider.discover(provider.probe(scope), in: scope)
            #expect(discovery.chats.count == 1)
            let captured = try provider.capture(#require(discovery.chats.first), in: scope)
            #expect(captured.title == "Checkout investigation")
            #expect(captured.source.map(\.name) == ["transcript.jsonl", "subagents/agent-fixture.jsonl", "tool-results/tool1.txt"])
        }
    }

    @Test func profileRootRejectsLinkedProjects() throws {
        try withFixture { projects, desktop in
            try FileManager.default.createSymbolicLink(at: desktop.appending(path: "projects"), withDestinationURL: projects)
            let scope = try SourceScope(projects: desktop)
            let provider = ClaudeCodeProvider()
            #expect(throws: (any Error).self) { try provider.discover(provider.probe(scope), in: scope) }
        }
    }

    @Test func missingOptionalDesktopStillAllowsProjectBackupWithWarning() throws {
        try withFixture { projects, desktop in
            try FileManager.default.removeItem(at: desktop)
            let scope = try SourceScope(projects: projects, desktop: desktop)
            let provider = ClaudeCodeProvider()
            let discovery = try provider.discover(provider.probe(scope), in: scope)
            #expect(discovery.warnings.contains { $0.contains("Desktop") })
            let snapshot = try Selection.capture(discovery.chats, using: provider, in: scope, warnings: discovery.warnings)
            #expect(snapshot.chats.count == 1)
            #expect(snapshot.isPartial)
        }
    }

    @Test func whitespaceAndToolsAloneAreNotReadableConversation() throws {
        try withFixture { projects, _ in
            let empty = """
            {"sessionId":"\(session)","type":"user","message":{"role":"user","content":"  "}}
            {"sessionId":"\(session)","type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"\\n"}]}}
            {"sessionId":"\(session)","type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"output"}]}}
            """
            try write(empty, to: projects.appending(path: transcript))
            let scope = try SourceScope(projects: projects)
            let provider = ClaudeCodeProvider()
            let chat = try #require(provider.discover(provider.probe(scope), in: scope).chats.first)
            #expect(throws: BackupError.noMessages) { try provider.capture(chat, in: scope) }
        }
    }

    @Test func joinsDesktopMetadataAndCapturesOnlySelectedSession() throws {
        try withFixture { projects, desktop in
            let provider = ClaudeCodeProvider()
            let scope = try SourceScope(projects: projects, desktop: desktop)
            let discovery = try provider.discover(provider.probe(scope), in: scope)
            let chat = try #require(discovery.chats.first)
            #expect(discovery.chats.count == 1)
            #expect(chat.title == "Checkout investigation")
            #expect(chat.archived)
            let captured = try provider.capture(chat, in: scope)
            #expect(captured.messages.map(\.role) == [.user, .assistant, .tool])
            #expect(captured.messages[1].text.contains("final marker"))
            #expect(!captured.messages.contains { $0.text.contains("HIDDEN") })
            #expect(captured.source.contains { $0.name == "transcript.jsonl" && $0.bytes == Data(messages.utf8) })
            #expect(captured.source.contains { $0.name == "subagents/agent-fixture.jsonl" })
            #expect(captured.source.contains { $0.name == "tool-results/tool1.txt" })
        }
    }

    @Test func unreadableAndReplacedSelectionsAreReported() throws {
        try withFixture { projects, desktop in
            let scope = try SourceScope(projects: projects, desktop: desktop)
            let provider = ClaudeCodeProvider()
            let candidate = try #require(provider.discover(provider.probe(scope), in: scope).chats.first)
            let source = projects.appending(path: transcript)
            try Data(messages.utf8).write(to: source, options: .atomic)
            let result = try Selection.capture([candidate], using: provider, in: scope)
            #expect(result.chats.isEmpty)
            #expect(result.skipped.count == 1)
        }
    }

    @Test func detectsChangedCompanionsAfterSelectionWithOrWithoutDesktopTitles() throws {
        try withFixture { projects, desktop in
            let provider = ClaudeCodeProvider()
            let group = projects.appending(path: project + "/" + session)
            for metadata in [desktop, nil] {
                let scope = try SourceScope(projects: projects, desktop: metadata)
                let chat = try #require(provider.discover(provider.probe(scope), in: scope).chats.first)
                let tool = group.appending(path: "tool-results/tool1.txt")
                try write("replacement output", to: tool)
                let captured = try Selection.capture([chat], using: provider, in: scope)
                #expect(captured.chats.isEmpty)
                #expect(captured.skipped.count == 1)
                let rescanned = try #require(provider.discover(provider.probe(scope), in: scope).chats.first)
                #expect(try provider.capture(rescanned, in: scope).source.contains { $0.bytes == Data("replacement output".utf8) })
                let child = group.appending(path: "subagents/agent-fixture.jsonl")
                try FileManager.default.removeItem(at: child)
                #expect(throws: BackupError.changed) { try provider.capture(rescanned, in: scope) }
                let withoutChild = try #require(provider.discover(provider.probe(scope), in: scope).chats.first)
                try write(messages, to: child)
                #expect(throws: BackupError.changed) { try provider.capture(withoutChild, in: scope) }
            }
        }
    }

    @Test func preservesReadableLinesAndDisclosesOmissions() throws {
        try withFixture { projects, desktop in
            try (messages + "{truncated\n").write(to: projects.appending(path: transcript), atomically: true, encoding: .utf8)
            try FileManager.default.removeItem(at: projects.appending(path: project + "/" + session + "/tool-results/tool1.txt"))
            let scope = try SourceScope(projects: projects, desktop: desktop)
            let provider = ClaudeCodeProvider()
            let candidate = try #require(provider.discover(provider.probe(scope), in: scope).chats.first)
            let record = try provider.capture(candidate, in: scope)
            #expect(record.messages.count == 3)
            #expect(record.omissions.contains { $0.contains("line 4") })
            #expect(record.omissions.contains { $0.contains("tool1.txt") })
        }
    }

    @Test func sameSessionIDInDifferentProjectsStaysSeparate() throws {
        try withFixture { projects, _ in
            let other = "-Users-demo-Other/" + session + ".jsonl"
            try write(messages, to: projects.appending(path: other))
            let scope = try SourceScope(projects: projects)
            let provider = ClaudeCodeProvider()
            let discovery = try provider.discover(provider.probe(scope), in: scope)
            #expect(discovery.chats.count == 2)
            #expect(Set(discovery.chats.map(\.id)).count == 2)
        }
    }

    @Test func reportsAnOpeningPromptMissingFromMessageHistory() throws {
        try withFixture { projects, _ in
            let transcriptURL = projects.appending(path: transcript)
            let sparse = """
            {"sessionId":"\(session)","type":"assistant","message":{"role":"assistant","content":"First recorded answer"}}
            {"sessionId":"\(session)","type":"last-prompt","lastPrompt":"Metadata-only prompt"}
            {"sessionId":"\(session)","type":"user","message":{"role":"user","content":"Recorded follow-up"}}
            """
            try sparse.write(to: transcriptURL, atomically: true, encoding: .utf8)
            let scope = try SourceScope(projects: projects)
            let provider = ClaudeCodeProvider()
            let candidate = try #require(provider.discover(provider.probe(scope), in: scope).chats.first)
            let record = try provider.capture(candidate, in: scope)
            #expect(record.messages.map(\.text) == ["First recorded answer", "Recorded follow-up"])
            #expect(record.omissions == ["The transcript starts with an assistant answer. The opening user turn may be missing."])
        }
    }

    @Test func selectedDesktopChatRoundTripsThroughEncryptedBackupAndMarkdown() throws {
        try withFixture { projects, desktop in
            let scope = try SourceScope(projects: projects, desktop: desktop)
            let provider = ClaudeCodeProvider()
            let discovery = try provider.discover(provider.probe(scope), in: scope)
            let snapshot = try Selection.capture(discovery.chats, using: provider, in: scope, warnings: discovery.warnings)
            #expect(!snapshot.isPartial)
            let archive = projects.deletingLastPathComponent().appending(path: "backup.aibackup")
            let password = "synthetic desktop fixture password"
            try ArchiveWriter.write(snapshot, to: archive, password: password)
            try FileManager.default.removeItem(at: projects)
            try FileManager.default.removeItem(at: desktop)
            let recovered = try ArchiveReader.read(from: archive, password: password)
            let chat = try #require(recovered.chats.first)
            #expect(chat.archived)
            #expect(chat.source.count == 3)
            let markdown = archive.deletingLastPathComponent().appending(path: "chat.md")
            try MarkdownExport.write(chat, to: markdown)
            let text = try String(contentsOf: markdown, encoding: .utf8)
            #expect(text.contains("café?"))
            #expect(text.contains("final marker"))
            #expect(!text.contains("HIDDEN"))
            #expect(throws: BackupError.exists) { try MarkdownExport.write(chat, to: markdown) }
        }
    }
}

private func withFixture(_ body: (URL, URL) throws -> Void) throws {
    let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: base) }
    let projects = base.appending(path: "projects")
    let desktop = base.appending(path: "claude-code-sessions")
    try write(messages, to: projects.appending(path: transcript))
    try write(messages, to: projects.appending(path: project + "/" + session + "/subagents/agent-fixture.jsonl"))
    try write("fixture output", to: projects.appending(path: project + "/" + session + "/tool-results/tool1.txt"))
    try write("unrelated credential", to: projects.appending(path: project + "/" + session + "/settings.json"))
    try write("""
    {"sessionId":"desktop-fixture","cliSessionId":"\(session)","cwd":"/Users/demo/Checkout","title":"Checkout investigation","isArchived":true}
    """, to: desktop.appending(path: "account/profile/desktop-fixture.json"))
    try write("""
    {"title":"Ordinary Claude chat"}
    """, to: desktop.appending(path: "account/profile/ordinary.json"))
    try body(projects, desktop)
}

private func write(_ text: String, to file: URL) throws {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: file, atomically: true, encoding: .utf8)
}
