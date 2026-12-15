import Foundation

public enum MarkdownExport {
    public static func render(_ chat: CapturedChat) -> String {
        let turns = chat.messages.map { message in
            "## \(message.role.rawValue.capitalized)\n\n\(message.text)"
        }
        let warnings = chat.omissions.isEmpty ? "" : "\n\n## Capture notes\n\n" + chat.omissions.joined(separator: "\n")
        return (["# \(chat.title)"] + turns).joined(separator: "\n\n") + warnings + "\n"
    }

    #if os(macOS)
    public static func write(_ chat: CapturedChat, to destination: URL) throws {
        let temporary = destination.deletingLastPathComponent().appending(path: ".ai-backup-\(UUID()).tmp")
        let descriptor = try ExclusiveFile.create(temporary)
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer {
            try? handle.close()
            try? FileManager.default.removeItem(at: temporary)
        }
        try handle.write(contentsOf: Data(render(chat).utf8))
        try handle.synchronize()
        try handle.close()
        try ExclusiveFile.publish(temporary, as: destination)
    }
    #endif
}
