import BackupCore

extension SQLiteHistory {
    func validateLayout() throws {
        let tables = try rows("""
            SELECT name FROM pragma_table_list WHERE schema = 'main' AND type = 'table'
            AND name COLLATE BINARY IN ('composerHeaders', 'cursorDiskKV');
            """)
        guard tables.count == 2,
              try containsColumns(["composerId", "workspaceId", "isArchived", "isSubagent", "value"],
                                  in: "composerHeaders"),
              try containsColumns(["key", "value"], in: "cursorDiskKV") else { throw BackupError.unsupported }
        guard try rows("PRAGMA quick_check(1)") == [["ok"]] else { throw HistoryError.integrity }
    }

    private func containsColumns(_ required: Set<String>, in table: String) throws -> Bool {
        let columns = try rows("SELECT name FROM pragma_table_info(?)", key: table).compactMap { $0[0] }
        return required.isSubset(of: Set(columns))
    }
}
