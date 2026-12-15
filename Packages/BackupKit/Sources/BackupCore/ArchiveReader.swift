import AppleArchive
import Darwin
import Foundation
import System

public enum ArchiveReader {
    public static func read(from url: URL, password: String) throws -> BackupSnapshot {
        guard ArchiveWriter.passwordBytes.contains(password.utf8.count) else { throw BackupError.archive }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw BackupError.unsafeFile }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= Manifest.byteLimit + 32 * 1024 * 1024,
              let file = ArchiveByteStream.fileStream(fd: FileDescriptor(rawValue: descriptor), automaticClose: false)
        else { throw BackupError.archive }
        defer { try? file.close() }
        guard let context = ArchiveEncryptionContext(from: file),
              context.profile == .hkdf_sha256_aesctr_hmac__scrypt__none else { throw BackupError.archive }
        try context.setPassword(password)
        guard context.decryptAttributes(), context.containerSize == info.st_size,
              context.rawSize <= Manifest.byteLimit + 16 * 1024 * 1024,
              let decrypted = ArchiveByteStream.decryptionStream(readingFrom: file, encryptionContext: context),
              let stream = ArchiveStream.decodeStream(readingFrom: decrypted) else { throw BackupError.archive }
        defer {
            try? stream.close()
            try? decrypted.close()
        }
        var entries: [String: Data] = [:]
        var remainingSource = Manifest.sourceLimit
        var remainingText = Manifest.transcriptLimit
        while let header = try stream.readHeader() {
            try Task.checkCancellation()
            guard header.count == 3, header.entryType == .regularFile,
                  case .string(_, let path)? = header.field(forKey: .init("PAT")),
                  Manifest.isAllowedPath(path), entries[path] == nil,
                  case .blob(_, let size, _)? = header.field(forKey: .init("DAT")),
                  entries.count < Manifest.entryLimit,
                  path != Manifest.filename || size <= Manifest.manifestLimit else { throw BackupError.archive }
            if path.contains("/source/") {
                guard size <= remainingSource else { throw BackupError.archive }
                remainingSource -= Int(size)
            } else {
                guard size <= remainingText else { throw BackupError.archive }
                remainingText -= Int(size)
            }
            var blob = Data(count: Int(size))
            try blob.withUnsafeMutableBytes { try stream.readBlob(key: .init("DAT"), into: $0) }
            entries[path] = blob
        }
        try stream.close()
        var trailing: UInt8 = 0
        let count = try withUnsafeMutableBytes(of: &trailing) { try decrypted.read(into: $0) }
        guard count == 0 else { throw BackupError.archive }
        try decrypted.close()
        return try Manifest.decode(entries)
    }
}
