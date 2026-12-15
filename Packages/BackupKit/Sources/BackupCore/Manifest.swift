#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

struct Manifest: Codable {
    struct Payload: Codable {
        let path: String
        let size: Int
        let sha256: Data

        init(path: String, data: Data) {
            self.path = path
            self.size = data.count
            self.sha256 = Data(SHA256.hash(data: data))
        }

        func take(from entries: inout [String: Data]) throws -> Data {
            guard let bytes = entries.removeValue(forKey: path), bytes.count == size,
                  Data(SHA256.hash(data: bytes)) == sha256 else { throw BackupError.archive }
            return bytes
        }
    }

    struct Chat: Codable {
        struct Source: Codable {
            let name: String
            let payload: Payload
        }
        let id: UUID
        let providerID: String
        let nativeID: String
        let parentNativeID: String?
        let forkedFromID: String?
        let project: String
        let title: String
        let archived: Bool
        let omissions: [String]
        let messages: Payload
        let source: [Source]
    }

    static let filename = "manifest.json"
    static let sourceLimit = 768 * 1024 * 1024
    static let transcriptLimit = 256 * 1024 * 1024
    static let byteLimit = sourceLimit + transcriptLimit
    static let entryLimit = 20_000
    static let manifestLimit = 16 * 1024 * 1024

    let version: Int
    let id: UUID
    let createdAt: Date
    let chats: [Chat]
    let skipped: [String]
    let warnings: [String]

    static func encode(_ snapshot: BackupSnapshot) throws -> [String: Data] {
        guard !snapshot.chats.isEmpty else { throw BackupError.noMessages }
        var entries: [String: Data] = [:]
        var remainingSource = sourceLimit
        var remainingText = transcriptLimit
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let chats = try snapshot.chats.map { chat in
            try Task.checkCancellation()
            guard !chat.messages.isEmpty else { throw BackupError.noMessages }
            let base = "chats/\(chat.id.uuidString.lowercased())"
            let path = "\(base)/messages.jsonl"
            var messages = Data()
            for message in chat.messages {
                let line = try encoder.encode(message)
                guard line.count < remainingText - messages.count else { throw BackupError.limit }
                messages.append(line)
                messages.append(10)
            }
            guard entries.updateValue(messages, forKey: path) == nil else { throw BackupError.archive }
            remainingText -= messages.count
            let source = try chat.source.map { entry in
                guard entry.bytes.count <= remainingSource else { throw BackupError.limit }
                remainingSource -= entry.bytes.count
                let key = "\(base)/source/\(UUID().uuidString.lowercased())"
                entries[key] = entry.bytes
                return Chat.Source(name: entry.name, payload: Payload(path: key, data: entry.bytes))
            }
            return Chat(id: chat.id, providerID: chat.providerID, nativeID: chat.nativeID,
                        parentNativeID: chat.parentNativeID, forkedFromID: chat.forkedFromID, project: chat.project,
                        title: chat.title, archived: chat.archived, omissions: chat.omissions,
                        messages: Payload(path: path, data: messages), source: source)
        }
        let manifest = Manifest(version: 1, id: snapshot.id, createdAt: snapshot.createdAt, chats: chats,
                                skipped: snapshot.skipped, warnings: snapshot.warnings)
        let index = try encoder.encode(manifest)
        guard index.count <= manifestLimit, index.count <= remainingText else { throw BackupError.limit }
        entries[filename] = index
        guard entries.count <= entryLimit, entries.values.reduce(0, { $0 + $1.count }) <= byteLimit
        else { throw BackupError.limit }
        return entries
    }

    static func decode(_ payloads: [String: Data]) throws -> BackupSnapshot {
        var entries = payloads
        guard let index = entries.removeValue(forKey: filename), index.count <= manifestLimit else {
            throw BackupError.archive
        }
        let decoder = JSONDecoder()
        let manifest = try decoder.decode(Self.self, from: index)
        guard manifest.version == 1 else { throw BackupError.unsupported }
        guard !manifest.chats.isEmpty, Set(manifest.chats.map(\.id)).count == manifest.chats.count else {
            throw BackupError.archive
        }
        let chats = try manifest.chats.map { chat in
            try Task.checkCancellation()
            let base = "chats/\(chat.id.uuidString.lowercased())"
            guard chat.messages.path == "\(base)/messages.jsonl" else { throw BackupError.archive }
            let payload = try chat.messages.take(from: &entries)
            let messages = try payload.split(separator: 10).map { try decoder.decode(ChatMessage.self, from: Data($0)) }
            guard !messages.isEmpty else { throw BackupError.archive }
            let source = try chat.source.map { entry in
                guard entry.payload.path.hasPrefix("\(base)/source/"),
                      isAllowedPath(entry.payload.path) else { throw BackupError.archive }
                return SourceEntry(name: entry.name, bytes: try entry.payload.take(from: &entries))
            }
            return CapturedChat(id: chat.id, providerID: chat.providerID, nativeID: chat.nativeID,
                                project: chat.project, title: chat.title, archived: chat.archived,
                                messages: messages, source: source, omissions: chat.omissions,
                                parentNativeID: chat.parentNativeID, forkedFromID: chat.forkedFromID)
        }
        guard entries.isEmpty else { throw BackupError.archive }
        return BackupSnapshot(id: manifest.id, createdAt: manifest.createdAt, chats: chats,
                              skipped: manifest.skipped, warnings: manifest.warnings)
    }

    static func isAllowedPath(_ path: String) -> Bool {
        if path == filename { return true }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3 || parts.count == 4,
              parts[0] == "chats", canonicalUUID(parts[1]) else { return false }
        if parts.count == 3 { return parts[2] == "messages.jsonl" }
        return parts[2] == "source" && canonicalUUID(parts[3])
    }

    private static func canonicalUUID(_ value: Substring) -> Bool {
        UUID(uuidString: String(value))?.uuidString.lowercased() == String(value)
    }
}
