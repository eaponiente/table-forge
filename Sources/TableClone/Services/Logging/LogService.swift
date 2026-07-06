import Foundation
import Observation

/// In-app log store backing the bottom log panel.
///
/// Main-actor bound: every subsystem funnels human-relevant events here and
/// the panel observes it directly.
@MainActor
@Observable
final class LogService {
    private(set) var entries: [LogEntry] = []

    /// Cap memory: the panel is a tail, not an archive.
    private let maxEntries = 5000

    func log(_ level: LogEntry.Level, _ message: String, connection: String? = nil) {
        entries.append(LogEntry(level: level, message: message, connectionName: connection))
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
    }

    func info(_ message: String, connection: String? = nil) { log(.info, message, connection: connection) }
    func sql(_ message: String, connection: String? = nil) { log(.sql, message, connection: connection) }
    func warning(_ message: String, connection: String? = nil) { log(.warning, message, connection: connection) }
    func error(_ message: String, connection: String? = nil) { log(.error, message, connection: connection) }
    func success(_ message: String, connection: String? = nil) { log(.success, message, connection: connection) }

    func clear() {
        entries.removeAll()
    }

    var exportText: String {
        entries.map(\.exportLine).joined(separator: "\n")
    }
}
