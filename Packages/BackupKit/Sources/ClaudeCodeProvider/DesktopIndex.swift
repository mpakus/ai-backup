import BackupCore
import Foundation

struct DesktopRecord: Decodable {
    let cliSessionId: String
    let cwd: String
    let title: String?
    let isArchived: Bool?

    func matches(_ chat: ChatCandidate) -> Bool {
        guard cliSessionId.caseInsensitiveCompare(chat.nativeID) == .orderedSame, cwd.hasPrefix("/") else {
            return false
        }
        let slug = cwd.replacingOccurrences(of: "[^A-Za-z0-9]", with: "-", options: .regularExpression)
        if slug.count <= 200 { return chat.project == slug }
        return chat.project.hasPrefix(String(slug.prefix(200)) + "-")
    }
}

enum DesktopIndex {
    static func read(_ reader: SnapshotReader) throws -> (records: [DesktopRecord], warnings: [String]) {
        var records: [DesktopRecord] = []
        var unreadable = false
        let root = try reader.directoryFingerprint()
        for account in try reader.children() where !account.hasPrefix(".") && !account.hasSuffix(".json") {
            for profile in try reader.children(account) where !profile.hasPrefix(".") && !profile.hasSuffix(".json") {
                let folder = "\(account)/\(profile)"
                let before = try reader.directoryFingerprint(folder)
                for name in try reader.children(folder) where name.hasSuffix(".json") {
                    let path = "\(folder)/\(name)"
                    do {
                        let bytes = try reader.read(path, limit: 2 * 1024 * 1024)
                        let keys = try JSONSerialization.jsonObject(with: bytes) as? [String: Any]
                        guard keys?["cliSessionId"] != nil else { continue }
                        records.append(try JSONDecoder().decode(DesktopRecord.self, from: bytes))
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        unreadable = true
                    }
                }
                if try reader.directoryFingerprint(folder) != before { unreadable = true }
            }
        }
        if try reader.directoryFingerprint() != root { unreadable = true }
        return (records, unreadable ? ["Some Claude Desktop session metadata could not be read consistently."] : [])
    }
}
