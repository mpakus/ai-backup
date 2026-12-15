import BackupCore
import Foundation

// Only the two visible message types in the Antigravity App step_format 0 layout.
enum Step {
    static func message(_ bytes: Data, type: Int) throws -> ChatMessage? {
        var payload: Data?
        var kind: Int?
        var status: Int?
        try fields(bytes) { number, integer, value in
            switch number {
            case 1: kind = integer
            case 4: status = integer
            case type == 14 ? 19 : 20: payload = value
            default: break
            }
        }
        guard kind == type, status == 3, let payload else { throw BackupError.unsupported }
        var text: String?
        var display: String?
        try fields(payload) { number, _, value in
            guard let value, !value.isEmpty else { return }
            if type == 14 && number == 2 || type == 15 && number == 1 {
                guard let decoded = String(data: value, encoding: .utf8) else { throw BackupError.unsupported }
                text = decoded
            } else if type == 15 && number == 8 {
                display = String(data: value, encoding: .utf8)
            }
        }
        // A planner response may consist solely of tool calls or internal reasoning.
        guard let content = display ?? text, content.contains(where: { !$0.isWhitespace }) else { return nil }
        return ChatMessage(role: type == 14 ? .user : .assistant, text: content)
    }

    private static func fields(_ bytes: Data, visit: (Int, Int?, Data?) throws -> Void) throws {
        var cursor = bytes.startIndex
        func varint() throws -> UInt64 {
            var result: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                guard cursor < bytes.endIndex else { throw BackupError.unsupported }
                let byte = bytes[cursor]
                cursor += 1
                if shift == 63 && byte > 1 { throw BackupError.unsupported }
                result |= UInt64(byte & 127) << shift
                if byte < 128 { return result }
            }
            throw BackupError.unsupported
        }
        while cursor < bytes.endIndex {
            try Task.checkCancellation()
            let tag = try varint()
            guard tag >= 8, tag <= UInt32.max else { throw BackupError.unsupported }
            let number = Int(tag >> 3)
            switch tag & 7 {
            case 0: try visit(number, Int(exactly: varint()), nil)
            case 1, 5:
                let size = tag & 7 == 1 ? 8 : 4
                guard size <= bytes.endIndex - cursor else { throw BackupError.unsupported }
                cursor += size
            case 2:
                let count = try varint()
                guard count <= bytes.endIndex - cursor else { throw BackupError.unsupported }
                let end = cursor + Int(count)
                try visit(number, nil, bytes[cursor..<end])
                cursor = end
            default: throw BackupError.unsupported
            }
        }
    }
}
