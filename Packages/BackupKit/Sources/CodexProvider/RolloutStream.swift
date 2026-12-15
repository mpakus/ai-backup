import BackupCore
import Foundation
import libzstd

enum RolloutStream {
    static let sourceLimit = 192 * 1024 * 1024
    static let decodedLimit = 512 * 1024 * 1024

    static func read(_ path: String, in reader: SnapshotReader, expected: FileFingerprint,
                     preview: Bool, keepSource: Bool = true, consume: (Data) throws -> Bool) throws -> Data {
        let decoder = path.hasSuffix(".zst") ? try ZstdDecoder() : nil
        var source = Data()
        var decoded = 0
        var stopped = false

        func accept(_ bytes: Data) throws -> Bool {
            try Task.checkCancellation()
            guard bytes.count <= decodedLimit - decoded else { throw BackupError.limit }
            decoded += bytes.count
            let more = try consume(bytes)
            stopped = preview && (!more || decoded >= 1024 * 1024)
            return !stopped
        }

        try reader.stream(path, expected: expected, limit: sourceLimit) { chunk in
            if !preview && keepSource { source.append(chunk) }
            if let decoder { return try decoder.feed(chunk, consume: accept) }
            return try accept(chunk)
        }
        if let decoder, !stopped && !decoder.finished { throw RolloutError.invalidCompression }
        return source
    }
}

enum RolloutError: LocalizedError {
    case invalidCompression

    var errorDescription: String? { "The compressed Codex chat is damaged or incomplete." }
}

private final class ZstdDecoder {
    private let context: OpaquePointer
    private var buffer = Data(count: 64 * 1024)
    private(set) var finished = false

    init() throws {
        guard let context = ZSTD_createDStream() else { throw BackupError.limit }
        self.context = context
        let result = ZSTD_DCtx_setParameter(context, ZSTD_d_windowLogMax, 26)
        guard ZSTD_isError(result) == 0 else { throw RolloutError.invalidCompression }
    }

    deinit { ZSTD_freeDStream(context) }

    func feed(_ chunk: Data, consume: (Data) throws -> Bool) throws -> Bool {
        try chunk.withUnsafeBytes { bytes in
            var input = ZSTD_inBuffer(src: bytes.baseAddress, size: bytes.count, pos: 0)
            var full = false
            repeat {
                let written = try buffer.withUnsafeMutableBytes { storage in
                    var output = ZSTD_outBuffer(dst: storage.baseAddress, size: storage.count, pos: 0)
                    let result = ZSTD_decompressStream(context, &output, &input)
                    guard ZSTD_isError(result) == 0 else { throw RolloutError.invalidCompression }
                    finished = result == 0
                    return output.pos
                }
                if written > 0, try !consume(buffer.prefix(written)) { return false }
                full = written == buffer.count
            } while input.pos < input.size || (full && !finished)
            return true
        }
    }
}
