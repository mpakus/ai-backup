import BackupCore
import Foundation

public struct CursorProvider: ChatProvider {
    public let id = "cursor"
    public let name = "Cursor"
    private static let layout = "cursor-legacy-sqlite-v1"

    public init() {}

    public func probe(_ scope: SourceScope) throws -> SourceLayout {
        let located = try locate(in: scope.projects)
        guard !located.paths.isEmpty else { throw BackupError.unsupported }
        return SourceLayout(fingerprint: Self.layout)
    }

    public func discover(_ layout: SourceLayout, in scope: SourceScope) throws -> Discovery {
        guard layout.fingerprint == Self.layout else { throw BackupError.unsupported }
        let reader = scope.projects
        let located = try locate(in: reader)
        var warnings = located.warnings
        var chats: [ChatCandidate] = []
        var recognized = 0
        var firstFailure: (any Error)?
        for path in located.paths {
            do {
                let files = try SQLiteFiles(path, reader: reader)
                let history = try SQLiteHistory(path, reader: reader, expected: files)
                try history.validateLayout()
                let rows = try history.rows("""
                    SELECT h.composerId, h.workspaceId, h.isArchived, h.isSubagent,
                           CASE WHEN length(h.value) <= 262144 THEN h.value END,
                           k.key IS NOT NULL
                    FROM composerHeaders h LEFT JOIN cursorDiskKV k ON k.key = 'composerData:' || h.composerId
                    ORDER BY h.composerId LIMIT 10001
                    """)
                recognized += 1
                var missedChats = 0
                var missedChildren = 0
                for row in rows.prefix(10_000) {
                    guard let nativeID = row[0], Self.validID(nativeID), row[5] == "1" else {
                        if row[3] == "1" { missedChildren += 1 } else { missedChats += 1 }
                        continue
                    }
                    let name = row[4].flatMap { Self.decode(Title.self, $0)?.name }
                    let title = name.flatMap { $0.isEmpty ? nil : String($0.prefix(300)) } ?? nativeID
                    let project = row[1].flatMap { $0.isEmpty ? nil : String($0.prefix(300)) } ?? "Unassigned workspace"
                    chats.append(ChatCandidate(file: path, fingerprint: files.database, nativeID: nativeID,
                                               project: project, title: title, archived: row[2] == "1",
                                               selectionID: path + "#" + nativeID, companions: files.companions))
                }
                if missedChildren > 0 {
                    let noun = missedChildren == 1 ? "history" : "histories"
                    warnings.append("\(missedChildren) Cursor subagent \(noun) had no matching conversation record in \(storeName(path)).")
                }
                if missedChats > 0 {
                    let noun = missedChats == 1 ? "chat" : "chats"
                    warnings.append("\(missedChats) Cursor \(noun) had missing or unsupported conversation records in \(storeName(path)).")
                }
                if rows.count > 10_000 { warnings.append("The Cursor chat list exceeded the scan limit in \(storeName(path)).") }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if firstFailure == nil { firstFailure = error }
                warnings.append("\(storeName(path)) — \(error.localizedDescription)")
            }
        }
        guard recognized > 0 else { throw firstFailure ?? BackupError.unsupported }
        let duplicateIDs = Set(Dictionary(grouping: chats, by: \.nativeID).filter { $0.value.count > 1 }.keys)
        return Discovery(chats: chats.map { chat in
            guard duplicateIDs.contains(chat.nativeID) else { return chat }
            return ChatCandidate(file: chat.file, fingerprint: chat.fingerprint, nativeID: chat.nativeID,
                                 project: chat.project, title: "\(chat.title) · \(storeName(chat.file))",
                                 archived: chat.archived, selectionID: chat.id, companions: chat.companions)
        }, warnings: warnings)
    }

    public func capture(_ chat: ChatCandidate, in scope: SourceScope) throws -> CapturedChat {
        try read(chat, from: open(chat, reader: scope.projects))
    }

    public func captureSelection(_ chats: [ChatCandidate], in scope: SourceScope,
                                 warnings: [String]) throws -> BackupSnapshot {
        var path: String?
        var files: SQLiteFiles?
        var staged: Result<SQLiteHistory, Error>?
        return try Selection.capture(chats, warnings: warnings) { chat in
            let expected = SQLiteFiles(chat)
            if path != chat.file || files != expected {
                staged = nil
                path = chat.file
                files = expected
                staged = Result { try open(chat, reader: scope.projects) }
            }
            guard let staged else { throw BackupError.unsupported }
            return try read(chat, from: staged.get())
        }
    }

    private func open(_ chat: ChatCandidate, reader: SnapshotReader) throws -> SQLiteHistory {
        guard Self.validID(chat.nativeID), Self.validStore(chat.file) else { throw BackupError.unsafeFile }
        let history = try SQLiteHistory(chat.file, reader: reader, expected: SQLiteFiles(chat))
        try history.validateLayout()
        return history
    }

    private func read(_ chat: ChatCandidate, from history: SQLiteHistory) throws -> CapturedChat {
        let payload = try value("composerData:\(chat.nativeID)", in: history)
        guard let payload, let composer = Self.decode(Composer.self, payload),
              composer.composerId == chat.nativeID else { throw BackupError.unsupported }
        var messages: [ChatMessage] = []
        var omissions: [String] = []
        var seenIDs: Set<String> = []
        var missing = 0
        var unsupported = 0
        var bytes = 0
        for header in composer.fullConversationHeadersOnly.prefix(20_000) {
            let id = header.bubbleId
            guard Self.validID(id), seenIDs.insert(id).inserted else { unsupported += 1; continue }
            guard let payload = try value("bubbleId:\(chat.nativeID):\(id)", in: history) else { missing += 1; continue }
            guard let bubble = Self.decode(Bubble.self, payload), bubble.bubbleId == id,
                  let role = [1: ChatMessage.Role.user, 2: .assistant][bubble.type],
                  let text = bubble.text, !text.isEmpty else { unsupported += 1; continue }
            guard text.utf8.count <= 32 * 1024 * 1024 - bytes else {
                omissions.append("The Cursor transcript exceeded the readable size limit.")
                break
            }
            bytes += text.utf8.count
            messages.append(ChatMessage(role: role, text: text))
        }
        if missing > 0 { omissions.append("\(missing) ordered Cursor messages were missing or exceeded the entry size limit.") }
        if unsupported > 0 { omissions.append("\(unsupported) Cursor entries had unsupported or nontext content.") }
        if composer.fullConversationHeadersOnly.count > 20_000 {
            omissions.append("The Cursor conversation exceeded the message limit.")
        }
        guard messages.contains(where: \.hasReadableTurn) else { throw BackupError.noMessages }
        return CapturedChat(providerID: id, nativeID: chat.nativeID, project: chat.project, title: chat.title,
                            archived: chat.archived, messages: messages, source: [], omissions: chat.omissions + omissions)
    }

    private func value(_ key: String, in history: SQLiteHistory) throws -> String? {
        let rows = try history.rows("""
            SELECT CASE WHEN length(CAST(value AS BLOB)) <= 4194304 THEN value END
            FROM cursorDiskKV WHERE key = ? COLLATE BINARY LIMIT 2
            """, key: key, limit: 2)
        guard rows.count <= 1 else { throw BackupError.unsupported }
        return rows.first?[0]
    }

    private func locate(in reader: SnapshotReader) throws -> (paths: [String], warnings: [String]) {
        let top = try reader.children()
        let prefix = top.contains("User") ? "User/" : ""
        let folders = prefix.isEmpty ? top : try reader.children("User")
        var paths: [String] = []
        var warnings: [String] = []
        if folders.contains("globalStorage") {
            let global = prefix + "globalStorage"
            do {
                if try reader.children(global).contains("state.vscdb") { paths.append(global + "/state.vscdb") }
            } catch is CancellationError { throw CancellationError() }
            catch { warnings.append("The Cursor global history folder could not be read.") }
        }
        if folders.contains("workspaceStorage") {
            let root = prefix + "workspaceStorage"
            let workspaces: [String]
            do {
                workspaces = try reader.children(root).filter(Self.validID)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                warnings.append("The Cursor workspace history folder could not be read safely.")
                return (paths, warnings)
            }
            for name in workspaces.prefix(1_000) {
                let directory = root + "/" + name
                do {
                    if try reader.children(directory).contains("state.vscdb") { paths.append(directory + "/state.vscdb") }
                } catch is CancellationError { throw CancellationError() }
                catch { warnings.append("A Cursor workspace history folder could not be read.") }
            }
            if workspaces.count > 1_000 { warnings.append("The Cursor workspace list exceeded the scan limit.") }
        }
        return (paths, warnings)
    }

    private func storeName(_ path: String) -> String {
        path.contains("/workspaceStorage/") || path.hasPrefix("workspaceStorage/")
            ? "Workspace \(path.split(separator: "/").dropLast().last ?? "")" : "Global history"
    }

    private static func validID(_ id: String) -> Bool {
        (1...160).contains(id.utf8.count) && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private static func validStore(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        let relative = parts.first == "User" ? parts.dropFirst() : parts[...]
        if relative.elementsEqual(["globalStorage", "state.vscdb"]) { return true }
        return relative.count == 3 && relative.first == "workspaceStorage" && relative.last == "state.vscdb"
            && validID(String(relative.dropFirst().first ?? ""))
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ value: String) -> T? {
        try? JSONDecoder().decode(type, from: Data(value.utf8))
    }

    private struct Title: Decodable { let name: String? }
    private struct Composer: Decodable {
        struct Header: Decodable { let bubbleId: String }
        let composerId: String
        let fullConversationHeadersOnly: [Header]
    }
    private struct Bubble: Decodable {
        let bubbleId: String
        let type: Int
        let text: String?
    }
}
