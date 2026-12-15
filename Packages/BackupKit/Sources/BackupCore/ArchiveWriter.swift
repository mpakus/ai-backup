import AppleArchive
import Darwin
import Foundation
import System

public enum ArchiveWriter {
    public static let passwordBytes = BackupVault.passwordBytes

    public static func write(_ snapshot: BackupSnapshot, to destination: URL, password: String) throws {
        guard passwordBytes.contains(password.utf8.count) else { throw BackupError.password }
        let entries = try Manifest.encode(snapshot)
        let temporary = destination.deletingLastPathComponent().appending(path: ".ai-backup-\(UUID()).tmp")
        let descriptor = try ExclusiveFile.create(temporary)
        defer {
            close(descriptor)
            try? FileManager.default.removeItem(at: temporary)
        }

        let context = ArchiveEncryptionContext(profile: .hkdf_sha256_aesctr_hmac__scrypt__none,
                                               compressionAlgorithm: .lzfse)
        try context.setPassword(password)
        guard let file = ArchiveByteStream.fileStream(fd: FileDescriptor(rawValue: descriptor), automaticClose: false),
              let encrypted = ArchiveByteStream.encryptionStream(writingTo: file, encryptionContext: context),
              let archive = ArchiveStream.encodeStream(writingTo: encrypted) else { throw BackupError.archive }
        do {
            for path in entries.keys.sorted() {
                try Task.checkCancellation()
                guard let data = entries[path] else { throw BackupError.archive }
                let header = ArchiveHeader()
                header.append(.uint(key: .init("TYP"), value: UInt64(ArchiveHeader.EntryType.regularFile.rawValue)))
                header.append(.string(key: .init("PAT"), value: path))
                header.append(.blob(key: .init("DAT"), size: UInt64(data.count)))
                try archive.writeHeader(header)
                try data.withUnsafeBytes { try archive.writeBlob(key: .init("DAT"), from: $0) }
            }
            try archive.close()
            try encrypted.close()
            try file.close()
        } catch {
            try? archive.close()
            try? encrypted.close()
            try? file.close()
            throw error
        }
        guard fsync(descriptor) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        guard try ArchiveReader.read(from: temporary, password: password) == snapshot else { throw BackupError.archive }
        try Task.checkCancellation()
        try ExclusiveFile.publish(temporary, as: destination)
    }
}

enum ExclusiveFile {
    static func create(_ url: URL) throws -> Int32 {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw failure() }
        return fd
    }

    static func publish(_ temporary: URL, as destination: URL) throws {
        guard renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) == 0 else { throw failure() }
    }

    private static func failure() -> any Error {
        let code = errno
        return code == EEXIST ? BackupError.exists : POSIXError(.init(rawValue: code) ?? .EIO)
    }
}
