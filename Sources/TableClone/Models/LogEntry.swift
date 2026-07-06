import Foundation

/// A single line in the app's log panel.
struct LogEntry: Identifiable, Sendable {
    enum Level: String, Sendable {
        case info
        case sql
        case warning
        case error
        case success

        var symbolName: String {
            switch self {
            case .info: return "info.circle"
            case .sql: return "terminal"
            case .warning: return "exclamationmark.triangle"
            case .error: return "xmark.octagon"
            case .success: return "checkmark.circle"
            }
        }
    }

    let id = UUID()
    let timestamp: Date
    let level: Level
    let message: String
    /// Which connection produced the entry, when known.
    let connectionName: String?

    init(level: Level, message: String, connectionName: String? = nil, timestamp: Date = .now) {
        self.level = level
        self.message = message
        self.connectionName = connectionName
        self.timestamp = timestamp
    }

    /// Plain-text rendering used by "Copy Logs" / "Save Logs".
    var exportLine: String {
        let time = LogEntry.timeFormatter.string(from: timestamp)
        let source = connectionName.map { " [\($0)]" } ?? ""
        return "\(time) \(level.rawValue.uppercased())\(source) \(message)"
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()
}
