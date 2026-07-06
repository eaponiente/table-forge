import Foundation

/// Engine-independent cell value.
///
/// All three drivers decode into this enum, and all INSERT generation encodes
/// out of it, which is what makes cross-engine cloning possible.
enum DBValue: Hashable, Sendable {
    case null
    case integer(Int64)
    case real(Double)
    case decimal(String)      // exact numerics carried as text to avoid precision loss
    case boolean(Bool)
    case text(String)
    case blob(Data)
    case date(Date)

    /// Compact, user-facing rendering for the data grid.
    var displayString: String {
        switch self {
        case .null: return "NULL"
        case .integer(let v): return String(v)
        case .real(let v): return String(v)
        case .decimal(let v): return v
        case .boolean(let v): return v ? "true" : "false"
        case .text(let v): return v
        case .blob(let d): return "0x" + d.prefix(24).map { String(format: "%02x", $0) }.joined()
            + (d.count > 24 ? "… (\(d.count) bytes)" : "")
        case .date(let d): return DBValue.dateFormatter.string(from: d)
        }
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    /// ISO-ish rendering used when writing the value into SQL for another engine.
    var sqlDateString: String {
        guard case .date(let d) = self else { return displayString }
        return DBValue.dateFormatter.string(from: d)
    }
}

/// One fetched row: values ordered to match the result's column list.
struct DBRow: Sendable {
    var values: [DBValue]
}

/// Result of a data fetch (one page of a table, or a metadata query).
struct QueryResult: Sendable {
    var columnNames: [String]
    var rows: [DBRow]
}
