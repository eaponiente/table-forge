import Foundation
import Observation

/// Form state for creating/editing a connection, including the password
/// (which round-trips with the Keychain, never the JSON store) and the
/// inline "Test Connection" flow.
@MainActor
@Observable
final class ConnectionEditorModel {
    enum TestState: Equatable {
        case idle
        case testing
        case success
        case failure(String)
    }

    var config: ConnectionConfig
    var password: String
    private(set) var testState: TestState = .idle
    private(set) var saveError: String?

    private let isNew: Bool
    private unowned let app: AppModel
    private var testTask: Task<Void, Never>?

    init(config: ConnectionConfig, isNew: Bool, app: AppModel) {
        self.config = config
        self.isNew = isNew
        self.app = app
        self.password = isNew ? "" : (app.store.password(for: config) ?? "")
    }

    var title: String { isNew ? "New \(config.engine.displayName) Connection" : "Edit Connection" }

    var canSave: Bool { config.validationError == nil }

    func test() {
        guard config.validationError == nil else {
            testState = .failure(config.validationError ?? "Invalid settings")
            return
        }
        testState = .testing
        let snapshot = config
        let password = self.password
        testTask?.cancel()
        testTask = Task { [weak self] in
            guard let self else { return }
            let result = await app.testConnection(snapshot, password: password.isEmpty ? nil : password)
            guard !Task.isCancelled else { return }
            switch result {
            case .success:
                testState = .success
                app.logs.success("Test connection succeeded", connection: snapshot.name)
            case .failure(let error):
                let message = [error.errorDescription, error.recoverySuggestion]
                    .compactMap { $0 }.joined(separator: " ")
                testState = .failure(message)
                app.logs.error("Test connection failed: \(message)", connection: snapshot.name)
            }
        }
    }

    /// Saves the connection; returns true when the sheet should close.
    func save() -> Bool {
        if let problem = config.validationError {
            saveError = problem
            return false
        }
        do {
            try app.store.save(config, password: password.isEmpty ? nil : password)
            app.logs.info("\(isNew ? "Created" : "Updated") connection “\(config.name)”")
            return true
        } catch {
            saveError = error.localizedDescription
            return false
        }
    }
}
