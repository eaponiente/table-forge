import Foundation
import SQLite3

// sqlite3_open_v2 flag constants aren't imported as Swift constants.
private let openFlags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE

/// SQLite implementation of ``DatabaseClient`` over the system libsqlite3.
///
/// An actor so all C-API access is serialized on one executor — SQLite
/// handles must not be used from multiple threads concurrently.
actor SQLiteClient: DatabaseClient {
    nonisolated let engine: DatabaseEngine = .sqlite

    private let path: String
    private var db: OpaquePointer?
    private let dialect = SQLDialect(engine: .sqlite)

    init(path: String) {
        self.path = path
    }

    // MARK: - Lifecycle

    func connect() async throws {
        guard db == nil else { return }
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else {
            throw DatabaseError.fileNotFound(path: path)
        }
        guard fm.isReadableFile(atPath: path) else {
            throw DatabaseError.filePermissionDenied(path: path)
        }
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(path, &handle, openFlags, nil)
        guard rc == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite error \(rc)"
            if handle != nil { sqlite3_close_v2(handle) }
            if rc == SQLITE_PERM || rc == SQLITE_READONLY || rc == SQLITE_AUTH {
                throw DatabaseError.filePermissionDenied(path: path)
            }
            throw DatabaseError.connectionFailed(detail: message)
        }
        self.db = handle
        // Sanity check that this is actually a SQLite database.
        do {
            _ = try queryRows("SELECT count(*) FROM sqlite_master")
        } catch {
            sqlite3_close_v2(handle)
            self.db = nil
            throw DatabaseError.connectionFailed(detail: "The file does not look like a SQLite database.")
        }
    }

    func disconnect() async {
        if let db { sqlite3_close_v2(db) }
        db = nil
    }

    func ping() async throws {
        try requireHandle()
        _ = try queryRows("SELECT 1")
    }

    // MARK: - Catalog

    func listDatabases() async throws -> [String] {
        ["main"]
    }

    func listSchemas(database: String) async throws -> [String] {
        []
    }

    func listTables(database: String, schema: String) async throws -> [TableSummary] {
        let result = try queryRows("""
            SELECT name, type FROM sqlite_master
            WHERE type IN ('table','view') AND name NOT LIKE 'sqlite_%'
            ORDER BY name
            """)
        return result.rows.map { row in
            let name = row.values[0].displayString
            let kind: TableKind = row.values[1].displayString == "view" ? .view : .table
            return TableSummary(ref: TableRef(database: "main", name: name, kind: kind))
        }
    }

    func tableDetails(_ ref: TableRef) async throws -> TableDetails {
        let quoted = dialect.quote(ref.name)
        let info = try queryRows("PRAGMA table_info(\(quoted))")
        guard !info.rows.isEmpty else { throw DatabaseError.tableNotFound(name: ref.name) }

        // Detect AUTOINCREMENT from the original CREATE TABLE source.
        let createSQL = try queryRows(
            "SELECT sql FROM sqlite_master WHERE name = \(dialect.literal(.text(ref.name)))"
        ).rows.first?.values.first?.displayString ?? ""
        let hasAutoincrement = createSQL.uppercased().contains("AUTOINCREMENT")

        var columns: [ColumnInfo] = []
        for (i, row) in info.rows.enumerated() {
            // PRAGMA table_info: cid, name, type, notnull, dflt_value, pk
            let name = row.values[1].displayString
            let rawType = row.values[2].displayString
            let notNull = intValue(row.values[3]) == 1
            let defaultValue = row.values[4].isNull ? nil : row.values[4].displayString
            let pkOrdinal = intValue(row.values[5])
            let generic = TypeMapper.generic(forSQLite: rawType)
            columns.append(ColumnInfo(
                name: name,
                rawType: rawType.isEmpty ? "TEXT" : rawType,
                genericType: generic,
                isNullable: !notNull && pkOrdinal == 0,
                isPrimaryKey: pkOrdinal > 0,
                isAutoIncrement: pkOrdinal > 0 && generic == .integer && hasAutoincrement,
                defaultValue: defaultValue,
                ordinal: i
            ))
        }

        var indexes: [IndexInfo] = []
        let indexList = try queryRows("PRAGMA index_list(\(quoted))")
        for row in indexList.rows {
            // index_list: seq, name, unique, origin, partial
            let name = row.values[1].displayString
            let isUnique = intValue(row.values[2]) == 1
            let origin = row.values[3].displayString
            let cols = try queryRows("PRAGMA index_info(\(dialect.quote(name)))")
                .rows.map { $0.values[2].displayString }
            indexes.append(IndexInfo(name: name, columns: cols, isUnique: isUnique, isPrimary: origin == "pk"))
        }

        var foreignKeys: [ForeignKeyInfo] = []
        let fkRows = try queryRows("PRAGMA foreign_key_list(\(quoted))").rows
        // foreign_key_list: id, seq, table, from, to, on_update, on_delete, match
        let grouped = Dictionary(grouping: fkRows) { intValue($0.values[0]) }
        for (id, rows) in grouped.sorted(by: { $0.key < $1.key }) {
            let sorted = rows.sorted { intValue($0.values[1]) < intValue($1.values[1]) }
            guard let first = sorted.first else { continue }
            foreignKeys.append(ForeignKeyInfo(
                name: "fk_\(ref.name)_\(id)",
                columns: sorted.map { $0.values[3].displayString },
                referencedTable: first.values[2].displayString,
                referencedColumns: sorted.map { $0.values[4].displayString },
                onUpdate: first.values[5].displayString,
                onDelete: first.values[6].displayString
            ))
        }

        let count = try? await rowCount(ref, filter: nil)
        return TableDetails(
            ref: ref,
            columns: columns,
            indexes: indexes,
            foreignKeys: foreignKeys,
            rowCount: count,
            sizeBytes: nil,
            storageEngine: nil
        )
    }

    // MARK: - Data

    func rowCount(_ ref: TableRef, filter: RowFilter?) async throws -> Int {
        let sql = "SELECT COUNT(*) FROM \(dialect.qualifiedName(ref))"
            + filterClause(filter, columns: try filterableColumns(ref))
        let result = try queryRows(sql)
        return intValue(result.rows.first?.values.first ?? .integer(0))
    }

    func fetchPage(
        _ ref: TableRef,
        columns: [ColumnInfo],
        page: QueryPage,
        sort: RowSort?,
        filter: RowFilter?
    ) async throws -> QueryResult {
        var sql = "SELECT * FROM \(dialect.qualifiedName(ref))"
        sql += filterClause(filter, columns: columns)
        if let sort {
            sql += " ORDER BY \(dialect.quote(sort.column)) \(sort.ascending ? "ASC" : "DESC")"
        }
        sql += " LIMIT \(page.pageSize) OFFSET \(page.offset)"
        var result = try queryRows(sql)
        if result.rows.isEmpty, result.columnNames.isEmpty {
            result.columnNames = columns.map(\.name)
        }
        return result
    }

    func streamRows(
        _ ref: TableRef,
        columns: [ColumnInfo],
        batchSize: Int,
        handler: @Sendable ([DBRow]) async throws -> Bool
    ) async throws {
        try requireHandle()
        let colList = columns.map { dialect.quote($0.name) }.joined(separator: ", ")
        let sql = "SELECT \(colList) FROM \(dialect.qualifiedName(ref))"
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }

        var batch: [DBRow] = []
        batch.reserveCapacity(batchSize)
        while true {
            let rc = sqlite3_step(statement)
            if rc == SQLITE_ROW {
                batch.append(readRow(statement))
                if batch.count >= batchSize {
                    if try await handler(batch) == false { return }
                    batch.removeAll(keepingCapacity: true)
                }
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw currentError()
            }
        }
        if !batch.isEmpty {
            _ = try await handler(batch)
        }
    }

    // MARK: - Writes

    func execute(_ sql: String) async throws {
        let handle = try requireHandle()
        var errorMessage: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
        if rc != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? "SQLite error \(rc)"
            sqlite3_free(errorMessage)
            throw mapExecError(rc: rc, message: message)
        }
    }

    func insertBatch(_ ref: TableRef, columns: [ColumnInfo], rows: [DBRow]) async throws {
        guard !rows.isEmpty else { return }
        let generator = SQLGenerator(sourceEngine: .sqlite, destinationEngine: .sqlite)
        try await execute(generator.insertStatement(destination: ref, columns: columns, rows: rows))
    }

    func tableExists(_ ref: TableRef) async throws -> Bool {
        let sql = "SELECT COUNT(*) FROM sqlite_master WHERE type IN ('table','view') "
            + "AND name = \(dialect.literal(.text(ref.name)))"
        return intValue(try queryRows(sql).rows.first?.values.first ?? .integer(0)) > 0
    }

    // MARK: - Private helpers

    @discardableResult
    private func requireHandle() throws -> OpaquePointer {
        guard let db else {
            throw DatabaseError.connectionFailed(detail: "The SQLite connection is not open.")
        }
        return db
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        let handle = try requireHandle()
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw DatabaseError.invalidSQL(detail: String(cString: sqlite3_errmsg(handle)))
        }
        return statement
    }

    /// Runs a query and materializes all rows. Callers keep result sets small
    /// (pages, catalogs); bulk reads go through `streamRows`.
    private func queryRows(_ sql: String) throws -> QueryResult {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }

        let columnCount = Int(sqlite3_column_count(statement))
        var names: [String] = []
        for i in 0..<columnCount {
            names.append(String(cString: sqlite3_column_name(statement, Int32(i))))
        }

        var rows: [DBRow] = []
        while true {
            let rc = sqlite3_step(statement)
            if rc == SQLITE_ROW {
                rows.append(readRow(statement))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw currentError()
            }
        }
        return QueryResult(columnNames: names, rows: rows)
    }

    private func readRow(_ statement: OpaquePointer) -> DBRow {
        let columnCount = Int(sqlite3_column_count(statement))
        var values: [DBValue] = []
        values.reserveCapacity(columnCount)
        for i in 0..<columnCount {
            let idx = Int32(i)
            switch sqlite3_column_type(statement, idx) {
            case SQLITE_NULL:
                values.append(.null)
            case SQLITE_INTEGER:
                values.append(.integer(sqlite3_column_int64(statement, idx)))
            case SQLITE_FLOAT:
                values.append(.real(sqlite3_column_double(statement, idx)))
            case SQLITE_BLOB:
                if let bytes = sqlite3_column_blob(statement, idx) {
                    let count = Int(sqlite3_column_bytes(statement, idx))
                    values.append(.blob(Data(bytes: bytes, count: count)))
                } else {
                    values.append(.blob(Data()))
                }
            default: // SQLITE_TEXT
                if let text = sqlite3_column_text(statement, idx) {
                    values.append(.text(String(cString: text)))
                } else {
                    values.append(.null)
                }
            }
        }
        return DBRow(values: values)
    }

    private func filterableColumns(_ ref: TableRef) throws -> [ColumnInfo] {
        let info = try queryRows("PRAGMA table_info(\(dialect.quote(ref.name)))")
        return info.rows.enumerated().map { i, row in
            ColumnInfo(
                name: row.values[1].displayString,
                rawType: row.values[2].displayString,
                genericType: TypeMapper.generic(forSQLite: row.values[2].displayString),
                isNullable: true, isPrimaryKey: false, isAutoIncrement: false,
                defaultValue: nil, ordinal: i
            )
        }
    }

    private func filterClause(_ filter: RowFilter?, columns: [ColumnInfo]) -> String {
        guard let filter, filter.isActive, !columns.isEmpty else { return "" }
        let needle = filter.text
            .replacingOccurrences(of: "'", with: "''")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        let predicates = columns.map {
            "CAST(\(dialect.quote($0.name)) AS TEXT) LIKE '%\(needle)%' ESCAPE '\\'"
        }
        return " WHERE (" + predicates.joined(separator: " OR ") + ")"
    }

    private func currentError() -> DatabaseError {
        guard let db else { return .connectionFailed(detail: "Connection closed.") }
        return .invalidSQL(detail: String(cString: sqlite3_errmsg(db)))
    }

    private func mapExecError(rc: Int32, message: String) -> DatabaseError {
        if rc == SQLITE_READONLY || rc == SQLITE_PERM {
            return .filePermissionDenied(path: path)
        }
        if message.lowercased().contains("already exists") {
            return .tableAlreadyExists(name: message)
        }
        if message.lowercased().contains("no such table") {
            return .tableNotFound(name: message)
        }
        return .invalidSQL(detail: message)
    }

    private func intValue(_ value: DBValue) -> Int {
        switch value {
        case .integer(let v): return Int(v)
        case .real(let v): return Int(v)
        case .text(let s): return Int(s) ?? 0
        case .boolean(let b): return b ? 1 : 0
        default: return 0
        }
    }
}
