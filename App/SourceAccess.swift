import AppKit
import Foundation

enum SourceAccess {
    // The sandbox home is the app container. The open panel still requires the user to grant access.
    static func profile(_ path: String) -> URL? {
        guard let home = getpwuid(getuid())?.pointee.pw_dir else { return nil }
        return URL(fileURLWithPath: String(cString: home), isDirectory: true)
            .appending(path: path, directoryHint: .isDirectory)
    }

    @MainActor static func choose(folder: Bool, message: String, destination: Bool = false,
                                  startingAt: URL? = nil, prompt: String? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.message = message
        if let startingAt { panel.directoryURL = startingAt }
        panel.canChooseDirectories = folder
        panel.canChooseFiles = !folder
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.canCreateDirectories = destination
        panel.prompt = prompt ?? (folder ? "Choose Folder" : "Open Backup")
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func bookmark(_ url: URL, writable: Bool = false) throws -> Data {
        try url.bookmarkData(options: writable ? [.withSecurityScope] : [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                             includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    static func remember(_ url: URL, for key: String) throws {
        UserDefaults.standard.set(try bookmark(url), forKey: key)
    }

    static func recalled(_ key: String) throws -> URL? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try resolve(data)
    }

    static func resolve(_ data: Data) throws -> URL {
        var stale = false
        let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                          relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !stale else { throw CocoaError(.fileReadNoPermission) }
        return url
    }

    static func read<T>(at urls: [URL], _ read: () throws -> T) rethrows -> T {
        let access = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { for url in access { url.stopAccessingSecurityScopedResource() } }
        return try read()
    }
}
