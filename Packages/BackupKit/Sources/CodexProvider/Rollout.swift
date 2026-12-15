import BackupCore
import Foundation

struct Rollout {
    private typealias Object = [String: Any]
    private var line = Data()
    private var lineNumber = 0
    private var textBytes = 0
    private enum Format { case response, legacy, completed, summary }
    private var occurrences: [ChatMessage: [Format: Int]] = [:]
    private var hasDisplayedPrompt = false
    private var startOrdinal: Int?
    private(set) var id: String?
    private(set) var project = "Unassigned project"
    private(set) var parentID: String?
    private(set) var forkID: String?
    private(set) var messages: [ChatMessage] = []
    private(set) var omissions: [String] = []
    private(set) var source = Data()

    init(path: String, reader: SnapshotReader, expected: FileFingerprint, nativeID: String,
         preview: Bool, hasTitle: Bool = false) throws {
        let bytes = try RolloutStream.read(path, in: reader, expected: expected, preview: preview) { chunk in
            var start = chunk.startIndex
            while start < chunk.endIndex {
                let end = chunk[start...].firstIndex(of: 10) ?? chunk.endIndex
                guard end - start <= 16 * 1024 * 1024 - line.count else { throw BackupError.limit }
                line.append(chunk[start..<end])
                if end == chunk.endIndex { break }
                try processLine()
                if preview, id != nil, hasTitle || hasDisplayedPrompt {
                    return false
                }
                start = end + 1
            }
            return true
        }
        if !line.isEmpty && (!preview || id == nil) { try processLine() }
        guard id == nativeID else { throw BackupError.unsupported }
        source = bytes
    }

    var firstPrompt: String? {
        guard let text = messages.first(where: { $0.role == .user })?.text else { return nil }
        return String(text.prefix(120)).split(whereSeparator: \.isNewline).first.map(String.init)
    }

    private mutating func processLine() throws {
        lineNumber += 1
        guard !line.isEmpty else { return }
        defer { line.removeAll(keepingCapacity: true) }
        try autoreleasepool {
            guard let record = try? JSONSerialization.jsonObject(with: line) as? Object,
                  let type = record["type"] as? String, let payload = record["payload"] as? Object else {
                warn("Unreadable Codex record at line \(lineNumber).")
                return
            }
            if type == "session_meta" {
                // Forks can embed the parent's header after the child's own header.
                if id != nil { return }
                guard lineNumber == 1, let nativeID = Self.uuid(payload["id"]) else { throw BackupError.unsupported }
                id = nativeID
                if let cwd = payload["cwd"] as? String, !cwd.isEmpty { project = String(cwd.prefix(1024)) }
                forkID = Self.uuid(payload["forked_from_id"])
                let subagent = (payload["source"] as? Object)?["subagent"] as? Object
                let spawn = subagent?["thread_spawn"] as? Object
                parentID = Self.uuid(payload["parent_thread_id"]) ?? Self.uuid(spawn?["parent_thread_id"])
                startOrdinal = payload["subagent_history_start_ordinal"] as? Int
                if payload["history_base"] is Object {
                    warn("Earlier history is stored in a separate Codex rollout. This transcript shows the local portion.")
                }
                return
            }
            if let startOrdinal, let ordinal = record["ordinal"] as? Int, ordinal < startOrdinal { return }
            switch type {
            case "event_msg": try event(payload)
            case "response_item":
                guard payload["type"] as? String == "message",
                      let name = payload["role"] as? String, let role = ChatMessage.Role(rawValue: name),
                      role == .user || role == .assistant else { return }
                try appendContent(payload, role: role, format: .response)
            case "turn_context", "compacted", "world_state", "token_usage_record", "retained_context",
                 "dynamic_tools_updated", "security_risk_score", "inter_agent_communication",
                 "inter_agent_communication_metadata": break
            default: warn("Unsupported Codex record at line \(lineNumber) was retained in the original file.")
            }
        }
    }

    private mutating func event(_ payload: Object) throws {
        switch payload["type"] as? String {
        case "task_started", "turn_started", "turn_aborted": occurrences.removeAll()
        case "task_complete", "turn_complete":
            if let answer = payload["last_agent_message"] as? String, !answer.isEmpty {
                try append(answer, role: .assistant, format: .summary)
            }
            occurrences.removeAll()
        case "user_message", "agent_message":
            let role: ChatMessage.Role = payload["type"] as? String == "user_message" ? .user : .assistant
            if ["images", "local_images", "file_ids"].contains(where: { !(payload[$0] as? [Any] ?? []).isEmpty }) {
                warn("An attachment is outside the readable text at line \(lineNumber).")
            }
            try append(payload["message"] as? String, role: role, format: .legacy)
        case "item_completed":
            guard let item = payload["item"] as? Object, let type = item["type"] as? String else {
                warn("Unreadable completed item at line \(lineNumber).")
                return
            }
            if type == "UserMessage" || type == "AgentMessage" {
                try appendContent(item, role: type == "UserMessage" ? .user : .assistant, format: .completed)
            }
        case "thread_rolled_back":
            occurrences.removeAll()
            guard let count = payload["num_turns"] as? Int, count > 0 else {
                warn("Unrecognized rollback at line \(lineNumber).")
                return
            }
            let users = messages.indices.filter { messages[$0].role == .user }
            if count <= users.count { messages.removeSubrange(users[users.count - count]...) }
            else { messages.removeAll(); warn("A rollback references missing history.") }
        default: break
        }
    }

    private mutating func appendContent(_ payload: Object, role: ChatMessage.Role, format: Format) throws {
        let blocks = payload["content"] as? [Object] ?? []
        let texts = blocks.compactMap { block -> String? in
            guard let type = block["type"] as? String,
                  ["input_text", "output_text", "text", "Text"].contains(type) else { return nil }
            return block["text"] as? String
        }
        if texts.count != blocks.count { warn("Nontext content at line \(lineNumber) is outside the readable transcript.") }
        let text = texts.joined(separator: "\n")
        let contextPrefixes = ["<environment_context>", "# AGENTS.md instructions", "<permissions instructions>",
                               "<turn_aborted>", "<subagent_notification>"]
        if format == .response && role == .user && contextPrefixes.contains(where: text.hasPrefix) { return }
        try append(text, role: role, format: format)
    }

    private mutating func append(_ text: String?, role: ChatMessage.Role, format: Format) throws {
        guard let text, !text.isEmpty else {
            warn("Missing message text at line \(lineNumber).")
            return
        }
        if role == .user && format != .response { hasDisplayedPrompt = true }
        let message = ChatMessage(role: role, text: text)
        // A turn may mirror a message in several formats. Keep genuine repeats in each format.
        let prior = occurrences[message]?.values.max() ?? 0
        occurrences[message, default: [:]][format, default: 0] += 1
        guard let count = occurrences[message]?[format], count > prior else { return }
        guard text.utf8.count <= 64 * 1024 * 1024 - textBytes, messages.count < 100_000 else {
            throw BackupError.limit
        }
        textBytes += text.utf8.count
        messages.append(message)
    }

    private mutating func warn(_ note: String) {
        if omissions.count < 30 { omissions.append(note) }
        else if omissions.count == 30 { omissions.append("Additional Codex warnings were omitted.") }
    }

    private static func uuid(_ value: Any?) -> String? {
        guard let string = value as? String, UUID(uuidString: string) != nil else { return nil }
        return string.lowercased()
    }
}
