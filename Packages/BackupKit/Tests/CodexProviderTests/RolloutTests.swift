import BackupCore
import CodexProvider
import Foundation
import Testing
import libzstd

private let first = "01a260b7-6f57-76a2-b99e-d759699d1bf8"
private let second = "01a260b7-6f57-76a2-b99e-d759699d1bf9"
private let active = "sessions/2026/12/10/rollout-2026-12-10T10-09-24-\(first).jsonl"
private let archived = "archived_sessions/rollout-2026-12-10T10-12-00-\(second).jsonl.zst"
private let legacy = """
{"type":"session_meta","payload":{"id":"\(first)","cwd":"/demo/Checkout"}}
{"type":"response_item","payload":{"type":"message","role":"developer","content":[{"type":"input_text","text":"HIDDEN"}]}}
{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Hello"}]}}
{"type":"event_msg","payload":{"type":"user_message","message":"Hello"}}
{"type":"event_msg","payload":{"type":"agent_message","message":"café ☕️"}}
{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"café ☕️"}]}}
{"type":"event_msg","payload":{"type":"task_complete","last_agent_message":"café ☕️"}}
"""
private let current = """
{"ordinal":0,"type":"session_meta","payload":{"id":"\(second)","cwd":"/demo/Checkout","forked_from_id":"\(first)","history_mode":"paginated"}}
{"ordinal":1,"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>INJECTED</environment_context>"}]}}
{"ordinal":2,"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Repeat"}]}}
{"ordinal":3,"type":"event_msg","payload":{"type":"item_completed","item":{"type":"UserMessage","id":"a","content":[{"type":"text","text":"Repeat"}]}}}
{"ordinal":4,"type":"event_msg","payload":{"type":"item_completed","item":{"type":"AgentMessage","id":"b","content":[{"type":"Text","text":"Repeat"}]}}}
{"ordinal":5,"type":"event_msg","payload":{"type":"item_completed","item":{"type":"AgentMessage","id":"c","content":[{"type":"Text","text":"FINAL\\nmarker"}]}}}
{"ordinal":6,"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"FINAL\\nmarker"}]}}
"""

@Suite struct RolloutTests {
    private let provider = CodexProvider()

    @Test func scheduledSubsetNeverExpandsAndReportsMissingSelections() throws {
        try withProfile { root in
            try write(Data(legacy.utf8), root, active)
            let scope = try SourceScope(projects: root)
            let original = try provider.discover(provider.probe(scope), in: scope)
            let job = BackupSchedule(providerID: provider.id, cadence: .daily, selected: original.chats)
            let encoded = try JSONEncoder().encode(job)
            #expect(!encoded.contains(Data(first.utf8)))
            try write(compress(current), root, archived)
            let both = try provider.discover(provider.probe(scope), in: scope)
            let limited = try job.capture(using: provider, in: scope)
            #expect(limited.chats.map(\.nativeID) == [first])
            let all = BackupSchedule(providerID: provider.id, cadence: .daily, selected: nil)
            #expect(try all.capture(using: provider, in: scope).chats.count == 2)
            try FileManager.default.removeItem(at: root.appending(path: active))
            #expect(throws: BackupError.noMessages) { try job.capture(using: provider, in: scope) }
            let subset = BackupSchedule(providerID: provider.id, cadence: .daily, selected: both.chats)
            let result = try subset.capture(using: provider, in: scope)
            #expect(result.isPartial)
            #expect(result.warnings.contains { $0.contains("scheduled") })
        }
    }

    @Test func scheduledCodexRescanReusesAllPayloads() throws {
        try withProfile { root in
            try write(Data(legacy.utf8), root, active)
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

    @Test func restoresPlainAndCompressedChatsOfflineWithoutProfileSecrets() throws {
        try withProfile { root in
            let compressed = try compress(current)
            try write(Data(legacy.utf8), root, active)
            try write(compressed, root, archived)
            let index = """
            {"id":"\(first)","thread_name":"Stale title"}
            {"id":"\(first)","thread_name":"Checkout"}
            {"id":"\(UUID())","thread_name":"UNRELATED"}
            """
            try write(Data(index.utf8), root, "session_index.jsonl")
            for file in ["auth.json", "config.toml", "state_5.sqlite", "history.jsonl", "sessions/credentials.jsonl"] {
                try write(Data("UNRELATED".utf8), root, file)
            }
            let scope = try SourceScope(projects: root)
            let discovery = try provider.discover(provider.probe(scope), in: scope)
            #expect(discovery.chats.count == 2)
            #expect(discovery.warnings.isEmpty)
            let snapshot = try Selection.capture(discovery.chats, using: provider, in: scope)
            #expect(!snapshot.isPartial)
            let url = root.deletingLastPathComponent().appending(path: "backup.aibackup")
            try ArchiveWriter.write(snapshot, to: url, password: "Codex fixture passphrase")
            try FileManager.default.removeItem(at: root)
            let result = try ArchiveReader.read(from: url, password: "Codex fixture passphrase")
            let parent = try #require(result.chats.first { !$0.archived })
            #expect(parent.providerID == "codex")
            #expect(parent.title == "Checkout")
            #expect(parent.project == "/demo/Checkout")
            #expect(parent.messages.map(\.text) == ["Hello", "café ☕️"])
            #expect(parent.source.map(\.bytes) == [Data(legacy.utf8)])
            let fork = try #require(result.chats.first { $0.archived })
            #expect(fork.nativeID == second)
            #expect(fork.forkedFromID == first)
            #expect(fork.title == "Repeat")
            #expect(fork.source.map(\.bytes) == [compressed])
            #expect(fork.messages.map(\.role) == [.user, .assistant, .assistant])
            #expect(fork.messages.map(\.text) == ["Repeat", "Repeat", "FINAL\nmarker"])
            #expect(MarkdownExport.render(fork).contains("FINAL\nmarker"))
        }
    }

    @Test func damagedAndChangedSourcesCannotSilentlySucceed() throws {
        try withProfile { root in
            try write(Data(legacy.utf8), root, active)
            try write(try compress(current).dropLast(2), root, archived)
            let scope = try SourceScope(projects: root)
            let discovery = try provider.discover(provider.probe(scope), in: scope)
            try write(Data(legacy.utf8), root, active)
            let result = try Selection.capture(discovery.chats, using: provider, in: scope, warnings: discovery.warnings)
            #expect(result.chats.isEmpty)
            #expect(result.skipped.count + result.warnings.count == 2)
        }
    }

    @Test func selectingOnlyAForkReportsTheMissingParent() throws {
        try withProfile { root in
            try write(Data(legacy.utf8), root, active)
            try write(try compress(current), root, archived)
            let scope = try SourceScope(projects: root)
            let discovery = try provider.discover(provider.probe(scope), in: scope)
            let result = try Selection.capture(discovery.chats.filter(\.archived), using: provider, in: scope)
            #expect(result.chats.count == 1)
            #expect(result.warnings.contains { $0.contains(first) })
        }
    }

    @Test func rescanPreservesSelectedPlainFileWhenIdenticalCompressedCopyAppears() throws {
        try withProfile { root in
            try write(Data(legacy.utf8), root, active)
            let scope = try SourceScope(projects: root)
            let before = try provider.discover(provider.probe(scope), in: scope)
            let job = BackupSchedule(providerID: provider.id, cadence: .daily, selected: before.chats)
            try write(try compress(legacy), root, active + ".zst")
            try write(try compress(current), root, archived)
            let after = try provider.discover(provider.probe(scope), in: scope)
            #expect(after.selection(preserving: [active]) == [active + ".zst"])
            #expect(after.selection(preserving: []).isEmpty)
            let captured = try job.capture(using: provider, in: scope)
            #expect(captured.chats.map(\.nativeID) == [first])
            #expect(!captured.isPartial)
            try FileManager.default.removeItem(at: root.appending(path: active))
            #expect(throws: BackupError.noMessages) { try job.capture(using: provider, in: scope) }
        }
    }

    @Test func fixedScheduleDisclosesADivergentCodexCopyAfterOfflineRecovery() throws {
        try withProfile { root in
            try write(Data(legacy.utf8), root, active)
            try write(try compress(legacy), root, active + ".zst")
            let scope = try SourceScope(projects: root)
            let found = try provider.discover(provider.probe(scope), in: scope)
            let job = BackupSchedule(providerID: provider.id, cadence: .daily, selected: found.chats)
            #expect(try !job.capture(using: provider, in: scope).isPartial)
            let extra = "\n" + #"{"type":"event_msg","payload":{"type":"agent_message","message":"New answer"}}"#
            try write(Data((legacy + extra).utf8), root, active)
            let result = try job.capture(using: provider, in: scope)
            #expect(result.chats.count == 1)
            #expect(result.chats.first?.source.first?.name == active + ".zst")
            #expect(result.isPartial)
            let file = root.deletingLastPathComponent().appending(path: "changes.aivault")
            let password = "synthetic test password"
            _ = try BackupVault.create(result, at: file, password: password)
            try FileManager.default.removeItem(at: root)
            let key = try BackupVault.unlock(file, password: password)
            let opened = try BackupVault.read(file, id: result.id, key: key)
            #expect(opened.captureNotes.contains { $0.contains("compressed") && $0.contains("plain") })
        }
    }

    @Test func rejectsWhitespaceOnlyCodexHistory() throws {
        try withProfile { root in
            let body = """
            {"type":"session_meta","payload":{"id":"\(first)"}}
            {"type":"event_msg","payload":{"type":"user_message","message":"   "}}
            """
            try write(Data(body.utf8), root, active)
            let scope = try SourceScope(projects: root)
            let chat = try #require(provider.discover(provider.probe(scope), in: scope).chats.first)
            #expect(throws: BackupError.noMessages) { try provider.capture(chat, in: scope) }
        }
    }

    @Test func preservesDivergentCopiesAndDeduplicatesIdenticalRepresentations() throws {
        try withProfile { root in
            try write(Data(legacy.utf8), root, active)
            try write(try compress(legacy), root, active + ".zst")
            let scope = try SourceScope(projects: root)
            let discovery = try provider.discover(provider.probe(scope), in: scope)
            #expect(discovery.chats.count == 1)
            let extra = "\n" + #"{"type":"event_msg","payload":{"type":"agent_message","message":"New answer"}}"#
            try write(Data((legacy + extra).utf8), root, active)
            let changed = try provider.discover(provider.probe(scope), in: scope)
            #expect(changed.chats.count == 2)
            #expect(Set(changed.chats.map(\.title)).count == 2)
            let result = try Selection.capture(changed.chats, using: provider, in: scope)
            #expect(result.chats.map(\.messages.count).sorted() == [2, 3])
        }
    }

    @Test func reportsGapsAndPreservesResponseOnlyMessagesAcrossFrames() throws {
        try withProfile { root in
            let text = String(repeating: "λ", count: 80_000)
            let input = """
            {"type":"session_meta","payload":{"id":"\(second)","cwd":"/demo"}}
            {"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Question"},{"type":"input_image","image_url":"file:///never-read"}]}}
            {"type":"unknown_record","payload":{}}
            {"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"\(text)"}]}}
            {truncated
            """
            let data = try compress(String(input.prefix(100))) + compress(String(input.dropFirst(100)))
            try write(data, root, archived)
            let scope = try SourceScope(projects: root)
            let candidate = try #require(provider.discover(provider.probe(scope), in: scope).chats.first)
            let chat = try provider.capture(candidate, in: scope)
            #expect(chat.messages.map(\.text) == ["Question", text])
            #expect(chat.omissions.count >= 3)
            #expect(chat.source.map(\.bytes) == [data])
        }
    }

    @Test func rejectsUnknownFoldersLinksAndWrongIdentities() throws {
        try withProfile { root in
            let scope = try SourceScope(projects: root)
            #expect(throws: BackupError.unsupported) { try provider.probe(scope) }
            try write(Data(current.utf8), root, active)
            let folder = root.appending(path: "archived_sessions")
            try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: root.appending(path: "sessions"))
            let discovery = try provider.discover(provider.probe(scope), in: scope)
            #expect(discovery.chats.isEmpty)
            #expect(discovery.warnings.count >= 2)
        }
    }

    @Test func aLinkedPlainCopyCannotHideAValidCompressedChat() throws {
        try withProfile { root in
            try write(try compress(legacy), root, active + ".zst")
            try FileManager.default.createSymbolicLink(at: root.appending(path: active),
                                                       withDestinationURL: root.appending(path: "auth.json"))
            let scope = try SourceScope(projects: root)
            let result = try provider.discover(provider.probe(scope), in: scope)
            #expect(result.chats.count == 1)
            #expect(!result.warnings.isEmpty)
        }
    }

    @Test func subagentRollbackAndRevertKeepTheStableThreadIdentity() throws {
        try withProfile { root in
            let body = """
            {"type":"session_meta","payload":{"id":"\(first)","cwd":"/demo","source":{"subagent":{"thread_spawn":{"parent_thread_id":"\(second)"}}}}}
            {"type":"event_msg","payload":{"type":"user_message","message":"Question"}}
            {"type":"event_msg","payload":{"type":"agent_message","message":"Answer"}}
            {"type":"event_msg","payload":{"type":"user_message","message":"Discarded"}}
            {"type":"event_msg","payload":{"type":"thread_rolled_back","num_turns":1}}
            {"type":"event_msg","payload":{"type":"user_message","message":"Replacement"}}
            """
            let reverted = String(active.dropLast(6)) + "_\(UUID().uuidString).jsonl"
            try write(Data(body.utf8), root, reverted)
            let scope = try SourceScope(projects: root)
            let chat = try #require(provider.discover(provider.probe(scope), in: scope).chats.first)
            let result = try provider.capture(chat, in: scope)
            #expect(result.nativeID == first)
            #expect(result.parentNativeID == second)
            #expect(result.messages.map(\.text) == ["Question", "Answer", "Replacement"])
        }
    }

    @Test func copiedForkMetadataCannotReplaceTheChildIdentity() throws {
        try withProfile { root in
            let header = #"{"type":"session_meta","payload":{"id":"\#(second)","cwd":"/demo/Child","forked_from_id":"\#(first)"}}"#
            try write(try compress(header + "\n" + legacy), root, archived)
            let scope = try SourceScope(projects: root)
            let chat = try #require(provider.discover(provider.probe(scope), in: scope).chats.first)
            let result = try provider.capture(chat, in: scope)
            #expect(result.nativeID == second)
            #expect(result.project == "/demo/Child")
            #expect(result.forkedFromID == first)
            #expect(result.messages.map(\.text) == ["Hello", "café ☕️"])
        }
    }

    @Test func mergesMirrorsWithoutLosingRepeatedCommentsOrFinalAnswers() throws {
        try withProfile { root in
            let body = """
            {"type":"session_meta","payload":{"id":"\(first)"}}
            {"type":"event_msg","payload":{"type":"user_message","message":"Start"}}
            {"type":"event_msg","payload":{"type":"agent_message","message":"Progress"}}
            {"type":"event_msg","payload":{"type":"item_completed","item":{"type":"AgentMessage","content":[{"type":"Text","text":"Progress"}]}}}
            {"type":"event_msg","payload":{"type":"agent_message","message":"Progress"}}
            {"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Final answer"}]}}
            {"type":"event_msg","payload":{"type":"task_complete","last_agent_message":"Final answer"}}
            {"type":"event_msg","payload":{"type":"task_started"}}
            {"type":"event_msg","payload":{"type":"user_message","message":"Continue"}}
            {"type":"event_msg","payload":{"type":"task_complete","last_agent_message":"Only surviving reply"}}
            """
            try write(Data(body.utf8), root, active)
            let scope = try SourceScope(projects: root)
            let chat = try #require(provider.discover(provider.probe(scope), in: scope).chats.first)
            let result = try provider.capture(chat, in: scope)
            #expect(result.messages.map(\.text) == ["Start", "Progress", "Progress", "Final answer",
                                                    "Continue", "Only surviving reply"])
        }
    }
}

private func withProfile(_ body: (URL) throws -> Void) throws {
    let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: base) }
    let root = base.appending(path: ".codex")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try body(root)
}

private func write(_ data: Data, _ root: URL, _ path: String) throws {
    let file = root.appending(path: path)
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: file, options: .atomic)
}

private func compress(_ text: String) throws -> Data {
    let data = Data(text.utf8)
    var buffer = Data(count: ZSTD_compressBound(data.count))
    let size = buffer.withUnsafeMutableBytes { output in
        data.withUnsafeBytes { input in
            ZSTD_compress(output.baseAddress, output.count, input.baseAddress, input.count, 1)
        }
    }
    guard ZSTD_isError(size) == 0 else { throw BackupError.unsupported }
    return buffer.prefix(size)
}
