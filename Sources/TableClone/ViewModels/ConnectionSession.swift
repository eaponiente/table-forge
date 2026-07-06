import Foundation
import Observation

/// Live state for one saved connection: the driver client(s), connection
/// status, and the lazily-loaded catalog tree shown in the explorer.
@MainActor
@Observable
final class ConnectionSession: Identifiable {
    /// Identifies a database/schema level in the explorer tree.
    struct Scope: Hashable {
        var database: String
        var schema: String
    }

    var config: ConnectionConfig
    private(set) var status: ConnectionStatus = .disconnected

    private(set) var databases: [String] = []
    private(set) var schemasByDatabase: [String: [String]] = [:]
    private(set) var tablesByScope: [Scope: [TableSummary]] = [:]
    private(set) var loadingScopes: Set<Scope> = []
    /// Explorer table-name filter, applied instantly to loaded scopes.
    var tableSearchText = ""

    private let factory: any DatabaseClientFactory
    private let store: ConnectionStore
    private let logs: LogService
    /// Clients keyed by database name. PostgreSQL binds a session to one
    /// database, so browsing another database opens a sibling client;
    /// MySQL and SQLite always use the primary client (key "").
    private var clients: [String: any DatabaseClient] = [:]

    /// Stable identity mirroring `config.id` (the config itself is main-actor state).
    nonisolated let id: UUID

    init(config: ConnectionConfig, factory: any DatabaseClientFactory, store: ConnectionStore, logs: LogService) {
        self.id = config.id
        self.config = config
        self.factory = factory
        self.store = store
        self.logs = logs
    }

    var isConnected: Bool { status == .connected }

    // MARK: - Lifecycle

    func connect() async {
        guard status != .connecting else { return }
        status = .connecting
        logs.info("Connecting…", connection: config.name)
        do {
            let client = try factory.makeClient(config: config, password: store.password(for: config))
            try await client.connect()
            clients = ["": client]
            status = .connected
            logs.success("Connected", connection: config.name)
            await loadDatabases()
        } catch {
            let dbError = (error as? DatabaseError) ?? .wrap(error, engine: config.engine, whileConnecting: true)
            status = .failed(message: dbError.errorDescription ?? "Unknown error")
            logs.error(dbError.errorDescription ?? "\(error)", connection: config.name)
        }
    }

    func disconnect() async {
        for client in clients.values {
            await client.disconnect()
        }
        clients = [:]
        databases = []
        schemasByDatabase = [:]
        tablesByScope = [:]
        status = .disconnected
        logs.info("Disconnected", connection: config.name)
    }

    /// Returns a connected client appropriate for `database`.
    func client(forDatabase database: String) async throws -> any DatabaseClient {
        guard let primary = clients[""] else {
            throw DatabaseError.networkInterrupted(detail: "Not connected.")
        }
        // Only PostgreSQL needs per-database clients, and only when browsing
        // a database other than the one the primary session is bound to.
        guard config.engine == .postgresql, !database.isEmpty, database != primaryDatabaseName else {
            return primary
        }
        if let existing = clients[database] { return existing }
        var override = config
        override.database = database
        let client = try factory.makeClient(config: override, password: store.password(for: config))
        try await client.connect()
        clients[database] = client
        return client
    }

    private var primaryDatabaseName: String {
        switch config.engine {
        case .postgresql: return config.database.isEmpty ? "postgres" : config.database
        case .mysql, .sqlite: return config.database
        }
    }

    // MARK: - Catalog loading

    func loadDatabases() async {
        guard let client = clients[""] else { return }
        do {
            databases = try await client.listDatabases()
        } catch {
            logs.error("Failed to list databases: \(error.localizedDescription)", connection: config.name)
        }
    }

    func loadSchemas(database: String) async {
        do {
            let client = try await client(forDatabase: database)
            schemasByDatabase[database] = try await client.listSchemas(database: database)
        } catch {
            logs.error("Failed to list schemas in \(database): \(error.localizedDescription)", connection: config.name)
        }
    }

    func loadTables(database: String, schema: String) async {
        let scope = Scope(database: database, schema: schema)
        guard !loadingScopes.contains(scope) else { return }
        loadingScopes.insert(scope)
        defer { loadingScopes.remove(scope) }
        do {
            let client = try await client(forDatabase: database)
            tablesByScope[scope] = try await client.listTables(database: database, schema: schema)
        } catch {
            logs.error(
                "Failed to list tables in \(database)\(schema.isEmpty ? "" : ".\(schema)"): \(error.localizedDescription)",
                connection: config.name
            )
        }
    }

    /// Force-reloads one scope (Refresh in the context menu).
    func refreshTables(database: String, schema: String) {
        Task { await loadTables(database: database, schema: schema) }
    }

    /// Tables for a scope, filtered by the live search text.
    func visibleTables(database: String, schema: String) -> [TableSummary]? {
        guard let tables = tablesByScope[Scope(database: database, schema: schema)] else { return nil }
        let needle = tableSearchText.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return tables }
        return tables.filter { $0.ref.name.localizedCaseInsensitiveContains(needle) }
    }
}
