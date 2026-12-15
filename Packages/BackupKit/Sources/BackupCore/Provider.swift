import Foundation

public struct SourceScope: Sendable {
    public let projects: SnapshotReader
    public let desktop: SnapshotReader?
    public let desktopUnavailable: Bool

    public init(projects: URL, desktop: URL? = nil) throws {
        self.projects = try SnapshotReader(root: projects)
        self.desktop = desktop.flatMap { try? SnapshotReader(root: $0) }
        desktopUnavailable = desktop != nil && self.desktop == nil
    }
}

public struct SourceLayout: Sendable {
    public let fingerprint: String
    public init(fingerprint: String) { self.fingerprint = fingerprint }
}

public struct Discovery: Sendable {
    public let chats: [ChatCandidate]
    public let warnings: [String]
    public init(chats: [ChatCandidate], warnings: [String] = []) {
        self.chats = chats
        self.warnings = warnings
    }

    public func selection(preserving previous: Set<String>?) -> Set<String> {
        guard let previous else { return Set(chats.map(\.id)) }
        return Set(chats.compactMap { chat in
            if previous.contains(chat.id) || chat.equivalentID.map(previous.contains) == true { return chat.id }
            return nil
        })
    }
}

public protocol ChatProvider: Sendable {
    var id: String { get }
    var name: String { get }
    func probe(_ scope: SourceScope) throws -> SourceLayout
    func discover(_ layout: SourceLayout, in scope: SourceScope) throws -> Discovery
    func capture(_ chat: ChatCandidate, in scope: SourceScope) throws -> CapturedChat
    func captureSelection(_ chats: [ChatCandidate], in scope: SourceScope, warnings: [String]) throws -> BackupSnapshot
}

public extension ChatProvider {
    func captureSelection(_ chats: [ChatCandidate], in scope: SourceScope, warnings: [String]) throws -> BackupSnapshot {
        try Selection.capture(chats, warnings: warnings) { try capture($0, in: scope) }
    }
}
