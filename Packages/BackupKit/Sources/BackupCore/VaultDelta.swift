#if os(macOS) || os(Linux)
import Foundation
#if os(macOS)
import CryptoKit
import Darwin
#else
import Crypto
import Glibc
#endif

func missingObjects(base: [Data], target: [Data]) -> Set<Data> {
    Set(target).subtracting(base)
}

public struct VaultDelta: Sendable {
    public enum Failure: LocalizedError {
        case base, conflict, invalid
        public var errorDescription: String? {
            switch self {
            case .base: "The matching base is missing or damaged. Transfer a fresh full vault to a separate folder."
            case .conflict: "This vault has different changes. Keep it and transfer a full copy to a separate folder."
            case .invalid: "Cannot verify these changes. Check the vault and delta, or transfer a fresh full vault."
            }
        }
    }

    public let base: VaultVersion
    public let target: VaultVersion
    public let notes: [String]
    public let alreadyApplied: Bool
    public let reusedBytes: Int
    public var newChunks: Int { envelope.objects.count }
    public var newBytes: Int { envelope.objects.reduce(0) { $0 + $1.length - 28 } }
    public var fileBytes: Int { Self.magic.count + 4 + sealed.count + newBytes + 28 * newChunks }

    // The authenticated inventory binds the exact ciphertext and its position in the file.
    struct Object: Codable, Sendable {
        let id: Data
        let length: Int
        let digest: Data
    }
    struct Envelope: Codable, Sendable {
        let vault: Data
        let base: UUID
        let baseDigest: Data
        let summary: Data
        let index: Data
        let objects: [Object]
    }
    private let envelope: Envelope
    private let sealed: Data
    static let magic = Data("AIDELTA1".utf8)
    private static let headerLimit = 56 * 1024 * 1024

    private static func summary(_ data: Data, keys: BackupVault.Keys) throws -> VaultVersion {
        guard data.count < 65500 else { throw Failure.invalid }
        return try JSONDecoder().decode(VaultVersion.self, from: keys.open(data, context: Data("summary".utf8)))
    }

    private struct Base {
        let version: VaultVersion
        let digest: Data
        let ids: [Data]

        init(_ db: VaultDatabase, keys: BackupVault.Keys, id: UUID) throws {
            let tag = Data(id.uuidString.utf8)
            let summary = try db.value("SELECT summary FROM versions WHERE id=?", [tag])
            let index = try db.value("SELECT body FROM versions WHERE id=?", [tag])
            version = try VaultDelta.summary(summary, keys: keys)
            digest = Data(SHA256.hash(data: index))
            let decoded = try BackupVault.decodeIndex(index, id: id, keys: keys)
            ids = decoded.paths.values.flatMap { $0 }
            let snapshot = try BackupVault.reconstruct(decoded, id: id, keys: keys) {
                try db.value("SELECT body FROM objects WHERE id=?", [$0])
            }
            try VaultDelta.check(version, against: snapshot)
        }
    }

    private static func check(_ version: VaultVersion, against snapshot: BackupSnapshot) throws {
        guard version.id == snapshot.id, version.createdAt == snapshot.createdAt,
              version.chats == snapshot.chats.count, version.partial == snapshot.isPartial,
              version.providers == Set(snapshot.chats.map(\.providerID)).sorted() else { throw Failure.invalid }
    }

    private init(base: Base, target: VaultVersion, envelope: Envelope, sealed: Data,
                 snapshot: BackupSnapshot, manifest: Data, alreadyApplied: Bool) throws {
        try Self.check(target, against: snapshot)
        self.base = base.version
        self.target = target
        self.envelope = envelope
        self.sealed = sealed
        self.notes = snapshot.captureNotes
        self.alreadyApplied = alreadyApplied
        let manifest = try JSONDecoder().decode(Manifest.self, from: manifest)
        let total = manifest.chats.reduce(0) { total, chat in
            total + chat.messages.size + chat.source.reduce(0) { $0 + $1.payload.size }
        }
        self.reusedBytes = total - envelope.objects.reduce(0) { $0 + $1.length - 28 }
    }

    #if os(macOS)
    public static func prepare(from vault: URL, key: Data, base: UUID, target: UUID) throws -> VaultDelta {
        let db = try VaultDatabase(vault, writable: false)
        return try db.transaction(readOnly: true) {
            let header = try db.value("SELECT body FROM header")
            let keys = try BackupVault.Keys(key, header: header)
            let old = try Base(db, keys: keys, id: base)
            let tag = Data(target.uuidString.utf8)
            let summary = try db.value("""
                SELECT summary FROM versions WHERE id=? AND rowid > (SELECT rowid FROM versions WHERE id=?)
                """, [tag, Data(base.uuidString.utf8)])
            let version = try Self.summary(summary, keys: keys)
            let index = try db.value("SELECT body FROM versions WHERE id=?", [tag])
            let decoded = try BackupVault.decodeIndex(index, id: target, keys: keys)
            let snapshot = try BackupVault.reconstruct(decoded, id: target, keys: keys) {
                try db.value("SELECT body FROM objects WHERE id=?", [$0])
            }
            let missing = missingObjects(base: old.ids, target: decoded.paths.values.flatMap { $0 })
            let objects = try missing.sorted { $0.lexicographicallyPrecedes($1) }.map { id in
                let data = try db.value("SELECT body FROM objects WHERE id=?", [id])
                return Object(id: id, length: data.count, digest: Data(SHA256.hash(data: data)))
            }
            let envelope = Envelope(vault: Data(SHA256.hash(data: header)), base: base, baseDigest: old.digest,
                                    summary: summary, index: index, objects: objects)
            let sealed = try keys.seal(JSONEncoder().encode(envelope), context: magic)
            guard sealed.count <= headerLimit else { throw BackupError.limit }
            return try VaultDelta(base: old, target: version, envelope: envelope, sealed: sealed,
                                  snapshot: snapshot, manifest: decoded.manifest, alreadyApplied: false)
        }
    }

    public func write(from vault: URL, key: Data, to file: URL) throws {
        try Task.checkCancellation()
        let tmp = file.deletingLastPathComponent().appending(path: ".ai-delta-\(UUID()).tmp")
        let out = FileHandle(fileDescriptor: try ExclusiveFile.create(tmp), closeOnDealloc: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let db = try VaultDatabase(vault, writable: false)
        try db.transaction(readOnly: true) {
            try out.write(contentsOf: Self.magic)
            try withUnsafeBytes(of: UInt32(sealed.count).bigEndian) { try out.write(contentsOf: Data($0)) }
            try out.write(contentsOf: sealed)
            for entry in envelope.objects {
                try out.write(contentsOf: db.value("SELECT body FROM objects WHERE id=?", [entry.id]))
            }
            try out.synchronize()
            try out.close()
            // A sender must contain the exact verified base and target when publishing.
            let checked = try Self.inspect(tmp, db: db, key: key, expected: self, apply: false)
            guard checked.alreadyApplied else { throw Failure.conflict }
        }
        try Task.checkCancellation()
        try ExclusiveFile.publish(tmp, as: file)
    }
    #endif

    public static func preview(_ file: URL, for vault: URL, key: Data) throws -> VaultDelta {
        let db = try VaultDatabase(vault, writable: false)
        return try db.transaction(readOnly: true) {
            try inspect(file, db: db, key: key, expected: nil, apply: false)
        }
    }

    public static func apply(_ file: URL, to vault: URL, key: Data, expected: VaultDelta? = nil) throws -> VaultDelta {
        let db = try VaultDatabase(vault, writable: true)
        return try db.transaction {
            try inspect(file, db: db, key: key, expected: expected, apply: true)
        }
    }

    private static func inspect(_ file: URL, db: VaultDatabase, key: Data, expected: VaultDelta?,
                                apply: Bool) throws -> VaultDelta {
        try Task.checkCancellation()
        let header = try db.value("SELECT body FROM header")
        let keys = try BackupVault.Keys(key, header: header)
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw BackupError.unsafeFile }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw BackupError.unsafeFile }
        func read(_ count: Int) throws -> Data {
            try Task.checkCancellation()
            guard let data = try input.read(upToCount: count), data.count == count else { throw Failure.invalid }
            return data
        }
        guard try read(magic.count) == magic else { throw Failure.invalid }
        let size = try read(4).reduce(0) { $0 * 256 + Int($1) }
        guard (29...headerLimit).contains(size), size + 12 <= info.st_size else { throw Failure.invalid }
        let sealed = try read(size)
        if let expected, expected.sealed != sealed { throw Failure.invalid }
        guard let json = try? keys.open(sealed, context: magic),
              let envelope = try? JSONDecoder().decode(Envelope.self, from: json),
              envelope.vault == Data(SHA256.hash(data: header)),
              envelope.index.count <= 32 * 1024 * 1024,
              envelope.objects.count <= Manifest.entryLimit + Manifest.byteLimit / BackupVault.blockSize
        else { throw Failure.invalid }
        let old: Base
        do { old = try Base(db, keys: keys, id: envelope.base) }
        catch is CancellationError { throw CancellationError() }
        catch { throw Failure.base }
        guard old.digest == envelope.baseDigest else { throw Failure.base }
        let version = try summary(envelope.summary, keys: keys)
        guard version.id != old.version.id else { throw Failure.invalid }
        let tag = Data(version.id.uuidString.utf8)
        var applied = false
        try db.run("SELECT body FROM versions WHERE id=?", [tag]) { existing in
            guard existing == envelope.index else { throw Failure.conflict }
            applied = true
        }
        if applied {
            guard try db.value("SELECT summary FROM versions WHERE id=?", [tag]) == envelope.summary else {
                throw Failure.conflict
            }
        } else {
            guard try db.value("SELECT id FROM versions ORDER BY rowid DESC LIMIT 1") == Data(envelope.base.uuidString.utf8)
            else { throw Failure.conflict }
        }

        let index = try BackupVault.decodeIndex(envelope.index, id: version.id, keys: keys)
        var missing = missingObjects(base: old.ids, target: index.paths.values.flatMap { $0 })
        var records: [Data: (offset: Int, object: Object)] = [:]
        var offset = 12 + size
        for entry in envelope.objects {
            guard missing.remove(entry.id) != nil, (29...(BackupVault.blockSize + 28)).contains(entry.length),
                  entry.digest.count == 32 else { throw Failure.invalid }
            records[entry.id] = (offset, entry)
            offset += entry.length
        }
        guard missing.isEmpty, offset == info.st_size else { throw Failure.invalid }
        func payload(_ id: Data) throws -> Data {
            guard let record = records[id] else { return try db.value("SELECT body FROM objects WHERE id=?", [id]) }
            try input.seek(toOffset: UInt64(record.offset))
            let data = try read(record.object.length)
            guard Data(SHA256.hash(data: data)) == record.object.digest else { throw Failure.invalid }
            return data
        }
        // Verify the full candidate without mutating the receiver, even on a repeated import.
        let snapshot = try BackupVault.reconstruct(index, id: version.id, keys: keys, object: payload)
        let result = try VaultDelta(base: old, target: version, envelope: envelope, sealed: sealed,
                                    snapshot: snapshot, manifest: index.manifest, alreadyApplied: applied)
        if apply && !applied {
            for entry in envelope.objects {
                try db.run("INSERT INTO objects VALUES (?,?) ON CONFLICT(id) DO NOTHING",
                           [entry.id, try payload(entry.id)])
            }
            try db.run("INSERT INTO versions VALUES (?,?,?)", [tag, envelope.summary, envelope.index])
        }
        if apply || applied {
            guard try BackupVault.read(db, id: version.id, keys: keys) == snapshot,
                  try db.value("SELECT summary FROM versions WHERE id=?", [tag]) == envelope.summary else {
                throw Failure.invalid
            }
        }
        return result
    }
}
#endif
