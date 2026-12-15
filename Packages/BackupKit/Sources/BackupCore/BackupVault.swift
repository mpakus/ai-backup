#if os(macOS)
import CommonCrypto
import CryptoKit
import Darwin
#else
import Crypto
import CryptoExtras
#endif
import Foundation

public struct VaultVersion: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID
    public let createdAt: Date
    public let providers: [String]
    public let chats: Int
    public let partial: Bool
    public let newChunks: Int
    public let reusedChunks: Int
    public let reusedBytes: Int
}

public enum BackupVault {
    public static let filename = "AI Backup.aivault"
    public static let passwordBytes = 20...256
    static let blockSize = 256 * 1024
    struct Index: Codable {
        let manifest: Data
        let paths: [String: [Data]]
    }

    public static func unlock(_ file: URL, password: String) throws -> Data {
        let db = try VaultDatabase(file, writable: false)
        let header = try db.value("SELECT body FROM header")
        guard header.count == 48 else { throw BackupError.archive }
        let key = try derive(password, salt: header.prefix(16))
        _ = try Keys(key, header: header)
        return key
    }

    #if os(macOS)
    public static func estimatedBytes(for snapshot: BackupSnapshot) throws -> Int {
        // Count the encoded JSONL and base64 index before deduplication. SQLite
        // page allocation varies, so this is a planning estimate, not a quota.
        let entries = try Manifest.encode(snapshot)
        var total = 32 * 1024
        for (path, data) in entries {
            if path == Manifest.filename {
                total += (data.count + 2) / 3 * 4
            } else {
                let chunks = (data.count + blockSize - 1) / blockSize
                total += data.count + path.utf8.count + 8 + chunks * 192
            }
        }
        return total
    }

    public static func append(_ snapshot: BackupSnapshot, to file: URL, password: String) throws -> VaultVersion {
        if FileManager.default.fileExists(atPath: file.path) {
            return try append(snapshot, to: file, key: unlock(file, password: password))
        }
        return try create(snapshot, at: file, password: password)
    }

    // Migration must never add history to a vault that is already in the folder.
    public static func create(_ snapshot: BackupSnapshot, at file: URL, password: String) throws -> VaultVersion {
        try Task.checkCancellation()
        try checkVacant(file)
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let key = try derive(password, salt: salt)
        let temporary = file.deletingLastPathComponent().appending(path: ".ai-vault-\(UUID()).tmp")
        close(try ExclusiveFile.create(temporary))
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            let db = try VaultDatabase(temporary, writable: true)
            try db.transaction {
                try db.run("CREATE TABLE header (body BLOB NOT NULL)")
                try db.run("INSERT INTO header VALUES (?)", [Keys.header(key, salt: salt)])
                try db.run("CREATE TABLE objects (id BLOB PRIMARY KEY, body BLOB NOT NULL)")
                try db.run("CREATE TABLE versions (id BLOB PRIMARY KEY, summary BLOB NOT NULL, body BLOB NOT NULL)")
            }
        }
        let result = try append(snapshot, to: temporary, key: key)
        // Verify the closed file using the same unlock path as the receiving computer.
        let reopened = try unlock(temporary, password: password)
        let listing = try history(in: temporary, key: reopened)
        guard listing.damaged == 0, listing.versions == [result],
              try read(temporary, id: result.id, key: reopened) == snapshot else { throw BackupError.archive }
        try Task.checkCancellation()
        try checkVacant(file)
        try ExclusiveFile.publish(temporary, as: file)
        return result
    }

    // A leftover journal can affect SQLite's first open after the exclusive rename.
    private static func checkVacant(_ file: URL) throws {
        for suffix in ["", "-journal", "-wal", "-shm"] {
            var info = stat()
            guard lstat(file.path + suffix, &info) != 0 else { throw BackupError.exists }
            guard errno == ENOENT else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        }
    }

    // A schedule can only add to the exact vault it was configured for.
    public static func append(_ snapshot: BackupSnapshot, to file: URL, key: Data) throws -> VaultVersion {
        var entries = try Manifest.encode(snapshot)
        guard let manifest = entries.removeValue(forKey: Manifest.filename) else { throw BackupError.archive }
        let db = try VaultDatabase(file, writable: true)
        return try db.transaction {
            let keys = try Keys(key, header: db.value("SELECT body FROM header"))
            var paths: [String: [Data]] = [:]
            var added = 0, reused = 0, reusedBytes = 0
            for (path, data) in entries {
                var ids: [Data] = []
                for start in stride(from: data.startIndex, to: data.endIndex, by: blockSize) {
                    try Task.checkCancellation()
                    let block = data[start..<min(data.endIndex, start + blockSize)]
                    let id = keys.identifier(block)
                    ids.append(id)
                    var found = false
                    try db.run("SELECT id FROM objects WHERE id=?", [id]) { _ in found = true }
                    if found {
                        reused += 1
                        reusedBytes += block.count
                    } else {
                        try db.run("INSERT INTO objects VALUES (?,?)", [id, try keys.seal(block, context: id)])
                        added += 1
                    }
                }
                paths[path] = ids
            }
            let version = VaultVersion(id: snapshot.id, createdAt: snapshot.createdAt,
                                       providers: Set(snapshot.chats.map(\.providerID)).sorted(),
                                       chats: snapshot.chats.count, partial: snapshot.isPartial,
                                       newChunks: added, reusedChunks: reused, reusedBytes: reusedBytes)
            let id = Data(snapshot.id.uuidString.utf8)
            let summary = try keys.seal(JSONEncoder().encode(version), context: Data("summary".utf8))
            let index = try keys.seal(JSONEncoder().encode(Index(manifest: manifest, paths: paths)), context: id)
            try db.run("INSERT INTO versions VALUES (?,?,?)", [id, summary, index])
            guard try read(db, id: snapshot.id, keys: keys) == snapshot,
                  try db.value("SELECT summary FROM versions WHERE id=?", [id]) == summary else {
                throw BackupError.archive
            }
            return version
        }
    }

    #endif

    public static func history(in file: URL, key: Data) throws -> (versions: [VaultVersion], damaged: Int) {
        let db = try VaultDatabase(file, writable: false)
        let keys = try Keys(key, header: db.value("SELECT body FROM header"))
        var versions: [VaultVersion] = []
        var damaged = 0
        // Verify the row ID against its encrypted copy. A damaged summary must
        // neither impersonate a different version nor hide intact versions.
        try db.run("SELECT CAST(id || summary AS BLOB) FROM versions ORDER BY rowid DESC") { row in
            guard (36..<65536).contains(row.count),
                  let data = try? keys.open(row.dropFirst(36), context: Data("summary".utf8)),
                  let version = try? JSONDecoder().decode(VaultVersion.self, from: data),
                  Data(version.id.uuidString.utf8) == row.prefix(36) else {
                damaged += 1
                return
            }
            versions.append(version)
        }
        guard !versions.isEmpty else { throw BackupError.archive }
        return (versions, damaged)
    }

    public static func read(_ file: URL, id: UUID, key: Data) throws -> BackupSnapshot {
        let db = try VaultDatabase(file, writable: false)
        return try read(db, id: id, keys: Keys(key, header: db.value("SELECT body FROM header")))
    }

    static func read(_ db: VaultDatabase, id: UUID, keys: Keys) throws -> BackupSnapshot {
        let tag = Data(id.uuidString.utf8)
        let sealed = try db.value("SELECT body FROM versions WHERE id=?", [tag])
        let index = try decodeIndex(sealed, id: id, keys: keys)
        return try reconstruct(index, id: id, keys: keys) { try db.value("SELECT body FROM objects WHERE id=?", [$0]) }
    }

    static func decodeIndex(_ sealed: Data, id: UUID, keys: Keys) throws -> Index {
        let index = try JSONDecoder().decode(Index.self, from: keys.open(sealed, context: Data(id.uuidString.utf8)))
        guard index.paths.count < Manifest.entryLimit, index.manifest.count <= Manifest.manifestLimit else {
            throw BackupError.limit
        }
        return index
    }

    static func reconstruct(_ index: Index, id: UUID, keys: Keys, object: (Data) throws -> Data) throws -> BackupSnapshot {
        var entries = [Manifest.filename: index.manifest]
        var remaining = Manifest.byteLimit - index.manifest.count
        for (path, ids) in index.paths {
            guard path != Manifest.filename, Manifest.isAllowedPath(path) else { throw BackupError.archive }
            var data = Data()
            for id in ids {
                try Task.checkCancellation()
                guard id.count == 32 else { throw BackupError.archive }
                let body = try object(id)
                let block = try keys.open(body, context: id)
                guard !block.isEmpty, block.count <= blockSize, block.count <= remaining,
                      keys.identifier(block) == id else { throw BackupError.archive }
                remaining -= block.count
                data.append(block)
            }
            entries[path] = data
        }
        let snapshot = try Manifest.decode(entries)
        guard snapshot.id == id else { throw BackupError.archive }
        return snapshot
    }

    private static func derive(_ password: String, salt: Data) throws -> Data {
        guard passwordBytes.contains(password.utf8.count) else { throw BackupError.password }
        #if os(macOS)
        var result = Data(count: 32)
        let status = result.withUnsafeMutableBytes { out in
            salt.withUnsafeBytes { bytes in
                password.utf8CString.withUnsafeBufferPointer { text in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), text.baseAddress, text.count - 1,
                        bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        600_000, out.bindMemory(to: UInt8.self).baseAddress, out.count)
                }
            }
        }
        guard status == kCCSuccess else { throw BackupError.archive }
        return result
        #else
        return try KDF.Insecure.PBKDF2.deriveKey(from: Data(password.utf8), salt: salt, using: .sha256,
                                                outputByteCount: 32, rounds: 600_000).withUnsafeBytes { Data($0) }
        #endif
    }

    struct Keys {
        private let encryption: SymmetricKey
        private let identity: SymmetricKey
        private static let label = Data("AI Backup vault v1".utf8)

        static func header(_ key: Data, salt: Data) -> Data {
            salt + Data(HMAC<SHA256>.authenticationCode(for: label + salt, using: SymmetricKey(data: key)))
        }

        init(_ key: Data, header: Data) throws {
            let master = SymmetricKey(data: key)
            guard key.count == 32, header.count == 48,
                  HMAC<SHA256>.isValidAuthenticationCode(header.suffix(32),
                    authenticating: Self.label + header.prefix(16), using: master) else { throw BackupError.archive }
            encryption = HKDF<SHA256>.deriveKey(inputKeyMaterial: master, info: Data("encrypt".utf8), outputByteCount: 32)
            identity = HKDF<SHA256>.deriveKey(inputKeyMaterial: master, info: Data("dedup".utf8), outputByteCount: 32)
        }

        func identifier(_ data: Data) -> Data {
            Data(HMAC<SHA256>.authenticationCode(for: data, using: identity))
        }

        func seal(_ data: Data, context: Data) throws -> Data {
            guard let sealed = try AES.GCM.seal(data, using: encryption, authenticating: context).combined else {
                throw BackupError.archive
            }
            return sealed
        }

        func open(_ data: Data, context: Data) throws -> Data {
            do { return try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: encryption, authenticating: context) }
            catch { throw BackupError.archive }
        }
    }
}
