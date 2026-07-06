import Foundation

/// Engine-specific SQL syntax: identifier quoting, literal encoding, and how
/// generic column types are spelled. Pure functions — no I/O — so the whole
/// dialect layer is unit-testable without a server.
struct SQLDialect: Sendable {
    let engine: DatabaseEngine

    // MARK: Identifiers

    /// Quotes a single identifier (table or column name).
    func quote(_ identifier: String) -> String {
        switch engine {
        case .mysql:
            return "`" + identifier.replacingOccurrences(of: "`", with: "``") + "`"
        case .postgresql, .sqlite:
            return "\"" + identifier.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
    }

    /// Fully-qualified, quoted table name appropriate for the engine.
    func qualifiedName(_ ref: TableRef) -> String {
        switch engine {
        case .mysql:
            return ref.database.isEmpty ? quote(ref.name) : "\(quote(ref.database)).\(quote(ref.name))"
        case .postgresql:
            return ref.schema.isEmpty ? quote(ref.name) : "\(quote(ref.schema)).\(quote(ref.name))"
        case .sqlite:
            return quote(ref.name)
        }
    }

    // MARK: Literals

    /// Encodes a value as a SQL literal for this engine.
    func literal(_ value: DBValue) -> String {
        switch value {
        case .null:
            return "NULL"
        case .integer(let v):
            return String(v)
        case .real(let v):
            if v.isNaN || v.isInfinite { return "NULL" } // no portable literal
            return String(v)
        case .decimal(let v):
            // Carried as text; validate it still looks numeric to avoid injection.
            let allowed = CharacterSet(charactersIn: "0123456789+-.eE")
            if v.isEmpty || v.rangeOfCharacter(from: allowed.inverted) != nil {
                return stringLiteral(v)
            }
            return v
        case .boolean(let v):
            switch engine {
            case .postgresql: return v ? "TRUE" : "FALSE"
            case .mysql, .sqlite: return v ? "1" : "0"
            }
        case .text(let v):
            return stringLiteral(v)
        case .blob(let d):
            let hex = d.map { String(format: "%02x", $0) }.joined()
            switch engine {
            case .mysql, .sqlite: return "X'\(hex)'"
            case .postgresql: return "'\\x\(hex)'::bytea"
            }
        case .date:
            return stringLiteral(value.sqlDateString)
        }
    }

    private func stringLiteral(_ s: String) -> String {
        var escaped = s.replacingOccurrences(of: "'", with: "''")
        if engine == .mysql {
            // MySQL treats backslash as an escape character by default.
            escaped = escaped.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "''", with: "''") // keep quote doubling intact
        }
        return "'" + escaped + "'"
    }

    // MARK: Types

    /// Column type used when creating a table on this engine from a generic type.
    ///
    /// `isPrimaryKey` matters for MySQL, where unbounded TEXT cannot be a key.
    func columnType(for generic: GenericColumnType, isPrimaryKey: Bool) -> String {
        switch engine {
        case .mysql:
            switch generic {
            case .integer: return "BIGINT"
            case .real: return "DOUBLE"
            case .decimal: return "DECIMAL(38,10)"
            case .boolean: return "TINYINT(1)"
            case .text: return isPrimaryKey ? "VARCHAR(255)" : "TEXT"
            case .blob: return "LONGBLOB"
            case .date: return "DATE"
            case .time: return "TIME"
            case .datetime: return "DATETIME"
            case .json: return "JSON"
            case .uuid: return "CHAR(36)"
            case .unknown: return isPrimaryKey ? "VARCHAR(255)" : "TEXT"
            }
        case .postgresql:
            switch generic {
            case .integer: return "BIGINT"
            case .real: return "DOUBLE PRECISION"
            case .decimal: return "NUMERIC"
            case .boolean: return "BOOLEAN"
            case .text, .unknown: return "TEXT"
            case .blob: return "BYTEA"
            case .date: return "DATE"
            case .time: return "TIME"
            case .datetime: return "TIMESTAMP"
            case .json: return "JSONB"
            case .uuid: return "UUID"
            }
        case .sqlite:
            switch generic {
            case .integer, .boolean: return "INTEGER"
            case .real: return "REAL"
            case .decimal: return "NUMERIC"
            case .text, .json, .uuid, .unknown: return "TEXT"
            case .blob: return "BLOB"
            case .date, .time, .datetime: return "TEXT"
            }
        }
    }

    /// Auto-increment clause for an integer primary key column, if the engine
    /// supports expressing it in a portable way.
    func autoIncrementClause() -> String {
        switch engine {
        case .mysql: return "AUTO_INCREMENT"
        case .postgresql: return "GENERATED BY DEFAULT AS IDENTITY"
        case .sqlite: return "" // INTEGER PRIMARY KEY is already a rowid alias
        }
    }
}
