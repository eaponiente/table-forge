import Foundation

/// SSL/TLS behaviour for network connections.
enum SSLMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Plain TCP, no TLS.
    case disabled
    /// TLS with full certificate verification.
    case required
    /// TLS but accept self-signed / unverifiable certificates.
    case requiredTrustAll

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .disabled: return "Disabled"
        case .required: return "Required (verify certificate)"
        case .requiredTrustAll: return "Required (trust any certificate)"
        }
    }
}

/// A saved database connection.
///
/// The password is intentionally **not** part of this value and never touches
/// disk as plaintext — it lives in the Keychain, keyed by ``id``.
/// See ``KeychainService``.
struct ConnectionConfig: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var engine: DatabaseEngine
    var name: String

    // Network engines (MySQL / PostgreSQL)
    var host: String
    var port: Int
    var username: String
    var sslMode: SSLMode
    /// Optional database selected on connect.
    var database: String

    // SQLite
    /// Absolute path to the database file.
    var filePath: String

    // Metadata
    var isFavorite: Bool
    var createdAt: Date
    var lastUsedAt: Date?

    init(
        id: UUID = UUID(),
        engine: DatabaseEngine,
        name: String = "",
        host: String = "localhost",
        port: Int? = nil,
        username: String = "",
        sslMode: SSLMode = .disabled,
        database: String = "",
        filePath: String = "",
        isFavorite: Bool = false,
        createdAt: Date = .now,
        lastUsedAt: Date? = nil
    ) {
        self.id = id
        self.engine = engine
        self.name = name
        self.host = host
        self.port = port ?? engine.defaultPort ?? 0
        self.username = username
        self.sslMode = sslMode
        self.database = database
        self.filePath = filePath
        self.isFavorite = isFavorite
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
    }

    /// Short one-line summary shown under the connection name.
    var subtitle: String {
        switch engine {
        case .sqlite:
            return filePath.isEmpty ? "No file selected" : (filePath as NSString).abbreviatingWithTildeInPath
        case .mysql, .postgresql:
            let db = database.isEmpty ? "" : "/\(database)"
            return "\(username.isEmpty ? "" : "\(username)@")\(host):\(port)\(db)"
        }
    }

    /// Validates that the config has everything needed to attempt a connection.
    /// Returns a user-facing problem description, or `nil` when valid.
    var validationError: String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty {
            return "Give the connection a name."
        }
        switch engine {
        case .sqlite:
            if filePath.isEmpty { return "Choose a SQLite database file." }
        case .mysql, .postgresql:
            if host.trimmingCharacters(in: .whitespaces).isEmpty { return "Host is required." }
            if !(1...65535).contains(port) { return "Port must be between 1 and 65535." }
            if username.isEmpty { return "Username is required." }
        }
        return nil
    }

    /// A copy with a fresh identity, used by "Duplicate Connection".
    func duplicated() -> ConnectionConfig {
        var copy = self
        copy.id = UUID()
        copy.name = "\(name) copy"
        copy.isFavorite = false
        copy.createdAt = .now
        copy.lastUsedAt = nil
        return copy
    }
}

/// Live status of a connection session.
enum ConnectionStatus: Equatable, Sendable {
    case disconnected
    case connecting
    case connected
    case failed(message: String)

    var displayName: String {
        switch self {
        case .disconnected: return "Disconnected"
        case .connecting: return "Connecting…"
        case .connected: return "Connected"
        case .failed: return "Connection failed"
        }
    }
}
