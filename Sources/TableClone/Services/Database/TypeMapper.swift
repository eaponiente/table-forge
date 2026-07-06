import Foundation

/// Maps engine-native type names (as reported by each catalog) onto
/// ``GenericColumnType`` — the pivot used for cross-engine cloning.
enum TypeMapper {
    /// Normalizes a raw type string: lowercase, no size suffix, no modifiers.
    /// e.g. `"VARCHAR(255)"` → `"varchar"`, `"int(11) unsigned"` → `"int"`.
    private static func baseName(_ rawType: String) -> String {
        var s = rawType.lowercased().trimmingCharacters(in: .whitespaces)
        if let paren = s.firstIndex(of: "(") {
            // keep anything after the closing paren (e.g. "unsigned") out too
            s = String(s[..<paren])
        }
        return s.split(separator: " ").first.map(String.init) ?? s
    }

    static func generic(forMySQL rawType: String) -> GenericColumnType {
        let base = baseName(rawType)
        switch base {
        case "tinyint":
            // tinyint(1) is MySQL's idiomatic boolean
            return rawType.lowercased().hasPrefix("tinyint(1)") ? .boolean : .integer
        case "smallint", "mediumint", "int", "integer", "bigint", "year", "bit":
            return .integer
        case "float", "double", "real":
            return .real
        case "decimal", "numeric":
            return .decimal
        case "char", "varchar", "tinytext", "text", "mediumtext", "longtext", "enum", "set":
            return .text
        case "binary", "varbinary", "tinyblob", "blob", "mediumblob", "longblob":
            return .blob
        case "date":
            return .date
        case "time":
            return .time
        case "datetime", "timestamp":
            return .datetime
        case "json":
            return .json
        default:
            return .unknown
        }
    }

    static func generic(forPostgres rawType: String) -> GenericColumnType {
        let base = baseName(rawType)
        switch base {
        case "smallint", "int2", "integer", "int", "int4", "bigint", "int8",
             "smallserial", "serial", "bigserial", "oid":
            return .integer
        case "real", "float4", "double", "float8":
            return .real
        case "numeric", "decimal", "money":
            return .decimal
        case "boolean", "bool":
            return .boolean
        case "character", "char", "varchar", "text", "name", "citext", "bpchar":
            return .text
        case "bytea":
            return .blob
        case "date":
            return .date
        case "time", "timetz":
            return .time
        case "timestamp", "timestamptz":
            return .datetime
        case "json", "jsonb":
            return .json
        case "uuid":
            return .uuid
        default:
            // "double precision" arrives as two words; catch it here.
            if rawType.lowercased().hasPrefix("double precision") { return .real }
            if rawType.lowercased().hasPrefix("character varying") { return .text }
            if rawType.lowercased().hasPrefix("timestamp") { return .datetime }
            return .unknown
        }
    }

    /// SQLite uses type affinity, so we apply the same rules SQLite itself
    /// uses (https://www.sqlite.org/datatype3.html §3.1).
    static func generic(forSQLite rawType: String) -> GenericColumnType {
        let t = rawType.lowercased()
        if t.isEmpty { return .unknown }
        if t.contains("int") { return .integer }
        if t.contains("char") || t.contains("clob") || t.contains("text") { return .text }
        if t.contains("blob") { return .blob }
        if t.contains("real") || t.contains("floa") || t.contains("doub") { return .real }
        if t.contains("bool") { return .boolean }
        if t.contains("date") || t.contains("time") { return .datetime }
        if t.contains("dec") || t.contains("num") { return .decimal }
        if t.contains("json") { return .json }
        return .unknown
    }

    static func generic(for rawType: String, engine: DatabaseEngine) -> GenericColumnType {
        switch engine {
        case .mysql: return generic(forMySQL: rawType)
        case .postgresql: return generic(forPostgres: rawType)
        case .sqlite: return generic(forSQLite: rawType)
        }
    }
}
