import BackupCore
import Darwin
import Foundation
import LocalAuthentication
import Observation
import Security

struct ScheduledJob: Codable, Identifiable, Sendable {
    var schedule: BackupSchedule
    var id: UUID { schedule.id }
    let source: Data
    let desktop: Data?
    let destination: Data
    let sourcePath: String
    let destinationPath: String

    init(schedule: BackupSchedule, source: URL, desktop: URL?, destination: URL) throws {
        self.schedule = schedule
        self.source = try SourceAccess.bookmark(source)
        self.desktop = try desktop.map { try SourceAccess.bookmark($0) }
        self.destination = try SourceAccess.bookmark(destination, writable: true)
        sourcePath = source.path
        destinationPath = destination.path
    }

    mutating func run() {
        do {
            guard let provider = try BackupModel.registry.get().provider(id: schedule.providerID) else {
                throw BackupError.unsupported
            }
            let root = try SourceAccess.resolve(source)
            let metadata = try desktop.map(SourceAccess.resolve)
            let folder = try SourceAccess.resolve(destination)
            let key = try VaultCredential.read(id)
            let version = try SourceAccess.read(at: [root, metadata, folder].compactMap { $0 }) {
                let file = folder.appending(path: BackupVault.filename)
                guard FileManager.default.fileExists(atPath: file.path) else { throw JobError.missingVault }
                let scope = try SourceScope(projects: root, desktop: metadata)
                let snapshot = try schedule.capture(using: provider, in: scope)
                return try BackupVault.append(snapshot, to: file, key: key)
            }
            schedule.succeeded(version)
        } catch let error as BackupError {
            schedule.failed(error.localizedDescription)
        } catch let error as JobError {
            schedule.failed(error.localizedDescription)
        } catch {
            schedule.failed("Check the source, drive, free space and folder access. Recreate the schedule if permissions changed.")
        }
    }
}

private enum JobError: LocalizedError {
    case missingVault, keychain, setup
    var errorDescription: String? {
        switch self {
        case .missingVault: "Vault unavailable. Reconnect the drive or restore the original vault."
        case .keychain: "Unlock the login Keychain or recreate the schedule to renew access."
        case .setup: "Backup saved and verified. Scheduling failed. Check the login Keychain and folder permissions."
        }
    }
}

private enum VaultCredential {
    private static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "org.aibackup.mac") + ".vault",
         kSecAttrAccount as String: id.uuidString]
    }

    static func save(_ key: Data, id: UUID) throws {
        var item = query(id)
        item[kSecAttrLabel as String] = "AI Backup scheduled vault"
        item[kSecValueData as String] = key
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw JobError.keychain }
    }

    static func read(_ id: UUID) throws -> Data {
        var item = query(id)
        let context = LAContext()
        context.interactionNotAllowed = true
        item[kSecUseAuthenticationContext as String] = context
        item[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, data.count == 32 else { throw JobError.keychain }
        return data
    }

    static func remove(_ id: UUID) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw JobError.keychain }
    }
}

enum ScheduleStore {
    enum Action: Sendable {
        case check, run(UUID), pause(UUID, Bool), remove(UUID)
    }

    // The GUI and bundled LaunchAgent both run this code. Hold the lock from
    // checking due dates through saving results, including any user edits.
    private static func locked<T>(_ body: (inout [ScheduledJob], URL) throws -> T) throws -> T {
        let directory = URL.applicationSupportDirectory.appending(path: "AI Backup", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lock = open(directory.appending(path: "schedules.lock").path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw POSIXError(.EBUSY) }
        let file = directory.appending(path: "schedules.json")
        var jobs: [ScheduledJob] = []
        do { jobs = try JSONDecoder().decode([ScheduledJob].self, from: Data(contentsOf: file)) }
        catch CocoaError.fileReadNoSuchFile { }
        return try body(&jobs, file)
    }

    private static func save(_ jobs: [ScheduledJob], to file: URL) throws {
        try JSONEncoder().encode(jobs).write(to: file, options: .atomic)
    }

    static func create(_ job: ScheduledJob, version: VaultVersion, vault: URL, password: String) throws {
        do {
            let key = try BackupVault.unlock(vault, password: password)
            try locked { jobs, file in
                var active = job
                active.schedule.succeeded(version)
                try VaultCredential.save(key, id: job.id)
                do {
                    guard try VaultCredential.read(job.id) == key else { throw JobError.keychain }
                    jobs.append(active)
                    try save(jobs, to: file)
                } catch {
                    try? VaultCredential.remove(job.id)
                    throw error
                }
            }
        } catch { throw JobError.setup }
    }

    @discardableResult
    static func perform(_ action: Action) throws -> [ScheduledJob] {
        try locked { jobs, file in
            switch action {
            case .check:
                for i in jobs.indices where jobs[i].schedule.isDue(at: Date()) {
                    jobs[i].run()
                    try save(jobs, to: file)
                }
            case let .run(id):
                if let i = jobs.firstIndex(where: { $0.id == id }) {
                    jobs[i].run()
                    try save(jobs, to: file)
                }
            case let .pause(id, paused):
                if let i = jobs.firstIndex(where: { $0.id == id }) {
                    jobs[i].schedule.paused = paused
                    if jobs[i].schedule.isDue(at: Date()) { jobs[i].run() }
                    try save(jobs, to: file)
                }
            case let .remove(id):
                let remaining = jobs.filter { $0.id != id }
                // A failed write must leave the active schedule with a usable key.
                try save(remaining, to: file)
                do { try VaultCredential.remove(id) }
                catch {
                    try save(jobs, to: file)
                    throw error
                }
                jobs = remaining
            }
            return jobs
        }
    }
}

@MainActor @Observable
final class ScheduleManager {
    static let shared = ScheduleManager()
    private(set) var jobs: [ScheduledJob] = []
    private(set) var busy = false
    private(set) var error: String?

    func start() {
        Task {
            while !Task.isCancelled {
                perform(.check)
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    func perform(_ action: ScheduleStore.Action) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                jobs = try await Task.detached(priority: .utility) { try ScheduleStore.perform(action) }.value
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
