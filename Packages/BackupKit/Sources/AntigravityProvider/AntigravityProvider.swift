import BackupCore
import Foundation

public struct AntigravityProvider: ChatProvider {
    public let id = "antigravity"
    public let name = "Antigravity"
    private static let layout = "antigravity-app-v1"
    private static let databaseLimit = 128 * 1024 * 1024

    public init() {}

    public func probe(_ scope: SourceScope) throws -> SourceLayout {
        let root = scope.projects
        let names = try root.children()
        guard !["antigravity-cli", "antigravity-ide"].contains(root.rootName.lowercased()),
              names.contains("conversations") || names.contains("brain") else { throw BackupError.unsupported }
        return SourceLayout(fingerprint: Self.layout)
    }

    public func discover(_ layout: SourceLayout, in scope: SourceScope) throws -> Discovery {
        guard layout.fingerprint == Self.layout else { throw BackupError.unsupported }
        let reader = scope.projects
        let roots = try reader.children()
        var ids: Set<String> = []
        var warnings: [String] = []
        var chats: [ChatCandidate] = []
        for folder in ["conversations", "brain"] where roots.contains(folder) {
            do {
                for name in try reader.children(folder) {
                    if folder == "conversations" && !name.hasSuffix(".db") {
                        if name.hasSuffix(".pb") && !warnings.contains("Legacy Antigravity .pb files are unsupported.") {
                            warnings.append("Legacy Antigravity .pb files are unsupported.")
                        }
                        continue
                    }
                    let candidate = folder == "brain" ? name : String(name.dropLast(3))
                    if UUID(uuidString: candidate) != nil { ids.insert(candidate) }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { warnings.append("Could not scan the Antigravity \(folder) directory.") }
        }
        guard ids.count <= 10_000 else { throw BackupError.limit }
        for nativeID in ids.sorted() {
            try Task.checkCancellation()
            do {
                let family = try Family(nativeID, reader: reader)
                let result = try read(family, reader: reader, capturing: false)
                let first = result.transcript.messages.first { $0.role == .user } ?? result.transcript.messages.first
                let title = first.map { String($0.text.prefix(120)).replacingOccurrences(of: "\n", with: " ") } ?? nativeID
                var companions = family.files
                guard let stamp = companions.removeValue(forKey: result.path) else { throw BackupError.changed }
                chats.append(ChatCandidate(file: result.path, fingerprint: stamp, nativeID: nativeID,
                                           project: "Antigravity · \(nativeID.prefix(8))", title: title,
                                           omissions: result.transcript.notes, selectionID: nativeID, companions: companions))
            } catch is CancellationError { throw CancellationError() }
            catch { warnings.append("Skipped Antigravity chat \(nativeID.prefix(8)) — \(error.localizedDescription)") }
        }
        return Discovery(chats: chats, warnings: warnings)
    }

    public func capture(_ chat: ChatCandidate, in scope: SourceScope) throws -> CapturedChat {
        let reader = scope.projects
        let family = try Family(chat.nativeID, reader: reader)
        var expected = chat.companions
        expected[chat.file] = chat.fingerprint
        guard family.files == expected else { throw BackupError.changed }
        let result = try read(family, reader: reader, capturing: true)
        guard result.path == chat.file else { throw BackupError.changed }
        return CapturedChat(providerID: id, nativeID: chat.nativeID, project: chat.project, title: chat.title,
                            archived: false, messages: result.transcript.messages, source: result.sources,
                            omissions: result.transcript.notes)
    }

    private struct Family {
        let id: String
        let database: String
        let logs: [String]
        let files: [String: FileFingerprint]

        init(_ id: String, reader: SnapshotReader) throws {
            guard UUID(uuidString: id) != nil else { throw BackupError.unsafeFile }
            self.id = id
            database = "conversations/\(id).db"
            let prefix = "brain/\(id)/.system_generated/logs/"
            logs = [prefix + "transcript_full.jsonl", prefix + "transcript.jsonl"]
            var stamps: [String: FileFingerprint] = [:]
            for path in [database, database + "-wal", database + "-journal"] + logs {
                do { stamps[path] = try reader.fingerprint(path) }
                catch let error as CocoaError where error.code == .fileNoSuchFile { continue }
            }
            files = stamps
        }
    }

    private func read(_ family: Family, reader: SnapshotReader, capturing: Bool) throws
        -> (transcript: Transcript, path: String, sources: [SourceEntry]) {
        var log: (transcript: Transcript, path: String, bytes: Data)?
        var skippedLog = false
        for path in family.logs {
            guard let stamp = family.files[path] else { continue }
            do {
                let bytes = try reader.read(path, expected: stamp, limit: 32 * 1024 * 1024)
                log = (try Transcript.log(bytes), path, bytes)
                break
            } catch is CancellationError { throw CancellationError() }
            catch BackupError.changed { throw BackupError.changed }
            catch { skippedLog = true }
        }

        var sources: [SourceEntry] = []
        var transcript: Transcript
        let primary: String
        do {
            let files = try SQLiteFiles(family.database, reader: reader)
            let size = files.database.bytes + (files.companions.values.first?.bytes ?? 0)
            guard size <= Self.databaseLimit else { throw BackupError.limit }
            let history = try SQLiteHistory(family.database, reader: reader, expected: files)
            transcript = try Transcript.database(history, id: family.id)
            if capturing {
                let bytes = try history.snapshot(limit: Self.databaseLimit)
                sources.append(SourceEntry(name: family.database, bytes: bytes))
            }
            primary = family.database
            if let log {
                if !transcript.agrees(with: log.transcript) {
                    transcript.warn("The database and transcript disagree. The reader uses the database. Both sources are archived.")
                    if capturing { sources.append(SourceEntry(name: log.path, bytes: log.bytes)) }
                }
                for note in log.transcript.notes { transcript.warn(note) }
            }
            if skippedLog { transcript.warn("A companion transcript could not be checked.") }
        } catch is CancellationError { throw CancellationError() }
        catch BackupError.changed { throw BackupError.changed }
        catch {
            guard let log else { throw error }
            transcript = log.transcript
            primary = log.path
            transcript.warn("Recovered from a transcript because the conversation database was missing or unreadable.")
            if primary == family.logs.last { transcript.warn("The shorter transcript may omit or truncate messages.") }
            if capturing { sources.append(SourceEntry(name: primary, bytes: log.bytes)) }
        }
        guard try Family(family.id, reader: reader).files == family.files else { throw BackupError.changed }
        return (transcript, primary, sources)
    }
}
