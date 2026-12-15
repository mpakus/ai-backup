import AppKit
import AntigravityProvider
import BackupCore
import ClaudeCodeProvider
import CodexProvider
import CursorProvider
import Foundation
import Observation

@MainActor @Observable
final class BackupModel {
    enum Source: String, CaseIterable {
        case claude = "claude-code"
        case codex
        case cursor
        case antigravity

        var label: String {
            switch self {
            case .claude: "Claude Code"
            case .codex: "Codex"
            case .cursor: "Cursor"
            case .antigravity: "Antigravity"
            }
        }

        var bookmarkKey: String {
            switch self {
            case .claude: "claudeProjectsBookmark"
            case .codex: "codexProfileBookmark"
            case .cursor: "cursorProfileBookmark"
            case .antigravity: "antigravityAppBookmark"
            }
        }

        var location: String {
            switch self {
            case .claude: "~/.claude/projects or your Claude Code profile (~/.claude)"
            case .codex: "~/.codex or your custom CODEX_HOME folder"
            case .cursor: "~/Library/Application Support/Cursor or its User folder"
            case .antigravity: "~/.gemini/antigravity (Antigravity App)"
            }
        }
    }

    nonisolated static let registry = Result {
        try ProviderRegistry([ClaudeCodeProvider(), CodexProvider(), CursorProvider(), AntigravityProvider()])
    }
    private(set) var source: Source = .claude
    private var folders: [Source: URL] = [:]
    private var desktop: URL?
    private var scope: SourceScope?
    private var work: Task<Void, Never>?
    private var loaded = false
    private static let desktopKey = "claudeDesktopBookmark"
    private static let sourceKey = "lastBackupSource"
    private var bookmarkIssues: [String: String] = [:]
    private var selections: [Source: Set<String>] = [:]
    private var destinations: [Source: URL] = [:]
    private(set) var suggestedCodexDestination: URL?
    private(set) var destinationNotice: String?

    private(set) var discovery: Discovery?
    var selection: Set<String> {
        get { selections[source] ?? [] }
        set { selections[source] = newValue }
    }
    var activity: String?
    var error: String?
    var pendingBackup: BackupSnapshot?
    private(set) var savedBackup: (url: URL, partial: Bool, version: VaultVersion?, scheduled: Bool)?
    private(set) var versions: [VaultVersion] = []
    private(set) var damagedVersions = 0
    private var vaultKey: Data?
    private(set) var openedBackup: BackupSnapshot?
    private(set) var savedMigration: URL?
    private(set) var change: VaultDelta?
    private(set) var incomingChanges: URL?
    private(set) var savedChanges: URL?
    private(set) var appliedChanges: UUID?
    var migrationEstimate: Int?
    var backupToUnlock: URL? {
        didSet {
            versions = []
            damagedVersions = 0
            vaultKey = nil
            clearChanges()
        }
    }

    var hasFolder: Bool { selectedFolder != nil }
    var hasDesktop: Bool { desktop != nil }
    var isBusy: Bool { work != nil }
    var canBackUp: Bool { !isBusy && discovery != nil && !selection.isEmpty }
    var folderIssue: String? { bookmarkIssues[source.bookmarkKey] }
    var desktopIssue: String? { bookmarkIssues[Self.desktopKey] }
    var destinationFolder: URL? { destinations[source] }

    func loadRemembered() {
        guard !loaded else { return }
        loaded = true
        for agent in Source.allCases {
            do { folders[agent] = try SourceAccess.recalled(agent.bookmarkKey) }
            catch { bookmarkIssues[agent.bookmarkKey] = "Choose the \(agent.label) folder again to renew access." }
        }
        do { desktop = try SourceAccess.recalled(Self.desktopKey) }
        catch { bookmarkIssues[Self.desktopKey] = "Choose the Claude Desktop sessions folder again to renew access." }
        let last = UserDefaults.standard.string(forKey: Self.sourceKey).flatMap(Source.init(rawValue:))
        source = last.flatMap { folders[$0] != nil ? $0 : nil }
            ?? Source.allCases.first { folders[$0] != nil } ?? .claude
        if hasFolder { scan() }
    }

    func changeSource(to source: Source) {
        guard self.source != source, !isBusy else { return }
        self.source = source
        destinationNotice = nil
        scan()
    }

    func connect(desktopMetadata: Bool = false) {
        let message = desktopMetadata
            ? "Choose claude-code-sessions for optional Desktop titles and archive status."
            : "Choose \(source.location) to read existing chats. Press ⇧⌘G to enter a path."
        let suggested: URL? = switch source {
        case .codex: selectedFolder ?? SourceAccess.profile(".codex")
        case .antigravity: selectedFolder ?? SourceAccess.profile(".gemini/antigravity")
        default: nil
        }
        guard !isBusy, let url = SourceAccess.choose(folder: true, message: message, startingAt: suggested) else { return }
        if desktopMetadata {
            remember(url, desktopMetadata: true)
            scan()
        } else {
            scan(replacingWith: url)
        }
    }

    private func remember(_ url: URL, desktopMetadata: Bool) {
        let key = bookmarkKey(desktopMetadata)
        do {
            try SourceAccess.read(at: [url]) { try SourceAccess.remember(url, for: key) }
            bookmarkIssues[key] = nil
        } catch {
            UserDefaults.standard.removeObject(forKey: key)
            bookmarkIssues[key] = "Access could not be saved. Choose this folder again next time."
        }
        setFolder(url, desktopMetadata: desktopMetadata)
    }

    func forget(desktopMetadata: Bool = false) {
        guard !isBusy else { return }
        destinationNotice = nil
        UserDefaults.standard.removeObject(forKey: bookmarkKey(desktopMetadata))
        bookmarkIssues[bookmarkKey(desktopMetadata)] = nil
        setFolder(nil, desktopMetadata: desktopMetadata)
        scan()
    }

    private func bookmarkKey(_ desktopMetadata: Bool) -> String {
        desktopMetadata ? Self.desktopKey : source.bookmarkKey
    }

    private func setFolder(_ url: URL?, desktopMetadata: Bool) {
        if desktopMetadata { desktop = url }
        else {
            if selectedFolder != url { selections[source] = nil }
            folders[source] = url
        }
    }

    var selectedFolder: URL? { folders[source] }
    var selectedDesktop: URL? { source == .claude ? desktop : nil }

    func scan(replacingWith candidate: URL? = nil) {
        guard !isBusy else { return }
        error = nil
        savedBackup = nil
        pendingBackup = nil
        if candidate == nil {
            scope = nil
            discovery = nil
        }
        guard let folder = candidate ?? selectedFolder, let provider = selectedProvider() else { return }
        let agent = source
        let desktop = selectedDesktop
        let missingDesktop = source == .claude && desktop == nil ? desktopIssue : nil
        let urls = [folder, desktop].compactMap { $0 }
        run("Scanning \(source.label)…") { () throws -> (SourceScope, Discovery)? in
            try SourceAccess.read(at: urls) {
                let scope = try SourceScope(projects: folder, desktop: desktop)
                let layout: SourceLayout
                do { layout = try provider.probe(scope) }
                catch BackupError.unsupported {
                    if agent == .codex || agent == .antigravity, try scope.projects.isEmptyOrBackupOnly() { return nil }
                    throw UnrecognizedSource(agent: agent)
                }
                let found = try provider.discover(layout, in: scope)
                guard let missingDesktop else { return (scope, found) }
                return (scope, Discovery(chats: found.chats, warnings: found.warnings + [missingDesktop]))
            }
        } complete: { result in
            guard let result else {
                if let candidate {
                    self.setDestination(candidate)
                    self.destinationNotice = "This folder has no \(agent.label) chats. It’s now the backup destination."
                } else if agent == .antigravity {
                    self.error = "No Antigravity chats found. Choose \(agent.location) as the source."
                } else {
                    // A bookmark saved as a source by an older build grants read access only.
                    self.suggestedCodexDestination = folder
                    self.setFolder(nil, desktopMetadata: false)
                }
                return
            }
            if let candidate {
                self.remember(candidate, desktopMetadata: false)
                self.destinationNotice = nil
            }
            self.scope = result.0
            self.discovery = result.1
            if !result.1.chats.isEmpty || self.selections[self.source] != nil {
                self.selection = result.1.selection(preserving: self.selections[self.source])
            }
            UserDefaults.standard.set(self.source.rawValue, forKey: Self.sourceKey)
        }
    }

    private struct UnrecognizedSource: LocalizedError {
        let agent: Source
        var errorDescription: String? {
            "No \(agent.label) history found here. Choose \(agent.location) as the source. Use Choose Destination for backups."
        }
    }

    func prepareBackup() {
        guard canBackUp, let discovery, let scope, let folder = selectedFolder else { return }
        let chosen = discovery.chats.filter { selection.contains($0.id) }
        guard !chosen.isEmpty, let provider = selectedProvider() else { return }
        let warnings = discovery.warnings
        let urls = [folder, selectedDesktop].compactMap { $0 }
        savedBackup = nil
        run("Reading selected chats…") {
            try SourceAccess.read(at: urls) {
                try Selection.capture(chosen, using: provider, in: scope, warnings: warnings)
            }
        } complete: { result in
            if result.chats.isEmpty {
                self.error = result.skipped.first ?? BackupError.noMessages.localizedDescription
            } else {
                self.pendingBackup = result
            }
        }
    }

    func chooseDestination() {
        guard !isBusy, let url = SourceAccess.choose(
            folder: true, message: "Choose where to save the encrypted backup. An empty folder is fine.",
            destination: true, startingAt: destinationFolder ?? (source == .codex ? suggestedCodexDestination : nil)
        ) else { return }
        setDestination(url)
    }

    func setDestination(_ url: URL?) {
        if source == .codex { suggestedCodexDestination = nil }
        destinations[source] = url
        destinationNotice = nil
        savedBackup = nil
        error = nil
    }

    func saveBackup(password: String, incremental: Bool, cadence: BackupCadence?, includeFuture: Bool) {
        guard !isBusy, let snapshot = pendingBackup, let sourceFolder = selectedFolder else { return }
        if destinationFolder == nil { chooseDestination() }
        guard let directory = destinationFolder else { return }
        let desktop = selectedDesktop
        let chosen = discovery?.chats.filter { selection.contains($0.id) } ?? []
        let providerID = source.rawValue
        let schedule = cadence.map {
            BackupSchedule(providerID: providerID, cadence: $0, selected: includeFuture ? nil : chosen)
        }
        let vault = incremental || schedule != nil
        let name = vault ? BackupVault.filename : "AI Backup \(snapshot.id.uuidString.lowercased()).aibackup"
        let destination = directory.appending(path: name)
        pendingBackup = nil
        run("Encrypting and verifying backup…") { () throws -> VaultVersion? in
            try SourceAccess.read(at: [sourceFolder, desktop, directory].compactMap { $0 }) {
                guard vault else {
                    try ArchiveWriter.write(snapshot, to: destination, password: password)
                    return nil
                }
                let job = try schedule.map {
                    try ScheduledJob(schedule: $0, source: sourceFolder, desktop: desktop, destination: directory)
                }
                let version = try BackupVault.append(snapshot, to: destination, password: password)
                if let job {
                    try ScheduleStore.create(job, version: version, vault: destination, password: password)
                }
                return version
            }
        } complete: { version in
            self.savedBackup = (destination, snapshot.isPartial, version, schedule != nil)
            if schedule != nil { ScheduleManager.shared.perform(.check) }
        }
    }

    func chooseBackup() {
        guard !isBusy, let url = SourceAccess.choose(folder: false, message: "Choose an encrypted .aibackup or .aivault file.") else { return }
        selectBackup(url)
    }

    func selectBackup(_ url: URL) {
        guard url.pathExtension.lowercased() != "aidelta" else {
            error = "Open and unlock the receiving .aivault first, then choose Apply Changes… and select the .aidelta file."
            return
        }
        error = nil
        backupToUnlock = url
    }

    func unlock(password: String) {
        guard !isBusy, let url = backupToUnlock else { return }
        if url.pathExtension.lowercased() == "aivault" {
            run("Unlocking version history…") {
                try SourceAccess.read(at: [url]) {
                    let key = try BackupVault.unlock(url, password: password)
                    return (key, try BackupVault.history(in: url, key: key))
                }
            } complete: {
                self.vaultKey = $0.0
                self.versions = $0.1.versions
                self.damagedVersions = $0.1.damaged
            }
        } else {
            openSnapshot { try ArchiveReader.read(from: url, password: password) }
        }
    }

    func openVersion(_ id: UUID) {
        guard let url = backupToUnlock, let key = vaultKey else { return }
        openSnapshot { try BackupVault.read(url, id: id, key: key) }
    }

    private func openSnapshot(_ read: @escaping @Sendable () throws -> BackupSnapshot) {
        guard let url = backupToUnlock else { return }
        run("Unlocking and verifying backup…") {
            try SourceAccess.read(at: [url], read)
        } complete: {
            self.openedBackup = $0
            self.savedMigration = nil
            self.backupToUnlock = nil
        }
    }

    func clearChanges() {
        change = nil
        incomingChanges = nil
        savedChanges = nil
        appliedChanges = nil
        error = nil
    }

    func prepareChanges(base: UUID, target: UUID) {
        guard !isBusy, let vault = backupToUnlock, let key = vaultKey else { return }
        clearChanges()
        run("Verifying both versions…") {
            try SourceAccess.read(at: [vault]) {
                try VaultDelta.prepare(from: vault, key: key, base: base, target: target)
            }
        } complete: { self.change = $0 }
    }

    func exportChanges(in directory: URL) {
        guard !isBusy, let vault = backupToUnlock, let key = vaultKey, let change, incomingChanges == nil else { return }
        let name = "\(change.base.id.uuidString.prefix(8)) to \(change.target.id.uuidString.prefix(8)).aidelta"
        let file = directory.appending(path: name)
        run("Saving and verifying changes…") {
            try SourceAccess.read(at: [vault, directory]) {
                try change.write(from: vault, key: key, to: file)
            }
            return file
        } complete: {
            self.clearChanges()
            self.savedChanges = $0
        }
    }

    func reviewChanges(_ file: URL) {
        guard !isBusy, let vault = backupToUnlock, let key = vaultKey else { return }
        clearChanges()
        run("Checking changes against this vault…") {
            try SourceAccess.read(at: [vault, file]) {
                try VaultDelta.preview(file, for: vault, key: key)
            }
        } complete: {
            self.incomingChanges = file
            self.change = $0
        }
    }

    func applyChanges(in directory: URL) {
        guard !isBusy, let vault = backupToUnlock, let key = vaultKey, let change, let file = incomingChanges else { return }
        run("Applying and verifying changes…") {
            try SourceAccess.read(at: [vault, directory, file]) {
                // SQLite needs permission to create a rollback journal alongside the chosen file.
                guard directory.standardizedFileURL.path == vault.deletingLastPathComponent().standardizedFileURL.path else {
                    throw WrongVaultFolder()
                }
                let result = try VaultDelta.apply(file, to: vault, key: key, expected: change)
                // The transaction has committed even if the refresh is cancelled.
                return (result.target.id, try? BackupVault.history(in: vault, key: key))
            }
        } complete: {
            self.clearChanges()
            self.appliedChanges = $0.0
            guard let history = $0.1 else {
                self.error = "Changes saved and verified. Reopen the vault to refresh the version list."
                return
            }
            self.versions = history.versions
            self.damagedVersions = history.damaged
        }
    }

    private struct WrongVaultFolder: LocalizedError {
        var errorDescription: String? { "Choose the folder that contains the unlocked vault." }
    }

    func prepareMigration() {
        guard !isBusy, let snapshot = openedBackup else { return }
        run("Checking migration size…") {
            try BackupVault.estimatedBytes(for: snapshot)
        } complete: { self.migrationEstimate = $0 }
    }

    func saveMigration(in directory: URL, password: String) {
        guard !isBusy, let snapshot = openedBackup else { return }
        savedMigration = nil
        run("Creating and verifying a one-version vault…") {
            try SourceAccess.read(at: [directory]) {
                let file = directory.appending(path: BackupVault.filename)
                do {
                    _ = try BackupVault.create(snapshot, at: file, password: password)
                } catch BackupError.exists {
                    throw MigrationCollision()
                }
                return file
            }
        } complete: { self.savedMigration = $0 }
    }

    private struct MigrationCollision: LocalizedError {
        var errorDescription: String? {
            "This folder already contains AI Backup.aivault or its SQLite files. Choose a separate folder."
        }
    }

    func export(_ chat: CapturedChat) {
        guard !isBusy,
              let directory = SourceAccess.choose(folder: true, message: "Where should the plaintext transcript be saved?", destination: true)
        else { return }
        let destination = directory.appending(path: "Chat \(chat.id.uuidString.lowercased()).md")
        run("Saving transcript…") {
            try SourceAccess.read(at: [directory]) { try MarkdownExport.write(chat, to: destination) }
            return destination
        } complete: { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    }

    func cancel() { work?.cancel() }

    private func selectedProvider() -> (any ChatProvider)? {
        do {
            guard let provider = try Self.registry.get().provider(id: source.rawValue) else {
                throw BackupError.unsupported
            }
            return provider
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    private func run<Result: Sendable>(_ status: String, operation: @escaping @Sendable () throws -> Result,
                                       complete: @escaping (Result) -> Void) {
        guard work == nil else { return }
        error = nil
        activity = status
        let background = Task.detached(priority: .userInitiated, operation: operation)
        work = Task {
            defer { activity = nil; work = nil }
            do {
                let result = try await withTaskCancellationHandler {
                    try await background.value
                } onCancel: { background.cancel() }
                // A save that has already been published still needs its success status.
                complete(result)
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
