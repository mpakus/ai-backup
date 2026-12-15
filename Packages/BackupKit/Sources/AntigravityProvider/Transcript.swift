import BackupCore
import Foundation
import SQLite3

struct Transcript {
    var messages: [ChatMessage] = []
    var notes: [String] = []

    func agrees(with log: Self) -> Bool {
        messages.elementsEqual(log.messages) { original, copy in
            guard original.role == copy.role else { return false }
            if original.role != .user { return original.text == copy.text }
            // The log wraps the prompt in USER_REQUEST tags with surrounding newlines.
            return original.text.trimmingCharacters(in: .whitespacesAndNewlines)
                == copy.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    mutating func warn(_ note: String) {
        if !notes.contains(note) { notes.append(note) }
    }

    static func database(_ history: SQLiteHistory, id: String) throws -> Self {
        let tables = try history.rows("""
            SELECT name FROM pragma_table_list WHERE schema='main' AND type='table'
            AND name IN ('steps', 'trajectory_meta','parent_references')
            """).compactMap { $0[0] }
        guard tables.contains("steps"), tables.contains("trajectory_meta"),
              try history.rows("PRAGMA quick_check(1)") == [["ok"]],
              try history.rows("SELECT lower(cascade_id) FROM trajectory_meta LIMIT 2") == [[id.lowercased()]]
        else { throw BackupError.unsupported }

        var result = Transcript()
        let child = try history.rows("SELECT 1 FROM steps WHERE has_subtrajectory <> 0 LIMIT 1")
        if !child.isEmpty {
            result.warn("Linked child trajectories are outside this chat backup.")
        }
        if tables.contains("parent_references"),
           try !history.rows("SELECT 1 FROM parent_references LIMIT 1").isEmpty {
            result.warn("This trajectory references a parent. Its earlier history may be separate.")
        }
        let sql = """
            SELECT idx, step_type, status, step_format, step_payload FROM steps
            WHERE step_type IN (14,15) ORDER BY idx LIMIT 100001
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(history.database, sql, -1, &statement, nil) == SQLITE_OK, let statement
        else { throw BackupError.unsupported }
        defer { sqlite3_finalize(statement) }
        var last: Int64 = -1
        var bytes = 0
        var count = 0
        while true {
            try Task.checkCancellation()
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw BackupError.unsafeFile }
            count += 1
            let index = sqlite3_column_int64(statement, 0)
            guard count <= 100_000, index > last, sqlite3_column_int(statement, 3) == 0
            else { throw BackupError.unsupported }
            last = index
            guard sqlite3_column_int(statement, 2) == 3 else {
                result.warn("An unfinished or failed step was omitted from the reader.")
                continue
            }
            let type = Int(sqlite3_column_int(statement, 1))
            guard let blob = sqlite3_column_blob(statement, 4) else { throw BackupError.unsupported }
            let size = Int(sqlite3_column_bytes(statement, 4))
            bytes += size
            guard bytes <= 128 * 1024 * 1024 else { throw BackupError.limit }
            if let message = try Step.message(Data(bytes: blob, count: size), type: type) {
                result.messages.append(message)
            } else if type == 14 {
                result.warn("A user step contained no readable text.")
            }
        }
        guard !result.messages.isEmpty else { throw BackupError.noMessages }
        return result
    }

    static func log(_ data: Data) throws -> Self {
        var result = Transcript()
        var turns: [Int: ChatMessage] = [:]
        var start = data.startIndex
        var lines = 0
        while start < data.endIndex {
            try Task.checkCancellation()
            let end = data[start...].firstIndex(of: 10) ?? data.endIndex
            let line = data[start..<end]
            start = end + 1
            if line.isEmpty { continue }
            lines += 1
            guard lines <= 100_000 else { throw BackupError.limit }
            guard let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let index = row["step_index"] as? Int, index >= 0,
                  let source = row["source"] as? String, let type = row["type"] as? String else {
                result.warn("An unreadable transcript line was skipped.")
                continue
            }
            let role: ChatMessage.Role
            switch (source, type) {
            case ("USER_EXPLICIT", "USER_INPUT"): role = .user
            case ("MODEL", "PLANNER_RESPONSE"): role = .assistant
            default: continue
            }
            if row["media"] != nil { result.warn("Linked media files are not included.") }
            if row["truncated_fields"] != nil { result.warn("Some transcript fields were truncated.") }
            guard row["status"] as? String == "DONE" else {
                result.warn("An unfinished or failed step was omitted from the reader.")
                continue
            }
            guard var text = row["content"] as? String else {
                if role == .user { result.warn("A user step contained no readable text.") }
                continue
            }
            if role == .user && text.hasPrefix("<USER_REQUEST>") {
                guard let end = text.range(of: "</USER_REQUEST>", options: .backwards) else {
                    result.warn("An incomplete user request was skipped.")
                    continue
                }
                text = String(text[..<end.lowerBound].dropFirst("<USER_REQUEST>".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard text.contains(where: { !$0.isWhitespace }) else { continue }
            if turns[index] != nil { result.warn("A repeated transcript step was replaced by its latest entry.") }
            turns[index] = ChatMessage(role: role, text: text)
        }
        result.messages = turns.keys.sorted().compactMap { turns[$0] }
        guard !result.messages.isEmpty else { throw BackupError.noMessages }
        return result
    }
}
