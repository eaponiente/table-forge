import Foundation
import Observation

/// Composition root and top-level state.
///
/// Owns the dependency graph (store, keychain, client factory, log service)
/// and the per-connection sessions. Injected into the view tree via
/// `.environment`.
@MainActor
@Observable
final class AppModel {
    let store: ConnectionStore
    let logs: LogService
    let factory: any DatabaseClientFactory
    let workspace: WorkspaceViewModel

    private(set) var sessions: [UUID: ConnectionSession] = [:]

    // MARK: UI routing

    /// Connection being created/edited in the sheet, `nil` when hidden.
    var editingConnection: ConnectionConfig?
    var editingIsNew = false
    /// Active clone workflow, `nil` when the sheet is hidden.
    var cloneViewModel: CloneViewModel?
    /// Modal error presentation.
    var presentedError: PresentedError?
    var showLogPanel = true
    /// Table details shown in the "Table Information" popover/sheet.
    var inspectedTable: TableDetails?

    struct PresentedError: Identifiable {
        let id = UUID()
        var title: String
        var message: String
        var suggestion: String?
    }

    init(
        passwordStore: any PasswordStore = KeychainService(),
        factory: any DatabaseClientFactory = DefaultDatabaseClientFactory()
    ) {
        let logs = LogService()
        self.logs = logs
        self.store = ConnectionStore(passwordStore: passwordStore)
        self.factory = factory
        self.workspace = WorkspaceViewModel()
    }

    // MARK: - Sessions

    func session(for configID: UUID) -> ConnectionSession? {
        sessions[configID]
    }

    /// Connects (or reconnects) a saved connection and loads its databases.
    func connect(_ config: ConnectionConfig) {
        let session = sessions[config.id] ?? ConnectionSession(config: config, factory: factory, store: store, logs: logs)
        session.config = config
        sessions[config.id] = session
        Task {
            await session.connect()
            if case .connected = session.status {
                store.markUsed(config)
                workspace.restoreTabs(for: session)
            }
        }
    }

    func disconnect(_ config: ConnectionConfig) {
        guard let session = sessions[config.id] else { return }
        workspace.closeTabs(sessionID: config.id, rememberForRestore: true)
        Task { await session.disconnect() }
    }

    /// One-off connectivity check used by the editor's "Test Connection".
    nonisolated func testConnection(_ config: ConnectionConfig, password: String?) async -> Result<Void, DatabaseError> {
        do {
            let client = try factory.makeClient(config: config, password: password)
            try await client.connect()
            try await client.ping()
            await client.disconnect()
            return .success(())
        } catch let error as DatabaseError {
            return .failure(error)
        } catch {
            return .failure(.wrap(error, engine: config.engine, whileConnecting: true))
        }
    }

    // MARK: - Connection CRUD helpers

    func beginNewConnection(engine: DatabaseEngine) {
        editingIsNew = true
        editingConnection = ConnectionConfig(engine: engine)
    }

    func beginEdit(_ config: ConnectionConfig) {
        editingIsNew = false
        editingConnection = config
    }

    func delete(_ config: ConnectionConfig) {
        disconnect(config)
        sessions[config.id] = nil
        workspace.closeTabs(sessionID: config.id, rememberForRestore: false)
        store.delete(config)
        logs.info("Deleted connection “\(config.name)”")
    }

    func duplicate(_ config: ConnectionConfig) {
        do {
            let copy = try store.duplicate(config)
            logs.info("Duplicated connection “\(config.name)” as “\(copy.name)”")
        } catch {
            present(error, title: "Could Not Duplicate Connection")
        }
    }

    // MARK: - Table actions

    func openTable(_ ref: TableRef, session: ConnectionSession, inNewTab: Bool = false) {
        workspace.openTable(ref, session: session, inNewTab: inNewTab)
    }

    func beginClone(of ref: TableRef, from session: ConnectionSession) {
        cloneViewModel = CloneViewModel(sourceSession: session, sourceTable: ref, app: self)
    }

    func inspectTable(_ ref: TableRef, session: ConnectionSession) {
        Task {
            do {
                let client = try await session.client(forDatabase: ref.database)
                inspectedTable = try await client.tableDetails(ref)
            } catch {
                present(error, title: "Could Not Load Table Information")
            }
        }
    }

    // MARK: - Errors

    func present(_ error: Error, title: String) {
        let dbError = (error as? DatabaseError) ?? .internalError(detail: error.localizedDescription)
        presentedError = PresentedError(
            title: title,
            message: dbError.errorDescription ?? "An unknown error occurred.",
            suggestion: dbError.recoverySuggestion
        )
        logs.error("\(title): \(dbError.errorDescription ?? "\(error)")")
    }
}
