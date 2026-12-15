import BackupCore
import Foundation

public struct ClaudeCodeProvider: ChatProvider {
    public let id = "claude-code"
    public let name = "Claude Code"
    private static let projectsLayout = "claude-project-jsonl-v1"
    private static let profileLayout = "claude-profile-jsonl-v1"
    public init() {}

    public func probe(_ scope: SourceScope) throws -> SourceLayout {
        let children = try scope.projects.children().filter { !$0.hasPrefix(".") }
        if children.contains(where: { $0.hasPrefix("-") }) || children.isEmpty {
            return SourceLayout(fingerprint: Self.projectsLayout)
        }
        guard children.contains("projects") else { throw BackupError.unsupported }
        return SourceLayout(fingerprint: Self.profileLayout)
    }

    public func discover(_ layout: SourceLayout, in scope: SourceScope) throws -> Discovery {
        let reader = scope.projects
        let base: String
        switch layout.fingerprint {
        case Self.profileLayout: base = "projects"
        case Self.projectsLayout: base = ""
        default: throw BackupError.unsupported
        }
        let root = try reader.directoryFingerprint(base)
        var warnings: [String] = []
        if scope.desktopUnavailable {
            warnings.append("Claude Desktop metadata is unavailable. Reconnect or forget the Desktop folder.")
        }
        var chats: [ChatCandidate] = []
        for slug in try reader.children(base) where slug.hasPrefix("-") {
            let project = base.isEmpty ? slug : "\(base)/\(slug)"
            do {
                let before = try reader.directoryFingerprint(project)
                for filename in try reader.children(project) where filename.hasSuffix(".jsonl") {
                    let nativeID = String(filename.dropLast(6))
                    guard UUID(uuidString: nativeID) != nil else {
                        warnings.append("An unrecognized transcript filename was skipped.")
                        continue
                    }
                    let file = "\(project)/\(filename)"
                    do {
                        let stamp = try reader.fingerprint(file)
                        let linked = try companions(reader, group: "\(project)/\(nativeID)")
                        chats.append(ChatCandidate(file: file, fingerprint: stamp, nativeID: nativeID,
                                                   project: slug, title: nativeID, companions: linked))
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        warnings.append("A Claude Code transcript or linked file could not be scanned safely.")
                    }
                }
                if try reader.directoryFingerprint(project) != before {
                    warnings.append("A project changed during discovery. Scan again for the latest inventory.")
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                warnings.append("A Claude Code project could not be scanned.")
            }
        }
        if try reader.directoryFingerprint(base) != root { warnings.append("The projects folder changed during discovery.") }
        if let desktop = scope.desktop {
            do {
                let index = try DesktopIndex.read(desktop)
                warnings += index.warnings
                let byID = Dictionary(grouping: index.records, by: { $0.cliSessionId.lowercased() })
                var matched = 0
                chats = chats.map { chat in
                    guard let candidates = byID[chat.nativeID.lowercased()] else { return chat }
                    let links = candidates.filter { $0.matches(chat) }
                    guard links.count == 1, let link = links.first else {
                        warnings.append("A Claude Desktop session could not be matched uniquely.")
                        return chat
                    }
                    matched += 1
                    return ChatCandidate(file: chat.file, fingerprint: chat.fingerprint, nativeID: chat.nativeID,
                                         project: link.cwd, title: link.title ?? chat.title, archived: link.isArchived ?? false,
                                         companions: chat.companions)
                }
                if matched < index.records.count {
                    warnings.append("Some Claude Desktop entries have no matching local transcript.")
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                warnings.append("Claude Desktop session metadata could not be scanned.")
            }
        }
        return Discovery(chats: chats, warnings: warnings)
    }

    public func capture(_ chat: ChatCandidate, in scope: SourceScope) throws -> CapturedChat {
        let reader = scope.projects
        let group = String(chat.file.dropLast(6))
        let before = try companions(reader, group: group)
        guard before == chat.companions else { throw BackupError.changed }
        let raw = try reader.read(chat.file, expected: chat.fingerprint, limit: 32 * 1024 * 1024)
        let transcript = try Transcript(bytes: raw, session: chat.nativeID)
        guard transcript.messages.contains(where: \.hasReadableTurn) else { throw BackupError.noMessages }
        var omissions = chat.omissions + transcript.omissions
        var source = [SourceEntry(name: "transcript.jsonl", bytes: raw)]
        var bytes = raw.count
        var toolResults: [String: Data] = [:]
        for (name, stamp) in before.sorted(by: { $0.key < $1.key }) {
            let toolID = name.hasPrefix("tool-results/") ? String(name.dropFirst(13).dropLast(4)) : nil
            if let toolID, !transcript.toolIDs.contains(toolID) { continue }
            do {
                let payload = try reader.read("\(group)/\(name)", expected: stamp,
                                              limit: min(16 * 1024 * 1024, 64 * 1024 * 1024 - bytes))
                bytes += payload.count
                source.append(SourceEntry(name: name, bytes: payload))
                if let toolID { toolResults[toolID] = payload }
            } catch BackupError.limit {
                omissions.append("A linked \(toolID == nil ? "subagent transcript" : "tool result") exceeded the size limit.")
            }
        }
        guard try reader.fingerprint(chat.file) == chat.fingerprint,
              try companions(reader, group: group) == before else { throw BackupError.changed }
        for id in transcript.requiredToolIDs.sorted() where toolResults[id] == nil {
            let safeID = id.range(of: "^[A-Za-z0-9_-]{1,128}$", options: .regularExpression) != nil
            omissions.append(safeID ? "Missing linked tool output \(id).txt." : "Missing linked tool output.")
        }
        return CapturedChat(providerID: id, nativeID: chat.nativeID, project: chat.project, title: chat.title,
                            archived: chat.archived, messages: transcript.messages, source: source, omissions: omissions)
    }

    private func companions(_ reader: SnapshotReader, group: String) throws -> [String: FileFingerprint] {
        var result: [String: FileFingerprint] = [:]
        for (directory, prefix, suffix) in [("subagents", "agent-", ".jsonl"), ("tool-results", "", ".txt")] {
            let children: [String]
            do {
                children = try reader.children("\(group)/\(directory)")
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                continue
            }
            for name in children where name.hasPrefix(prefix) && name.hasSuffix(suffix) && !name.hasPrefix(".") {
                let relative = "\(directory)/\(name)"
                result[relative] = try reader.fingerprint("\(group)/\(relative)")
                guard result.count <= 1_000 else { throw BackupError.limit }
            }
        }
        return result
    }
}
