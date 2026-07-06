import Foundation
import Logging
import MySQLNIO
import NIOCore
import NIOSSL

/// MySQL implementation of ``DatabaseClient`` on top of MySQLNIO.
actor MySQLClient: DatabaseClient {
    nonisolated let engine: DatabaseEngine = .mysql

    private let host: String
    private let port: Int
    private let username: String
    private let password: String?
    private let defaultDatabase: String
    private let sslMode: SSLMode

    private var connection: MySQLConnection?
    private let dialect = SQLDialect(engine: .mysql)
    private let logger = Logger(label: "tableclone.mysql")

    /// System schemas hidden from the explorer.
    private static let systemDatabases: Set<String> = [
        "information_schema", "performance_schema", "mysql", "sys",
    ]

    init(host: String, port: Int, username: String, password: String?, database: String, sslMode: SSLMode) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        // MySQL requires *a* schema in the handshake; information_schema is
        // always present and readable.
        self.defaultDatabase = database.isEmpty ? "information_schema" : database
        self.sslMode = sslMode
    }

    // MARK: - Lifecycle

    func connect() async throws {
        guard connection == nil || connection?.isClosed == true else { return }
        do {
            let address = try SocketAddress.makeAddressResolvingHost(host, port: port)
            let tls: TLSConfiguration?
            switch sslMode {
            case .disabled:
                tls = nil
            case .required:
                tls = .makeClientConfiguration()
            case .requiredTrustAll:
                var config = TLSConfiguration.makeClientConfiguration()
                config.certificateVerification = .none
                tls = config
            }
            connection = try await MySQLConnection.connect(
                to: address,
                username: username,
                database: defaultDatabase,
                password: password,
                tlsConfiguration: tls,
                serverHostname: sslMode == .disabled ? nil : host,
                logger: logger,
                on: NIOResources.group.any()
            ).get()
        } catch {
            throw DatabaseError.wrap(error, engine: .mysql, whileConnecting: true)
        }
    }

    func disconnect() async {
        if let connection, !connection.isClosed {
            try? await connection.close().get()
        }
        connection = nil
    }

    func ping() async throws {
        _ = try await query("SELECT 1")
    }

    // MARK: - Catalog

    func listDatabases() async throws -> [String] {
        let result = try await query("SHOW DATABASES")
        return result.rows
            .map { $0.values[0].displayString }
            .filter { !Self.systemDatabases.contains($0.lowercased()) }
            .sorted()
    }

    func listSchemas(database: String) async throws -> [String] {
        [] // MySQL databases *are* schemas; the explorer shows one level.
    }

    func listTables(database: String, schema: String) async throws -> [TableSummary] {
        let sql = """
            SELECT TABLE_NAME, TABLE_TYPE, TABLE_ROWS, DATA_LENGTH + INDEX_LENGTH, ENGINE
            FROM information_schema.TABLES
            WHERE TABLE_SCHEMA = \(literal(database))
            ORDER BY TABLE_NAME
            """
        return try await query(sql).rows.map { row in
            let kind: TableKind = row.values[1].displayString.contains("VIEW") ? .view : .table
            return TableSummary(
                ref: TableRef(database: database, name: row.values[0].displayString, kind: kind),
                estimatedRowCount: kind == .table ? intOrNil(row.values[2]) : nil,
                sizeBytes: kind == .table ? intOrNil(row.values[3]) : nil,
                storageEngine: row.values[4].isNull ? nil : row.values[4].displayString
            )
        }
    }

    func tableDetails(_ ref: TableRef) async throws -> TableDetails {
        let columnsSQL = """
            SELECT COLUMN_NAME, COLUMN_TYPE, IS_NULLABLE, COLUMN_KEY, EXTRA, COLUMN_DEFAULT, ORDINAL_POSITION
            FROM information_schema.COLUMNS
            WHERE TABLE_SCHEMA = \(literal(ref.database)) AND TABLE_NAME = \(literal(ref.name))
            ORDER BY ORDINAL_POSITION
            """
        let columnRows = try await query(columnsSQL).rows
        guard !columnRows.isEmpty else { throw DatabaseError.tableNotFound(name: ref.displayPath) }

        let columns = columnRows.map { row in
            let rawType = row.values[1].displayString
            return ColumnInfo(
                name: row.values[0].displayString,
                rawType: rawType,
                genericType: TypeMapper.generic(forMySQL: rawType),
                isNullable: row.values[2].displayString.uppercased() == "YES",
                isPrimaryKey: row.values[3].displayString.uppercased() == "PRI",
                isAutoIncrement: row.values[4].displayString.lowercased().contains("auto_increment"),
                defaultValue: row.values[5].isNull ? nil : row.values[5].displayString,
                ordinal: intOrNil(row.values[6]) ?? 0
            )
        }

        let indexSQL = """
            SELECT INDEX_NAME, NON_UNIQUE, COLUMN_NAME
            FROM information_schema.STATISTICS
            WHERE TABLE_SCHEMA = \(literal(ref.database)) AND TABLE_NAME = \(literal(ref.name))
            ORDER BY INDEX_NAME, SEQ_IN_INDEX
            """
        var indexes: [IndexInfo] = []
        for row in try await query(indexSQL).rows {
            let name = row.values[0].displayString
            let column = row.values[2].displayString
            if let i = indexes.firstIndex(where: { $0.name == name }) {
                indexes[i].columns.append(column)
            } else {
                indexes.append(IndexInfo(
                    name: name,
                    columns: [column],
                    isUnique: intOrNil(row.values[1]) == 0,
                    isPrimary: name.uppercased() == "PRIMARY"
                ))
            }
        }

        let fkSQL = """
            SELECT k.CONSTRAINT_NAME, k.COLUMN_NAME, k.REFERENCED_TABLE_NAME, k.REFERENCED_COLUMN_NAME,
                   r.UPDATE_RULE, r.DELETE_RULE
            FROM information_schema.KEY_COLUMN_USAGE k
            JOIN information_schema.REFERENTIAL_CONSTRAINTS r
              ON r.CONSTRAINT_NAME = k.CONSTRAINT_NAME AND r.CONSTRAINT_SCHEMA = k.TABLE_SCHEMA
            WHERE k.TABLE_SCHEMA = \(literal(ref.database)) AND k.TABLE_NAME = \(literal(ref.name))
              AND k.REFERENCED_TABLE_NAME IS NOT NULL
            ORDER BY k.CONSTRAINT_NAME, k.ORDINAL_POSITION
            """
        var foreignKeys: [ForeignKeyInfo] = []
        for row in try await query(fkSQL).rows {
            let name = row.values[0].displayString
            if let i = foreignKeys.firstIndex(where: { $0.name == name }) {
                foreignKeys[i].columns.append(row.values[1].displayString)
                foreignKeys[i].referencedColumns.append(row.values[3].displayString)
            } else {
                foreignKeys.append(ForeignKeyInfo(
                    name: name,
                    columns: [row.values[1].displayString],
                    referencedTable: row.values[2].displayString,
                    referencedColumns: [row.values[3].displayString],
                    onUpdate: row.values[4].displayString,
                    onDelete: row.values[5].displayString
                ))
            }
        }

        let statsSQL = """
            SELECT TABLE_ROWS, DATA_LENGTH + INDEX_LENGTH, ENGINE
            FROM information_schema.TABLES
            WHERE TABLE_SCHEMA = \(literal(ref.database)) AND TABLE_NAME = \(literal(ref.name))
            """
        let stats = try await query(statsSQL).rows.first

        return TableDetails(
            ref: ref,
            columns: columns,
            indexes: indexes,
            foreignKeys: foreignKeys,
            rowCount: stats.flatMap { intOrNil($0.values[0]) },
            sizeBytes: stats.flatMap { intOrNil($0.values[1]) },
            storageEngine: stats.flatMap { $0.values[2].isNull ? nil : $0.values[2].displayString }
        )
    }

    // MARK: - Data

    func rowCount(_ ref: TableRef, filter: RowFilter?) async throws -> Int {
        var sql = "SELECT COUNT(*) FROM \(dialect.qualifiedName(ref))"
        if let filter, filter.isActive {
            let details = try await tableDetails(ref)
            sql += filterClause(filter, columns: details.columns)
        }
        let result = try await query(sql)
        return intOrNil(result.rows.first?.values.first ?? .integer(0)) ?? 0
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
        var result = try await query(sql, expectedColumns: columns)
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
        // MySQLNIO's simpleQuery materializes results, so stream in
        // LIMIT/OFFSET batches, ordered by the primary key (when there is
        // one) so pagination is stable.
        let colList = columns.map { dialect.quote($0.name) }.joined(separator: ", ")
        let pk = columns.filter(\.isPrimaryKey).map { dialect.quote($0.name) }
        let orderBy = pk.isEmpty ? "" : " ORDER BY \(pk.joined(separator: ", "))"

        var offset = 0
        while true {
            try Task.checkCancellation()
            let sql = "SELECT \(colList) FROM \(dialect.qualifiedName(ref))\(orderBy)"
                + " LIMIT \(batchSize) OFFSET \(offset)"
            let batch = try await query(sql, expectedColumns: columns).rows
            if batch.isEmpty { break }
            if try await handler(batch) == false { return }
            if batch.count < batchSize { break }
            offset += batch.count
        }
    }

    // MARK: - Writes

    func execute(_ sql: String) async throws {
        _ = try await query(sql)
    }

    func insertBatch(_ ref: TableRef, columns: [ColumnInfo], rows: [DBRow]) async throws {
        guard !rows.isEmpty else { return }
        let generator = SQLGenerator(sourceEngine: .mysql, destinationEngine: .mysql)
        try await execute(generator.insertStatement(destination: ref, columns: columns, rows: rows))
    }

    func tableExists(_ ref: TableRef) async throws -> Bool {
        let sql = """
            SELECT COUNT(*) FROM information_schema.TABLES
            WHERE TABLE_SCHEMA = \(literal(ref.database)) AND TABLE_NAME = \(literal(ref.name))
            """
        return (intOrNil(try await query(sql).rows.first?.values.first ?? .integer(0)) ?? 0) > 0
    }

    // MARK: - Private

    private func activeConnection() throws -> MySQLConnection {
        guard let connection, !connection.isClosed else {
            throw DatabaseError.networkInterrupted(detail: "The MySQL connection is closed.")
        }
        return connection
    }

    /// Runs a query and converts rows to engine-independent values.
    /// `expectedColumns` improves blob-vs-text disambiguation when known.
    private func query(_ sql: String, expectedColumns: [ColumnInfo]? = nil) async throws -> QueryResult {
        let connection = try activeConnection()
        do {
            let rows = try await connection.simpleQuery(sql).get()
            guard let first = rows.first else { return QueryResult(columnNames: [], rows: []) }

            let names = first.columnDefinitions.map(\.name)
            let blobColumns = Set((expectedColumns ?? []).filter { $0.genericType == .blob }.map(\.name))
            let converted = rows.map { row in
                DBRow(values: row.columnDefinitions.map { def in
                    Self.dbValue(row.column(def.name), treatAsBlob: blobColumns.contains(def.name))
                })
            }
            return QueryResult(columnNames: names, rows: converted)
        } catch {
            throw DatabaseError.wrap(error, engine: .mysql)
        }
    }

    private static func dbValue(_ data: MySQLData?, treatAsBlob: Bool) -> DBValue {
        guard let data else { return .null }
        if data.buffer == nil { return .null }

        if treatAsBlob {
            if var buffer = data.buffer, let bytes = buffer.readBytes(length: buffer.readableBytes) {
                return .blob(Data(bytes))
            }
            return .null
        }

        switch data.type {
        case .null:
            return .null
        case .tiny, .short, .long, .int24, .longlong, .year, .bit:
            if let v = data.int { return .integer(Int64(v)) }
            return data.string.map { .text($0) } ?? .null
        case .float, .double:
            if let v = data.double { return .real(v) }
            return data.string.map { .text($0) } ?? .null
        case .decimal, .newdecimal:
            return data.string.map { .decimal($0) } ?? .null
        case .timestamp, .datetime, .date, .newdate:
            // Prefer the textual form so we don't shift timezones on display.
            if let s = data.string, !s.isEmpty { return .text(s) }
            if let d = data.date { return .date(d) }
            return .null
        case .time:
            return data.string.map { .text($0) } ?? .null
        case .json:
            return data.string.map { .text($0) } ?? .null
        default:
            if let s = data.string { return .text(s) }
            if var buffer = data.buffer, let bytes = buffer.readBytes(length: buffer.readableBytes) {
                return .blob(Data(bytes))
            }
            return .null
        }
    }

    private func filterClause(_ filter: RowFilter?, columns: [ColumnInfo]) -> String {
        guard let filter, filter.isActive, !columns.isEmpty else { return "" }
        let needle = filter.text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "''")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        let predicates = columns
            .filter { $0.genericType != .blob }
            .map { "CAST(\(dialect.quote($0.name)) AS CHAR) LIKE '%\(needle)%'" }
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
}
