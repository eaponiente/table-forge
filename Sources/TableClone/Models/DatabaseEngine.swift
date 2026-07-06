import Foundation

/// The database engines supported by Table Clone.
///
/// Only MySQL, PostgreSQL and SQLite are supported by design; the enum is
/// frozen and exhaustive switches are used throughout so adding an engine is
/// a deliberate, compiler-guided change.
enum DatabaseEngine: String, Codable, CaseIterable, Identifiable, Sendable {
    case mysql
    case postgresql
    case sqlite

    var id: String { rawValue }

    /// Human-readable name shown in the UI.
    var displayName: String {
        switch self {
        case .mysql: return "MySQL"
        case .postgresql: return "PostgreSQL"
        case .sqlite: return "SQLite"
        }
    }

    /// Default network port, `nil` for file-based engines.
    var defaultPort: Int? {
        switch self {
        case .mysql: return 3306
        case .postgresql: return 5432
        case .sqlite: return nil
        }
    }

    /// Whether the engine is reached over the network (vs. a local file).
    var isNetworkBased: Bool { self != .sqlite }

    /// Whether the engine namespaces tables inside schemas.
    ///
    /// PostgreSQL has true schemas; MySQL treats databases as schemas, which we
    /// surface as a single implicit level; SQLite has neither.
    var hasSchemas: Bool { self == .postgresql }

    /// SF Symbol used in sidebars and pickers.
    var symbolName: String {
        switch self {
        case .mysql: return "dolphin.fill"
        case .postgresql: return "tortoise.fill"
        case .sqlite: return "internaldrive.fill"
        }
    }
}

extension DatabaseEngine {
    /// Clone paths supported by the app.
    ///
    /// Same-engine clones are always allowed. Cross-engine clones are only
    /// allowed to/from SQLite; MySQL ↔ PostgreSQL is intentionally unsupported
    /// because lossless type mapping between the two is out of scope.
    func canClone(to destination: DatabaseEngine) -> Bool {
        if self == destination { return true }
        return self == .sqlite || destination == .sqlite
    }
}
