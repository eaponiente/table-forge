import Foundation
import Logging
import NIOCore
import NIOSSL
import PostgresNIO

/// PostgreSQL implementation of ``DatabaseClient`` on top of PostgresNIO.
///
/// A PostgreSQL session is bound to one database; ``ConnectionSession``
/// creates one client per browsed database.
actor PostgresClient: DatabaseClient {
    nonisolated let engine: DatabaseEngine = .postgresql

    private let host: String
    private let port: Int
    private let username: String
    private let password: String?
    private let database: String
    private let sslMode: SSLMode

    private var connection: PostgresConnection?
    private let dialect = SQLDialect(engine: .postgresql)
    private let logger = Logger(label: "tableclone.postgres")
    private static let connectionIDGenerator = ManagedAtomicCounter()

    /// Schemas hidden from the explorer.
    private static let systemSchemas: Set<String> = ["pg_catalog", "information_schema", "pg_toast"]

    init(host: String, port: Int, username: String, password: String?, database: String, sslMode: SSLMode) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        // "postgres" exists on effectively every server and is a safe default.
        self.database = database.isEmpty ? "postgres" : database
        self.sslMode = sslMode
    }

    // MARK: - Lifecycle

    func connect() async throws {
        guard connection == nil || connection?.isClosed == true else { return }
        do {
            let tls: PostgresConnection.Configuration.TLS
            switch sslMode {
            case .disabled:
                tls = .disable
            case .required:
                tls = .require(try NIOSSLContext(configuration: .makeClientConfiguration()))
            case .requiredTrustAll:
                var config = TLSConfiguration.makeClientConfiguration()
                config.certificateVerification = .none
                tls = .require(try NIOSSLContext(configuration: config))
            }
            let config = PostgresConnection.Configuration(
                host: host,
                port: port,
                username: username,
                password: password,
                database: database,
                tls: tls
            )
            connection = try await PostgresConnection.connect(
                on: NIOResources.group.any(),
                configuration: config,
                id: Self.connectionIDGenerator.next(),
                logger: logger
            )
        } catch {
            throw DatabaseError.wrap(error, engine: .postgresql, whileConnecting: true)
        }
    }

    func disconnect() async {
        if let connection, !connection.isClosed {
            try? await connection.close()
        }
        connection = nil
    }

    func ping() async throws {
        _ = try await query("SELECT 1")
    }

    // MARK: - Catalog

    func listDatabases() async throws -> [String] {
        let result = try await query("SELECT datname FROM pg_database WHERE datistemplate = false ORDER BY datname")
        return result.rows.map { $0.values[0].displayString }
    }

    func listSchemas(database: String) async throws -> [String] {
        let result = try await query("""
            SELECT nspname FROM pg_namespace
            WHERE nspname NOT LIKE 'pg_%' AND nspname <> 'information_schema'
            ORDER BY nspname
            """)
        return result.rows.map { $0.values[0].displayString }
    }

    func listTables(database: String, schema: String) async throws -> [TableSummary] {
        let sql = """
            SELECT c.relname,
                   c.relkind::text,
                   CASE WHEN c.reltuples >= 0 THEN c.reltuples::bigint ELSE NULL END,
                   pg_total_relation_size(c.oid)
            FROM pg_class c
            JOIN pg_namespace n ON n.oid = c.relnamespace
            WHERE n.nspname = \(literal(schema)) AND c.relkind IN ('r', 'p', 'v', 'm')
            ORDER BY c.relname
            """
        return try await query(sql).rows.map { row in
            let relkind = row.values[1].displayString
            let kind: TableKind = (relkind == "v" || relkind == "m") ? .view : .table
            return TableSummary(
                ref: TableRef(database: database, schema: schema, name: row.values[0].displayString, kind: kind),
                estimatedRowCount: kind == .table ? intOrNil(row.values[2]) : nil,
                sizeBytes: kind == .table ? intOrNil(row.values[3]) : nil,
                storageEngine: nil
            )
        }
    }

    func tableDetails(_ ref: TableRef) async throws -> TableDetails {
        let schema = ref.schema.isEmpty ? "public" : ref.schema

        let columnsSQL = """
            SELECT a.attname,
                   format_type(a.atttypid, a.atttypmod),
                   NOT a.attnotnull,
                   pg_get_expr(d.adbin, d.adrelid),
                   a.attnum::int4,
                   (a.attidentity <> '')
            FROM pg_attribute a
            JOIN pg_class c ON c.oid = a.attrelid
            JOIN pg_namespace n ON n.oid = c.relnamespace
            LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
            WHERE n.nspname = \(literal(schema)) AND c.relname = \(literal(ref.name))
              AND a.attnum > 0 AND NOT a.attisdropped
            ORDER BY a.attnum
            """
        let columnRows = try await query(columnsSQL).rows
        guard !columnRows.isEmpty else { throw DatabaseError.tableNotFound(name: ref.displayPath) }

        let pkSQL = """
            SELECT a.attname
            FROM pg_index ix
            JOIN pg_class t ON t.oid = ix.indrelid
            JOIN pg_namespace n ON n.oid = t.relnamespace
            JOIN pg_attribute a ON a.attrelid = t.oid AND a.attnum = ANY(ix.indkey)
            WHERE ix.indisprimary AND n.nspname = \(literal(schema)) AND t.relname = \(literal(ref.name))
            """
        let pkColumns = Set(try await query(pkSQL).rows.map { $0.values[0].displayString })

        let columns = columnRows.enumerated().map { i, row -> ColumnInfo in
            let name = row.values[0].displayString
            let rawType = row.values[1].displayString
            let defaultExpr = row.values[3].isNull ? nil : row.values[3].displayString
            let isIdentity = boolValue(row.values[5])
            return ColumnInfo(
                name: name,
                rawType: rawType,
                genericType: TypeMapper.generic(forPostgres: rawType),
                isNullable: boolValue(row.values[2]),
                isPrimaryKey: pkColumns.contains(name),
                isAutoIncrement: isIdentity || (defaultExpr?.hasPrefix("nextval(") ?? false),
                defaultValue: defaultExpr,
                ordinal: i
            )
        }

        let indexSQL = """
            SELECT i.relname, ix.indisunique, ix.indisprimary, a.attname
            FROM pg_index ix
            JOIN pg_class t ON t.oid = ix.indrelid
            JOIN pg_class i ON i.oid = ix.indexrelid
            JOIN pg_namespace n ON n.oid = t.relnamespace
            JOIN pg_attribute a ON a.attrelid = t.oid AND a.attnum = ANY(ix.indkey)
            WHERE n.nspname = \(literal(schema)) AND t.relname = \(literal(ref.name))
            ORDER BY i.relname, array_position(ix.indkey::int2[], a.attnum)
            """
        var indexes: [IndexInfo] = []
        for row in try await query(indexSQL).rows {
            let name = row.values[0].displayString
            let column = row.values[3].displayString
            if let i = indexes.firstIndex(where: { $0.name == name }) {
                indexes[i].columns.append(column)
            } else {
                indexes.append(IndexInfo(
                    name: name,
                    columns: [column],
                    isUnique: boolValue(row.values[1]),
                    isPrimary: boolValue(row.values[2])
                ))
            }
        }

        let fkSQL = """
            SELECT conname, pg_get_constraintdef(oid)
            FROM pg_constraint
            WHERE contype = 'f' AND conrelid = (
                SELECT c.oid FROM pg_class c
                JOIN pg_namespace n ON n.oid = c.relnamespace
                WHERE n.nspname = \(literal(schema)) AND c.relname = \(literal(ref.name))
            )
            ORDER BY conname
            """
        let foreignKeys = try await query(fkSQL).rows.compactMap { row in
            Self.parseForeignKey(name: row.values[0].displayString, definition: row.values[1].displayString)
        }

        let statsSQL = """
            SELECT CASE WHEN c.reltuples >= 0 THEN c.reltuples::bigint ELSE NULL END,
                   pg_total_relation_size(c.oid)
            FROM pg_class c
            JOIN pg_namespace n ON n.oid = c.relnamespace
            WHERE n.nspname = \(literal(schema)) AND c.relname = \(literal(ref.name))
            """
        let stats = try await query(statsSQL).rows.first

        return TableDetails(
            ref: TableRef(database: ref.database, schema: schema, name: ref.name, kind: ref.kind),
            columns: columns,
            indexes: indexes,
            foreignKeys: foreignKeys,
            rowCount: stats.flatMap { intOrNil($0.values[0]) },
            sizeBytes: stats.flatMap { intOrNil($0.values[1]) },
            storageEngine: nil
        )
    }

    /// Parses `pg_get_constraintdef` output, e.g.
    /// `FOREIGN KEY (a, b) REFERENCES public.other(x, y) ON DELETE CASCADE`.
    static func parseForeignKey(name: String, definition: String) -> ForeignKeyInfo? {
        let pattern = #"FOREIGN KEY \(([^)]+)\) REFERENCES\s+(\S+?)\(([^)]+)\)(.*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(
                  in: definition, range: NSRange(definition.startIndex..., in: definition)
              ),
              match.numberOfRanges == 5,
              let colsRange = Range(match.range(at: 1), in: definition),
              let tableRange = Range(match.range(at: 2), in: definition),
              let refColsRange = Range(match.range(at: 3), in: definition),
              let tailRange = Range(match.range(at: 4), in: definition)
        else { return nil }

        func splitColumns(_ s: Substring) -> [String] {
            s.split(separator: ",").map {
                $0.trimmingCharacters(in: CharacterSet(charactersIn: " \""))
            }
        }
        // Strip an optional schema qualifier from the referenced table.
        let refTable = String(definition[tableRange])
            .split(separator: ".").last.map {
                $0.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            } ?? String(definition[tableRange])

        let tail = definition[tailRange]
        func rule(after keyword: String) -> String? {
            guard let range = tail.range(of: keyword) else { return nil }
            let rest = tail[range.upperBound...].trimmingCharacters(in: .whitespaces)
            for candidate in ["CASCADE", "SET NULL", "SET DEFAULT", "RESTRICT", "NO ACTION"]
            where rest.hasPrefix(candidate) {
                return candidate
            }
            return nil
        }

        return ForeignKeyInfo(
            name: name,
            columns: splitColumns(definition[colsRange]),
            referencedTable: refTable,
            referencedColumns: splitColumns(definition[refColsRange]),
            onUpdate: rule(after: "ON UPDATE"),
            onDelete: rule(after: "ON DELETE")
        )
    }

    // MARK: - Data

    func rowCount(_ ref: TableRef, filter: RowFilter?) async throws -> Int {
        var sql = "SELECT COUNT(*) FROM \(dialect.qualifiedName(ref))"
        if let filter, filter.isActive {
            let details = try await tableDetails(ref)
            sql += filterClause(filter, columns: details.columns)
        }
        return intOrNil(try await query(sql).rows.first?.values.first ?? .integer(0)) ?? 0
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
        var result = try await query(sql)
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
        let connection = try activeConnection()
        let colList = columns.map { dialect.quote($0.name) }.joined(separator: ", ")
        let sql = "SELECT \(colList) FROM \(dialect.qualifiedName(ref))"
        do {
            let rows = try await connection.query(PostgresQuery(unsafeSQL: sql), logger: logger)
            var batch: [DBRow] = []
            batch.reserveCapacity(batchSize)
            for try await row in rows {
                try Task.checkCancellation()
                batch.append(Self.dbRow(from: row.makeRandomAccess()).0)
                if batch.count >= batchSize {
                    if try await handler(batch) == false { return }
                    batch.removeAll(keepingCapacity: true)
                }
            }
            if !batch.isEmpty {
                _ = try await handler(batch)
            }
        } catch {
            throw DatabaseError.wrap(error, engine: .postgresql)
        }
    }

    // MARK: - Writes

    func execute(_ sql: String) async throws {
        _ = try await query(sql)
    }

    func insertBatch(_ ref: TableRef, columns: [ColumnInfo], rows: [DBRow]) async throws {
        guard !rows.isEmpty else { return }
        let generator = SQLGenerator(sourceEngine: .postgresql, destinationEngine: .postgresql)
        try await execute(generator.insertStatement(destination: ref, columns: columns, rows: rows))
    }

    func tableExists(_ ref: TableRef) async throws -> Bool {
        let schema = ref.schema.isEmpty ? "public" : ref.schema
        let sql = """
            SELECT COUNT(*) FROM pg_class c
            JOIN pg_namespace n ON n.oid = c.relnamespace
            WHERE n.nspname = \(literal(schema)) AND c.relname = \(literal(ref.name))
              AND c.relkind IN ('r', 'p', 'v', 'm')
            """
        return (intOrNil(try await query(sql).rows.first?.values.first ?? .integer(0)) ?? 0) > 0
    }

    // MARK: - Private

    private func activeConnection() throws -> PostgresConnection {
        guard let connection, !connection.isClosed else {
            throw DatabaseError.networkInterrupted(detail: "The PostgreSQL connection is closed.")
        }
        return connection
    }

    private func query(_ sql: String) async throws -> QueryResult {
        let connection = try activeConnection()
        do {
            let rows = try await connection.query(PostgresQuery(unsafeSQL: sql), logger: logger)
            var names: [String] = []
            var converted: [DBRow] = []
            for try await row in rows {
                let (dbRow, columnNames) = Self.dbRow(from: row.makeRandomAccess())
                if names.isEmpty { names = columnNames }
                converted.append(dbRow)
            }
            return QueryResult(columnNames: names, rows: converted)
        } catch {
            throw DatabaseError.wrap(error, engine: .postgresql)
        }
    }

    private static func dbRow(from row: PostgresRandomAccessRow) -> (DBRow, [String]) {
        var values: [DBValue] = []
        var names: [String] = []
        values.reserveCapacity(row.count)
        for i in 0..<row.count {
            let cell = row[i]
            names.append(cell.columnName)
            values.append(dbValue(from: cell))
        }
        return (DBRow(values: values), names)
    }

    private static func dbValue(from cell: PostgresCell) -> DBValue {
        guard cell.bytes != nil else { return .null }
        do {
            switch cell.dataType {
            case .bool:
                return .boolean(try cell.decode(Bool.self, context: .default))
            case .int2:
                return .integer(Int64(try cell.decode(Int16.self, context: .default)))
            case .int4:
                return .integer(Int64(try cell.decode(Int32.self, context: .default)))
            case .int8:
                return .integer(try cell.decode(Int64.self, context: .default))
            case .float4:
                return .real(Double(try cell.decode(Float.self, context: .default)))
            case .float8:
                return .real(try cell.decode(Double.self, context: .default))
            case .numeric:
                let decimal = try cell.decode(Decimal.self, context: .default)
                return .decimal("\(decimal)")
            case .uuid:
                return .text(try cell.decode(UUID.self, context: .default).uuidString.lowercased())
            case .date, .timestamp, .timestamptz:
                return .date(try cell.decode(Date.self, context: .default))
            case .text, .varchar, .name, .bpchar:
                return .text(try cell.decode(String.self, context: .default))
            case .bytea:
                if var buffer = cell.bytes, let bytes = buffer.readBytes(length: buffer.readableBytes) {
                    return .blob(Data(bytes))
                }
                return .null
            default:
                return fallbackTextValue(cell)
            }
        } catch {
            return fallbackTextValue(cell)
        }
    }

    /// Last-resort decoding: render whatever bytes we have as text. Handles
    /// json/jsonb, enums, intervals and other types without a native decoder.
    private static func fallbackTextValue(_ cell: PostgresCell) -> DBValue {
        guard var buffer = cell.bytes else { return .null }
        if cell.dataType == .jsonb, cell.format == .binary, buffer.readableBytes > 0 {
            _ = buffer.readInteger(as: UInt8.self) // jsonb version byte
        }
        guard let string = buffer.readString(length: buffer.readableBytes) else { return .null }
        return .text(string)
    }

    private func filterClause(_ filter: RowFilter?, columns: [ColumnInfo]) -> String {
        guard let filter, filter.isActive, !columns.isEmpty else { return "" }
        let needle = filter.text
            .replacingOccurrences(of: "'", with: "''")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        let predicates = columns
            .filter { $0.genericType != .blob }
            .map { "\(dialect.quote($0.name))::text ILIKE '%\(needle)%' ESCAPE '\\'" }
        guard !predicates.isEmpty else { return "" }
        return " WHERE (" + predicates.joined(separator: " OR ") + ")"
    }

    private func literal(_ s: String) -> String {
        dialect.literal(.text(s))
    }

    private func intOrNil(_ value: DBValue) -> Int? {
        switch value {
        case .integer(let v): return Int(v)
        case .real(let v): return Int(v)
        case .decimal(let s), .text(let s): return Int(s)
        default: return nil
        }
    }

    private func boolValue(_ value: DBValue) -> Bool {
        switch value {
        case .boolean(let b): return b
        case .integer(let v): return v != 0
        case .text(let s): return s == "t" || s == "true"
        default: return false
        }
    }
}

/// Minimal thread-safe counter for PostgresNIO connection IDs.
final class ManagedAtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}
