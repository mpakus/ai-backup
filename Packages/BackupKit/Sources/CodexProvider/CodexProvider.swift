import BackupCore
import CryptoKit
import Foundation

public struct CodexProvider: ChatProvider {
    public let id = "codex"
    public let name = "Codex"
    private static let layout = "codex-rollouts-v1"
    private static let folders = ["sessions", "archived_sessions"]

    public init() {}

    public func probe(_ scope: SourceScope) throws -> SourceLayout {
        let names = try scope.projects.children()
        guard Self.folders.contains(where: names.contains) else { throw BackupError.unsupported }
        return SourceLayout(fingerprint: Self.layout)
    }

    public func discover(_ layout: SourceLayout, in scope: SourceScope) throws -> Discovery {
        guard layout.fingerprint == Self.layout else { throw BackupError.unsupported }
        let reader = scope.projects
        let root = try reader.children()
        let folders = Self.folders.filter(root.contains)
        guard !folders.isEmpty else { throw BackupError.changed }
        var warnings: [String] = []
        var names: [String: String] = [:]
        if root.contains("session_index.jsonl") {
            do {
                let index = try reader.read("session_index.jsonl", limit: 16 * 1024 * 1024)
                let decoder = JSONDecoder()
                for line in index.split(separator: 10) {
                    try Task.checkCancellation()
                    guard let row = try? decoder.decode(IndexEntry.self, from: line) else { continue }
                    let name = row.thread_name.trimmingCharacters(in: .whitespacesAndNewlines)
                    names[row.id.uuidString.lowercased()] = name.isEmpty ? nil : String(name.prefix(300))
                }
            } catch is CancellationError { throw CancellationError() }
            catch { warnings.append("The Codex title index was unavailable. Using chat text or IDs for titles.") }
        }

        var files: [String] = []
        for folder in folders { try inventory(folder, reader: reader, files: &files, warnings: &warnings) }
        var chats: [ChatCandidate] = []
        let allPaths = Set(files)
        var identical: Set<String> = []
        var conflicting: Set<String> = []
        for path in files.sorted(by: >) {
            try Task.checkCancellation()
            if identical.contains(path) { continue }
            do {
                guard let nativeID = Self.threadID(path) else { throw BackupError.unsupported }
                let stamp = try reader.fingerprint(path)
                let preview = try Rollout(path: path, reader: reader, expected: stamp, nativeID: nativeID,
                                          preview: true, hasTitle: names[nativeID] != nil)
                var title = names[nativeID] ?? preview.firstPrompt ?? nativeID
                var companions: [String: FileFingerprint] = [:]
                let plain = String(path.dropLast(4))
                if path.hasSuffix(".zst") && allPaths.contains(plain) {
                    let compressedDigest = try digest(path, reader: reader, stamp: stamp)
                    // A broken plain copy is reported separately when its own path is scanned.
                    if let plainStamp = try? reader.fingerprint(plain),
                       let plainDigest = try? digest(plain, reader: reader, stamp: plainStamp),
                       compressedDigest == plainDigest {
                        identical.insert(plain)
                        companions[plain] = plainStamp
                    } else {
                        title += " · Compressed copy"
                        conflicting.insert(path)
                        conflicting.insert(plain)
                    }
                }
                let notes = conflicting.contains(path)
                    ? ["The plain and compressed copies could not be verified as identical. Review both before relying on this history."]
                    : []
                var chat = ChatCandidate(file: path, fingerprint: stamp, nativeID: nativeID,
                                         project: preview.project, title: title, archived: path.hasPrefix("archived_sessions/"),
                                         omissions: notes, companions: companions)
                if companions[plain] != nil { chat.equivalentID = plain }
                chats.append(chat)
            } catch is CancellationError { throw CancellationError() }
            catch { warnings.append("Skipped \(path) — \(error.localizedDescription)") }
        }
        return Discovery(chats: chats, warnings: warnings)
    }

    public func capture(_ chat: ChatCandidate, in scope: SourceScope) throws -> CapturedChat {
        guard Self.threadID(chat.file) == chat.nativeID else { throw BackupError.unsafeFile }
        let rollout = try Rollout(path: chat.file, reader: scope.projects, expected: chat.fingerprint,
                                  nativeID: chat.nativeID, preview: false)
        guard rollout.messages.contains(where: \.hasReadableTurn) else { throw BackupError.noMessages }
        for (path, stamp) in chat.companions {
            guard path + ".zst" == chat.file, try scope.projects.fingerprint(path) == stamp else { throw BackupError.changed }
        }
        return CapturedChat(providerID: id, nativeID: chat.nativeID, project: rollout.project, title: chat.title,
                            archived: chat.archived, messages: rollout.messages,
                            source: [SourceEntry(name: chat.file, bytes: rollout.source)], omissions: chat.omissions + rollout.omissions,
                            parentNativeID: rollout.parentID, forkedFromID: rollout.forkID)
    }

    public func captureSelection(_ chats: [ChatCandidate], in scope: SourceScope,
                                 warnings: [String]) throws -> BackupSnapshot {
        let snapshot = try Selection.capture(chats, warnings: warnings) { try capture($0, in: scope) }
        let byID = Dictionary(grouping: snapshot.chats, by: \.nativeID)
        var notes = warnings
        for chat in snapshot.chats {
            for parent in Set([chat.parentNativeID, chat.forkedFromID].compactMap({ $0 })) {
                if byID[parent]?.count != 1 || chat.nativeID == parent {
                    notes.append("\(chat.title) — Related Codex chat \(parent) is missing or ambiguous in this backup.")
                }
            }
        }
        return BackupSnapshot(chats: snapshot.chats, skipped: snapshot.skipped, warnings: notes)
    }

    private func digest(_ path: String, reader: SnapshotReader, stamp: FileFingerprint) throws -> SHA256.Digest {
        var hash = SHA256()
        _ = try RolloutStream.read(path, in: reader, expected: stamp, preview: false, keepSource: false) { bytes in
            hash.update(data: bytes)
            return true
        }
        return hash.finalize()
    }

    private func inventory(_ path: String, reader: SnapshotReader, files: inout [String],
                           warnings: inout [String]) throws {
        do {
            let before = try reader.directoryFingerprint(path)
            let depth = path.split(separator: "/").count
            for name in try reader.children(path) {
                let child = path + "/" + name
                if name.hasPrefix("rollout-") && (name.hasSuffix(".jsonl") || name.hasSuffix(".jsonl.zst")) {
                    guard files.count < 10_000 else { throw BackupError.limit }
                    files.append(child)
                } else if depth <= 3 && name.utf8.count == (depth == 1 ? 4 : 2) && name.allSatisfy(\.isNumber) {
                    try inventory(child, reader: reader, files: &files, warnings: &warnings)
                }
            }
            if try reader.directoryFingerprint(path) != before { warnings.append("The Codex folder \(path) changed during discovery.") }
        } catch is CancellationError { throw CancellationError() }
        catch BackupError.limit { throw BackupError.limit }
        catch { warnings.append("Could not scan the Codex folder \(path).") }
    }

    private static func threadID(_ path: String) -> String? {
        let rollout = #/
            (?:sessions|archived_sessions)/
            (?:[0-9]{4}/[0-9]{2}/[0-9]{2}/)?
            rollout-[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}-[0-9]{2}-[0-9]{2}-
            ([a-fA-F0-9-]{36})(?:_([a-fA-F0-9-]{36}))?\.jsonl(?:\.zst)?
            /#
        guard let match = path.wholeMatch(of: rollout), UUID(uuidString: String(match.1)) != nil else { return nil }
        if let version = match.2, UUID(uuidString: String(version)) == nil { return nil }
        return match.1.lowercased()
    }

    private struct IndexEntry: Decodable {
        let id: UUID
        let thread_name: String
    }
}
