import Foundation

public enum BackupError: LocalizedError {
    case unsupported, changed, unsafeFile, limit, noMessages, archive, password, exists, duplicateProvider
    public var errorDescription: String? {
        switch self {
        case .unsupported: "This folder or backup uses an unsupported layout."
        case .changed: "The source changed during backup. Scan again after closing the agent."
        case .unsafeFile: "A source file could not be opened safely."
        case .limit: "The selection exceeds this build’s size limit. Try fewer chats."
        case .noMessages: "The selection has no readable messages."
        case .archive: "The backup could not be verified. Check the password and file."
        case .password: "Choose a password between 20 and 256 UTF-8 bytes."
        case .exists: "A file already exists at the destination."
        case .duplicateProvider: "Two plugins use the same identifier."
        }
    }
}

public struct ChatMessage: Codable, Hashable, Sendable {
    public enum Role: String, Codable, Sendable { case user, assistant, system, tool }
    public let role: Role
    public let text: String
    public init(role: Role, text: String) { self.role = role; self.text = text }

    package var hasReadableTurn: Bool {
        (role == .user || role == .assistant) && text.contains { !$0.isWhitespace }
    }
}

#if os(macOS)
public struct ChatCandidate: Identifiable, Sendable {
    public let id: String
    // Only a provider that verified both representations may supply this alternate selection.
    package var equivalentID: String?
    public let file: String
    public let fingerprint: FileFingerprint
    public let companions: [String: FileFingerprint]
    public let nativeID: String
    public let project: String
    public let title: String
    public let archived: Bool
    public let omissions: [String]
    public init(file: String, fingerprint: FileFingerprint, nativeID: String, project: String,
                title: String, archived: Bool = false, omissions: [String] = [],
                selectionID: String? = nil, companions: [String: FileFingerprint] = [:]) {
        self.id = selectionID ?? file
        self.file = file
        self.fingerprint = fingerprint
        self.companions = companions
        self.nativeID = nativeID
        self.project = project
        self.title = title
        self.archived = archived
        self.omissions = omissions
    }
}
#endif

public struct SourceEntry: Equatable, Sendable {
    public let name: String
    public let bytes: Data
    public init(name: String, bytes: Data) { self.name = name; self.bytes = bytes }
}

public struct CapturedChat: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let providerID: String
    public let nativeID: String
    public let parentNativeID: String?
    public let forkedFromID: String?
    public let project: String
    public let title: String
    public let archived: Bool
    public let messages: [ChatMessage]
    public let source: [SourceEntry]
    public let omissions: [String]
    public init(id: UUID = UUID(), providerID: String, nativeID: String, project: String,
                title: String, archived: Bool, messages: [ChatMessage], source: [SourceEntry],
                omissions: [String], parentNativeID: String? = nil, forkedFromID: String? = nil) {
        self.id = id
        self.providerID = providerID
        self.nativeID = nativeID
        self.parentNativeID = parentNativeID
        self.forkedFromID = forkedFromID
        self.project = project
        self.title = title
        self.archived = archived
        self.messages = messages
        self.source = source
        self.omissions = omissions
    }
}

public struct BackupSnapshot: Equatable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public let chats: [CapturedChat]
    public let skipped: [String]
    public let warnings: [String]
    public var isPartial: Bool { !skipped.isEmpty || !warnings.isEmpty || chats.contains { !$0.omissions.isEmpty } }
    public var captureNotes: [String] {
        skipped + warnings + chats.flatMap { chat in
            chat.omissions.map { "\(chat.title) — \($0)" }
        }
    }
    public init(id: UUID = UUID(), createdAt: Date = Date(), chats: [CapturedChat],
                skipped: [String] = [], warnings: [String] = []) {
        self.id = id
        self.createdAt = createdAt
        self.chats = chats
        self.skipped = skipped
        self.warnings = warnings
    }
}
