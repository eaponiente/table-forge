import Foundation

/// Abstraction over a single live database connection.
///
/// One client == one open session against one server/file. All three engine
/// implementations (`MySQLClient`, `PostgresClient`, `SQLiteClient`) conform,
/// and everything above this layer — view models, the clone service, the
/// explorer — is engine-agnostic.
protocol DatabaseClient: AnyObject, Sendable {
    var engine: DatabaseEngine { get }

    // MARK: Lifecycle
    func connect() async throws
    func disconnect() async
    /// Cheap round-trip used by "Test Connection".
    func ping() async throws

    // MARK: Catalog browsing
    /// Databases visible to the user. SQLite returns a single pseudo-database.
    func listDatabases() async throws -> [String]
    /// Schemas within a database. Empty for engines without schemas.
    func listSchemas(database: String) async throws -> [String]
    /// Tables and views within a database/schema.
    func listTables(database: String, schema: String) async throws -> [TableSummary]

    // MARK: Table metadata
    func tableDetails(_ ref: TableRef) async throws -> TableDetails

    // MARK: Data access
    /// Exact row count via `SELECT COUNT(*)`. Can be slow on huge tables, so
    /// callers should prefer `TableSummary.estimatedRowCount` for display.
    func rowCount(_ ref: TableRef, filter: RowFilter?) async throws -> Int

    /// One page of rows for the data grid.
    func fetchPage(
        _ ref: TableRef,
        columns: [ColumnInfo],
        page: QueryPage,
        sort: RowSort?,
        filter: RowFilter?
    ) async throws -> QueryResult

    /// Streams the whole table in batches for cloning. The handler returns
    /// `false` to stop early (cancellation). Implementations must keep memory
    /// bounded — at most a batch or two in flight.
    func streamRows(
        _ ref: TableRef,
        columns: [ColumnInfo],
        batchSize: Int,
        handler: @Sendable ([DBRow]) async throws -> Bool
    ) async throws

    // MARK: Writes (used by the clone destination side)
    /// Executes a single DDL/DML statement.
    func execute(_ sql: String) async throws
    /// Inserts a batch of rows into `ref` using a single multi-row INSERT.
    func insertBatch(_ ref: TableRef, columns: [ColumnInfo], rows: [DBRow]) async throws
    /// Whether a table with this name already exists at the destination.
    func tableExists(_ ref: TableRef) async throws -> Bool
}

/// Creates clients from saved configs. Injected so tests can substitute fakes.
protocol DatabaseClientFactory: Sendable {
    /// `password` is resolved from the Keychain by the caller; SQLite ignores it.
    func makeClient(config: ConnectionConfig, password: String?) throws -> any DatabaseClient
}
