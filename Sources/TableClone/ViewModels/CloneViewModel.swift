import Foundation
import Observation

/// Drives the clone sheet: destination selection, options, SQL preview,
/// confirmation, execution with progress, and cancellation.
@MainActor
@Observable
final class CloneViewModel: Identifiable {
    enum Step {
        case configure
        case preview
        case running
        case finished
    }

    let id = UUID()
    let sourceSession: ConnectionSession
    let sourceTable: TableRef
    private unowned let app: AppModel

    // Configuration
    var destinationConnectionID: UUID
    var destinationDatabase = ""
    var destinationSchema = ""
    var destinationTableName: String
    var options = CloneOptions()

    // Loaded destination catalog
    private(set) var destinationDatabases: [String] = []
    private(set) var destinationSchemas: [String] = []
    private(set) var isLoadingDestination = false

    // Flow
    private(set) var step: Step = .configure
    private(set) var previewSQL = ""
    private(set) var progress = CloneProgress()
    private(set) var summary: CloneService.Summary?
    private(set) var failureMessage: String?
    var validationMessage: String?

    private var sourceDetails: TableDetails?
    private var runTask: Task<Void, Never>?
    /// Client connected to the destination for the duration of the workflow.
    private var destinationClient: (any DatabaseClient)?
    private var destinationSession: ConnectionSession?

    init(sourceSession: ConnectionSession, sourceTable: TableRef, app: AppModel) {
        self.sourceSession = sourceSession
        self.sourceTable = sourceTable
        self.app = app
        self.destinationConnectionID = sourceSession.id
        self.destinationTableName = "\(sourceTable.name)_copy"
        Task { await destinationChanged() }
    }

    /// Connections whose engine can receive a clone from the source.
    var compatibleDestinations: [ConnectionConfig] {
        app.store.connections.filter { sourceSession.config.engine.canClone(to: $0.engine) }
    }

    var destinationConfig: ConnectionConfig? {
        app.store.connection(id: destinationConnectionID)
    }

    var estimatedRows: Int? { sourceDetails?.rowCount }

    /// Foreign keys can only be carried on same-engine clones.
    var foreignKeysAvailable: Bool {
        destinationConfig.map { $0.engine == sourceSession.config.engine } ?? false
    }

    // MARK: - Destination loading

    func destinationChanged() async {
        guard let config = destinationConfig else { return }
        isLoadingDestination = true
        defer { isLoadingDestination = false }
        validationMessage = nil
        destinationDatabases = []
        destinationSchemas = []
        do {
            let session = destinationSessionFor(config)
            if !session.isConnected {
                await session.connect()
                guard session.isConnected else {
                    validationMessage = "Could not connect to the destination. Check the connection and try again."
                    return
                }
            }
            destinationSession = session
            destinationDatabases = session.databases
            if destinationDatabase.isEmpty || !destinationDatabases.contains(destinationDatabase) {
                destinationDatabase = defaultDatabase(for: config)
            }
            await databaseChanged()
        }
    }

    func databaseChanged() async {
        guard let config = destinationConfig, config.engine == .postgresql, let session = destinationSession else {
            destinationSchemas = []
            destinationSchema = ""
            return
        }
        await session.loadSchemas(database: destinationDatabase)
        destinationSchemas = session.schemasByDatabase[destinationDatabase] ?? []
        if destinationSchema.isEmpty || !destinationSchemas.contains(destinationSchema) {
            destinationSchema = destinationSchemas.contains("public") ? "public" : (destinationSchemas.first ?? "")
        }
    }

    private func destinationSessionFor(_ config: ConnectionConfig) -> ConnectionSession {
        if config.id == sourceSession.id { return sourceSession }
        if let existing = app.session(for: config.id) { return existing }
        let session = ConnectionSession(config: config, factory: app.factory, store: app.store, logs: app.logs)
        return session
    }

    private func defaultDatabase(for config: ConnectionConfig) -> String {
        if destinationDatabases.contains(sourceTable.database) { return sourceTable.database }
        if destinationDatabases.contains(config.database) { return config.database }
        return destinationDatabases.first ?? ""
    }

    // MARK: - Plan / preview

    var plan: ClonePlan? {
        guard let destConfig = destinationConfig else { return nil }
        let destRef = TableRef(
            database: destConfig.engine == .sqlite ? "main" : destinationDatabase,
            schema: destConfig.engine == .postgresql ? destinationSchema : "",
            name: destinationTableName.trimmingCharacters(in: .whitespaces)
        )
        return ClonePlan(
            sourceConnection: sourceSession.config,
            destinationConnection: destConfig,
            sourceTable: sourceTable,
            destinationTable: destRef,
            options: options,
            estimatedRows: estimatedRows
        )
    }

    /// Validates and advances to the SQL preview.
    func showPreview() {
        guard let plan else {
            validationMessage = "Choose a destination connection."
            return
        }
        if let problem = plan.validationError {
            validationMessage = problem
            return
        }
        validationMessage = nil
        Task {
            do {
                let sourceClient = try await sourceSession.client(forDatabase: sourceTable.database)
                let details = try await sourceClient.tableDetails(sourceTable)
                sourceDetails = details
                let generator = SQLGenerator(
                    sourceEngine: plan.sourceConnection.engine,
                    destinationEngine: plan.destinationConnection.engine
                )
                previewSQL = generator.previewScript(
                    details: details, destination: plan.destinationTable, options: options
                )
                step = .preview
            } catch {
                app.present(error, title: "Could Not Prepare Clone")
            }
        }
    }

    func backToConfigure() {
        guard step == .preview else { return }
        step = .configure
    }

    // MARK: - Execution

    func start() {
        guard let plan, runTask == nil else { return }
        step = .running
        progress = CloneProgress()
        failureMessage = nil
        app.logs.info(
            "Clone started: \(sourceTable.displayPath) → "
            + "\(plan.destinationConnection.name)/\(plan.destinationTable.displayPath) "
            + "(\(options.mode.displayName))",
            connection: sourceSession.config.name
        )

        runTask = Task { [weak self] in
            guard let self else { return }
            do {
                let sourceClient = try await sourceSession.client(forDatabase: sourceTable.database)
                let destClient = try await resolveDestinationClient(plan: plan, sourceClient: sourceClient)
                let service = CloneService()
                let result = try await service.run(
                    plan: plan,
                    source: sourceClient,
                    destination: destClient
                ) { progress in
                    Task { @MainActor [weak self] in
                        self?.progress = progress
                    }
                }
                summary = result
                progress.phase = .finished
                step = .finished
                app.logs.success(
                    "Clone finished: \(result.rowsCopied.formatted()) rows in "
                    + String(format: "%.1fs", result.elapsed),
                    connection: sourceSession.config.name
                )
            } catch is CancellationError {
                progress.phase = .cancelled
                step = .finished
                app.logs.warning("Clone cancelled", connection: sourceSession.config.name)
            } catch {
                let dbError = (error as? DatabaseError) ?? .wrap(error, engine: plan.destinationConnection.engine)
                if case .cancelled = dbError {
                    progress.phase = .cancelled
                } else {
                    failureMessage = [dbError.errorDescription, dbError.recoverySuggestion]
                        .compactMap { $0 }.joined(separator: "\n\n")
                    progress.phase = .failed(dbError.errorDescription ?? "Unknown error")
                    app.logs.error(
                        "Clone failed: \(dbError.errorDescription ?? "\(error)")",
                        connection: sourceSession.config.name
                    )
                }
                step = .finished
            }
            if let dedicated = dedicatedDestinationClient {
                await dedicated.disconnect()
                dedicatedDestinationClient = nil
            }
            runTask = nil
        }
    }

    private func resolveDestinationClient(
        plan: ClonePlan,
        sourceClient: any DatabaseClient
    ) async throws -> any DatabaseClient {
        guard let session = destinationSession else {
            throw DatabaseError.connectionFailed(detail: "The destination is not connected.")
        }
        var client = try await session.client(forDatabase: plan.destinationTable.database)
        // PostgreSQL streams the source SELECT over the wire; writing through
        // the same connection while the cursor is open can deadlock. Give the
        // destination its own short-lived connection in that case. (SQLite and
        // MySQL are safe: one serialized handle / discrete batched reads.)
        if plan.destinationConnection.engine == .postgresql, client === sourceClient {
            var override = plan.destinationConnection
            override.database = plan.destinationTable.database
            let dedicated = try app.factory.makeClient(
                config: override, password: app.store.password(for: plan.destinationConnection)
            )
            try await dedicated.connect()
            dedicatedDestinationClient = dedicated
            client = dedicated
        }
        destinationClient = client
        return client
    }

    /// Set when the clone needed its own destination connection; closed after the run.
    private var dedicatedDestinationClient: (any DatabaseClient)?

    func cancel() {
        runTask?.cancel()
    }

    /// Refreshes the destination's explorer listing after a successful clone.
    func refreshDestinationExplorer() {
        guard let plan else { return }
        destinationSession?.refreshTables(
            database: plan.destinationTable.database,
            schema: plan.destinationTable.schema
        )
    }
}
