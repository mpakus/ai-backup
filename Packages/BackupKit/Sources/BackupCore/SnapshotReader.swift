import Darwin
import Foundation

public struct FileFingerprint: Equatable, Sendable {
    private let device: dev_t
    private let inode: ino_t
    private let seconds: Int
    private let nanos: Int
    private let changeSeconds: Int
    private let changeNanos: Int
    public let bytes: Int64

    fileprivate init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        seconds = info.st_mtimespec.tv_sec
        nanos = info.st_mtimespec.tv_nsec
        changeSeconds = info.st_ctimespec.tv_sec
        changeNanos = info.st_ctimespec.tv_nsec
        bytes = info.st_size
    }

    fileprivate func sameFile(as other: Self) -> Bool { device == other.device && inode == other.inode }
}

public struct SnapshotReader: Sendable {
    private let root: URL
    package var rootName: String { root.lastPathComponent }
    private let rootIdentity: FileFingerprint

    public init(root: URL) throws {
        guard root.isFileURL else { throw BackupError.unsafeFile }
        let canonical = root.resolvingSymlinksInPath()
        let fd = open(canonical.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Self.openError() }
        defer { close(fd) }
        self.root = canonical
        rootIdentity = try Self.fingerprint(fd, type: S_IFDIR)
    }

    public func children(_ path: String = "") throws -> [String] {
        let fd = try openPath(path, directory: true)
        guard let dir = fdopendir(fd) else { close(fd); throw BackupError.unsafeFile }
        defer { closedir(dir) }
        var names: [String] = []
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 { throw BackupError.unsafeFile }
                return names.sorted()
            }
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { bytes in
                String(bytes: bytes.prefix { $0 != 0 }, encoding: .utf8)
            }
            guard let name else { throw BackupError.unsafeFile }
            if name != "." && name != ".." { names.append(name) }
            guard names.count <= 100_000 else { throw BackupError.limit }
        }
    }

    public func isEmptyOrBackupOnly() throws -> Bool {
        try children().allSatisfy { name in
            let lower = name.lowercased()
            return name == ".DS_Store" || lower.hasSuffix(".aibackup") || lower.hasSuffix(".aivault") || lower.hasSuffix(".aidelta")
        }
    }

    public func directoryFingerprint(_ path: String = "") throws -> FileFingerprint {
        let fd = try openPath(path, directory: true)
        defer { close(fd) }
        return try Self.fingerprint(fd, type: S_IFDIR)
    }

    public func fingerprint(_ path: String) throws -> FileFingerprint {
        let fd = try openPath(path, directory: false)
        defer { close(fd) }
        return try Self.fingerprint(fd, type: S_IFREG)
    }

    public func read(_ path: String, expected: FileFingerprint? = nil, limit: Int) throws -> Data {
        var data = Data()
        try stream(path, expected: expected, limit: limit) {
            data.append($0)
            return true
        }
        return data
    }

    public func copy(_ path: String, to destination: URL, expected: FileFingerprint, limit: Int) throws {
        let fd = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try stream(path, expected: expected, limit: limit) {
                try handle.write(contentsOf: $0)
                return true
            }
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    // Return false to finish a metadata probe early, still checking the file identity.
    package func stream(_ path: String, expected: FileFingerprint?, limit: Int,
                        consume: (Data) throws -> Bool) throws {
        let fd = try openPath(path, directory: false)
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        let before = try Self.fingerprint(fd, type: S_IFREG)
        if let expected, expected != before { throw BackupError.changed }
        guard before.bytes >= 0, before.bytes <= limit else { throw BackupError.limit }
        var size = 0
        var stopped = false
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            guard chunk.count <= limit - size else { throw BackupError.limit }
            size += chunk.count
            if try !consume(chunk) {
                stopped = true
                break
            }
        }
        guard stopped || size == before.bytes,
              try Self.fingerprint(fd, type: S_IFREG) == before,
              try fingerprint(path) == before else { throw BackupError.changed }
    }

    private func openPath(_ path: String, directory: Bool) throws -> Int32 {
        // File paths are byte-delimited even when a combining mark follows a slash.
        let parts = path.isEmpty ? [] : path.utf8.split(separator: 0x2f, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        guard !parts.isEmpty || directory,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.utf8.contains(0) })
        else { throw BackupError.unsafeFile }
        var fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Self.openError() }
        do {
            guard try Self.fingerprint(fd, type: S_IFDIR).sameFile(as: rootIdentity) else {
                throw BackupError.changed
            }
            for (index, part) in parts.enumerated() {
                let requireDirectory = index < parts.count - 1 || directory
                let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | (requireDirectory ? O_DIRECTORY : 0)
                let next = openat(fd, part, flags)
                guard next >= 0 else { throw Self.openError() }
                close(fd)
                fd = next
            }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    private static func openError() -> any Error {
        let code = errno
        if code == ENOENT { return CocoaError(.fileNoSuchFile) }
        if code == EACCES || code == EPERM { return CocoaError(.fileReadNoPermission) }
        return BackupError.unsafeFile
    }

    private static func fingerprint(_ fd: Int32, type: mode_t) throws -> FileFingerprint {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == type else {
            throw BackupError.unsafeFile
        }
        return FileFingerprint(info)
    }
}
