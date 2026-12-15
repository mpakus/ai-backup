import BackupCore
import Foundation
#if os(Windows)
import WinSDK
#endif

enum ReaderCommand {
    enum Failure: Error { case usage, damagedHistory, unsafeDestination, terminal }

    static var usage: String {
        let commands = """
        vault-reader list FILE
        vault-reader verify FILE --all
        vault-reader export FILE (--latest | --version UUID) --output NEW_FOLDER
        Export writes plaintext Markdown. Use a private location.
        """
        #if os(macOS) || os(Linux)
        return commands + "\nvault-reader apply FILE CHANGES.aidelta (updates an existing vault)"
        #else
        return commands
        #endif
    }

    static func run(_ args: [String], password: @autoclosure () throws -> String) throws -> String {
        guard args.count >= 2 else { throw Failure.usage }
        var output: String?
        var requestedID: UUID?
        switch args[0] {
        #if os(macOS) || os(Linux)
        case "apply" where args.count == 3:
            let file = URL(fileURLWithPath: args[1])
            let key = try BackupVault.unlock(file, password: password())
            let change = try VaultDelta.apply(URL(fileURLWithPath: args[2]), to: file, key: key)
            return (change.alreadyApplied ? "Already applied " : "Applied ") + change.target.id.uuidString
                + (change.target.partial ? " (partial, export to review capture notes)" : "")
        #endif
        case "list" where args.count == 2: break
        case "verify" where args.count == 3 && args[2] == "--all": break
        case "export" where args.count == 5 && args[2] == "--latest" && args[3] == "--output":
            output = args[4]
        case "export" where args.count == 6 && args[2] == "--version" && args[4] == "--output":
            guard let id = UUID(uuidString: args[3]) else { throw Failure.usage }
            requestedID = id
            output = args[5]
        default: throw Failure.usage
        }

        let file = URL(fileURLWithPath: args[1])
        let key = try BackupVault.unlock(file, password: password())
        let history = try BackupVault.history(in: file, key: key)
        if args[0] == "list" {
            var lines = history.versions.map { version in
                let providers = version.providers.map { id in
                    id.range(of: "^[a-z0-9-]{1,64}$", options: .regularExpression) == nil ? "unknown" : id
                }
                return "\(version.id)  \(version.createdAt.ISO8601Format())  \(providers.joined(separator: ", "))  "
                    + "\(version.chats) chats" + (version.partial ? "  partial" : "")
            }
            if history.damaged > 0 { lines.append("Damaged summaries skipped: \(history.damaged)") }
            return lines.joined(separator: "\n")
        }
        // A missing summary may be the newest one. Never silently export an older version.
        guard history.damaged == 0 || requestedID != nil else { throw Failure.damagedHistory }
        if let output {
            guard let version = history.versions.first(where: { requestedID == nil || $0.id == requestedID }) else {
                throw BackupError.archive
            }
            let snapshot = try BackupVault.read(file, id: version.id, key: key)
            try export(snapshot, folder: output)
            return "Exported \(snapshot.chats.count) plaintext transcripts from \(snapshot.id)"
                + (snapshot.isPartial ? " (partial, see Capture notes.md)" : "")
        }
        for version in history.versions {
            _ = try BackupVault.read(file, id: version.id, key: key)
        }
        return history.versions.count == 1 ? "Verified 1 version." : "Verified \(history.versions.count) versions."
    }

    private static func export(_ snapshot: BackupSnapshot, folder: String) throws {
        let directory = URL(fileURLWithPath: folder, isDirectory: true)
        let parent = directory.deletingLastPathComponent()
        let name = directory.lastPathComponent
        let reserved = #"(?i)^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)"#
        let parts = folder.utf8.split(whereSeparator: { $0 == 0x2f || $0 == 0x5c })
        guard !folder.isEmpty, !folder.utf8.contains(0), !parts.contains(where: { $0.elementsEqual("..".utf8) }),
              !name.utf8.contains(where: { #"<>:"/\|?*"#.utf8.contains($0) || $0 < 0x20 }),
              !name.hasSuffix("."), !name.hasSuffix(" "),
              name.range(of: reserved, options: .regularExpression) == nil else { throw Failure.unsafeDestination }

        #if os(Windows)
        var ancestor = parent
        while true {
            let flags = ancestor.path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
            guard flags != INVALID_FILE_ATTRIBUTES, flags & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) == 0 else {
                throw Failure.unsafeDestination
            }
            let next = ancestor.deletingLastPathComponent()
            if next.path == ancestor.path { break }
            ancestor = next
        }
        guard directory.path.withCString(encodedAs: UTF16.self, { CreateDirectoryW($0, nil) }) else {
            throw Failure.unsafeDestination
        }
        #else
        // Anchor writes and rollback to a private directory even if the original path moves.
        let fd = try newDirectory(parent: parent, name: name)
        defer { close(fd) }
        #endif

        // All filenames are generated from verified UUIDs, never from titles or source paths.
        var written: [String] = []
        func write(_ text: String, name: String) throws {
            #if os(Windows)
            try Data(text.utf8).write(to: directory.appending(path: name), options: .withoutOverwriting)
            written.append(name)
            #else
            let file = openat(fd, name, O_CREAT | O_WRONLY | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard file >= 0 else { throw Failure.unsafeDestination }
            written.append(name)
            let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
            try handle.write(contentsOf: Data(text.utf8))
            try handle.synchronize()
            try handle.close()
            #endif
        }
        do {
            for chat in snapshot.chats {
                try write(MarkdownExport.render(chat), name: "Chat \(chat.id.uuidString.lowercased()).md")
            }
            if snapshot.isPartial {
                try write(snapshot.captureNotes.joined(separator: "\n") + "\n", name: "Capture notes.md")
            }
        } catch {
            for name in written {
                #if os(Windows)
                try? FileManager.default.removeItem(at: directory.appending(path: name))
                #else
                unlinkat(fd, name, 0)
                #endif
            }
            throw error
        }
    }

    #if !os(Windows)
    private static func newDirectory(parent: URL, name: String) throws -> Int32 {
        var path = parent.path
        #if os(macOS)
        // macOS presents /private/var and /private/tmp through system aliases.
        if ["/tmp", "/var"].contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            path = "/private" + path
        }
        #endif
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var fd = open("/", flags)
        guard fd >= 0 else { throw Failure.unsafeDestination }
        defer { close(fd) }
        // A following combining mark can make "/" part of a multi-scalar Swift Character.
        for part in path.utf8.split(separator: 0x2f) {
            let next = openat(fd, String(decoding: part, as: UTF8.self), flags)
            guard next >= 0 else { throw Failure.unsafeDestination }
            close(fd)
            fd = next
        }
        guard mkdirat(fd, name, 0o700) == 0 else { throw Failure.unsafeDestination }
        let result = openat(fd, name, flags)
        guard result >= 0 else { throw Failure.unsafeDestination }
        var info = stat()
        guard fstat(result, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            close(result)
            throw Failure.unsafeDestination
        }
        return result
    }
    #endif
}
