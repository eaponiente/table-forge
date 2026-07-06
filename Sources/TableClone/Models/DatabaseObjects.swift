import Foundation

/// Fully-qualified reference to a table or view.
struct TableRef: Hashable, Codable, Sendable {
    /// Database (a.k.a. catalog). Empty for SQLite.
    var database: String
    /// Schema. Only meaningful for PostgreSQL; empty otherwise.
    var schema: String
    var name: String
    var kind: TableKind

    init(database: String = "", schema: String = "", name: String, kind: TableKind = .table) {
        self.database = database
        self.schema = schema
        self.name = name
        self.kind = kind
    }

    /// "schema.table" or just "table", for display.
    var displayPath: String {
        schema.isEmpty ? name : "\(schema).\(name)"
    }
}

enum TableKind: String, Codable, Sendable {
    case table
    case view
}

/// Lightweight table listing used by the explorer sidebar.
struct TableSummary: Identifiable, Hashable, Sendable {
    var ref: TableRef
    /// Estimated row count when the engine can provide one cheaply.
    var estimatedRowCount: Int?
    /// On-disk size in bytes when available.
    var sizeBytes: Int?
    /// Storage engine (MySQL only, e.g. "InnoDB").
    var storageEngine: String?

    var id: TableRef { ref }

    var formattedSize: String? {
        sizeBytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
    }
}

/// A column as described by the engine's catalog.
struct ColumnInfo: Identifiable, Hashable, Sendable {
    var name: String
    /// Raw type as reported by the engine (e.g. "varchar(255)", "int8").
    var rawType: String
    /// Normalized type used for cross-engine mapping.
    var genericType: GenericColumnType
    var isNullable: Bool
    var isPrimaryKey: Bool
    var isAutoIncrement: Bool
    var defaultValue: String?
    var ordinal: Int

    var id: String { name }
}

/// Engine-independent column type, the pivot for cross-engine cloning.
enum GenericColumnType: String, Hashable, Sendable, Codable {
    case integer      // whole numbers of any width
    case real         // float / double
    case decimal      // exact numeric
    case boolean
    case text         // any character data
    case blob         // binary
    case date
    case time
    case datetime
    case json
    case uuid
    case unknown      // passed through as text when crossing engines
}

struct IndexInfo: Identifiable, Hashable, Sendable {
    var name: String
    var columns: [String]
    var isUnique: Bool
    var isPrimary: Bool

    var id: String { name }
}

struct ForeignKeyInfo: Identifiable, Hashable, Sendable {
    var name: String
    var columns: [String]
    var referencedTable: String
    var referencedColumns: [String]
    var onUpdate: String?
    var onDelete: String?

    var id: String { name }
}

/// Everything the info panel and clone SQL generator need to know about a table.
struct TableDetails: Sendable {
    var ref: TableRef
    var columns: [ColumnInfo]
    var indexes: [IndexInfo]
    var foreignKeys: [ForeignKeyInfo]
    var rowCount: Int?
    var sizeBytes: Int?
    var storageEngine: String?

    var primaryKeyColumns: [String] {
        columns.filter(\.isPrimaryKey).sorted(by: { $0.ordinal < $1.ordinal }).map(\.name)
    }
}
