import BackupCore
import Foundation

struct Transcript {
    var messages: [ChatMessage] = []
    var omissions: [String] = []
    var toolIDs: Set<String> = []
    var requiredToolIDs: Set<String> = []

    init(bytes: Data, session: String) throws {
        var hasLastPromptMetadata = false
        for (index, line) in bytes.split(separator: 10, omittingEmptySubsequences: false).enumerated() {
            try Task.checkCancellation()
            if line.isEmpty { continue }
            guard let record = try? JSONDecoder().decode(Record.self, from: Data(line)) else {
                warn("Unreadable transcript line \(index + 1).")
                continue
            }
            if record.type == "last-prompt", record.sessionId?.caseInsensitiveCompare(session) == .orderedSame {
                hasLastPromptMetadata = true
            }
            guard record.type == "user" || record.type == "assistant",
                  record.isMeta != true, record.isSidechain != true else { continue }
            guard record.sessionId?.caseInsensitiveCompare(session) == .orderedSame,
                  let role = ChatMessage.Role(rawValue: record.type), let message = record.message,
                  message.role == record.type else {
                warn("Unrecognized message at transcript line \(index + 1).")
                continue
            }
            switch message.content {
            case .text(let text):
                messages.append(ChatMessage(role: role, text: text))
            case .blocks(let blocks):
                for block in blocks { append(block, role: role, line: index + 1) }
            }
        }
        if hasLastPromptMetadata, messages.first?.role == .assistant {
            warn("The transcript starts with an assistant answer. The opening user turn may be missing.")
        }
    }

    private mutating func append(_ block: Block, role: ChatMessage.Role, line: Int) {
        switch block.type {
        case "text":
            if let text = block.text { messages.append(ChatMessage(role: role, text: text)) }
            else { warn("Missing text at transcript line \(line).") }
        case "tool_use", "server_tool_use":
            if let id = block.id { toolIDs.insert(id) }
        case "tool_result":
            if let id = block.tool_use_id { toolIDs.insert(id) }
            let text: String
            switch block.content {
            case .text(let value): text = value
            case .blocks(let blocks):
                text = blocks.compactMap { $0.type == "text" ? $0.text : nil }.joined(separator: "\n")
                if blocks.contains(where: { $0.type != "text" }) {
                    warn("Nontext tool output at transcript line \(line) was omitted from the reader.")
                }
            case nil:
                warn("Missing tool output at transcript line \(line).")
                return
            }
            if let id = block.tool_use_id, text.contains("<persisted-output>") { requiredToolIDs.insert(id) }
            messages.append(ChatMessage(role: .tool, text: text))
        case "thinking", "redacted_thinking":
            break
        default:
            warn("Unsupported content at transcript line \(line).")
        }
    }

    private mutating func warn(_ message: String) {
        if omissions.count < 50 { omissions.append(message) }
        else if omissions.count == 50 { omissions.append("Additional transcript warnings were omitted.") }
    }

    private struct Record: Decodable {
        let type: String
        let sessionId: String?
        let isMeta: Bool?
        let isSidechain: Bool?
        let message: Message?
    }

    private struct Message: Decodable {
        let role: String
        let content: Content
    }

    private struct Block: Decodable {
        let type: String
        let text: String?
        let id: String?
        let tool_use_id: String?
        let content: Content?
    }

    private enum Content: Decodable {
        case text(String), blocks([Block])
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let text = try? container.decode(String.self) { self = .text(text) }
            else { self = .blocks(try container.decode([Block].self)) }
        }
    }
}
