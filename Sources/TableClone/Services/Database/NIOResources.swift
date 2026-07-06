import Foundation
import NIOCore
import NIOPosix

/// Process-wide NIO event loop group shared by all network database clients.
///
/// Two threads are plenty: clients multiplex on event loops and the app's
/// heavy lifting (row decoding, batching) happens off the loops anyway.
enum NIOResources {
    static let group: MultiThreadedEventLoopGroup = .init(numberOfThreads: 2)
}

extension DatabaseError {
    /// Best-effort translation of driver errors into friendly ones by
    /// inspecting the message. Driver error enums are not stable API, so we
    /// match on text rather than concrete cases.
    static func wrap(_ error: Error, engine: DatabaseEngine, whileConnecting: Bool = false) -> DatabaseError {
        if error is CancellationError { return .cancelled }
        if let dbError = error as? DatabaseError { return dbError }

        let text = String(reflecting: error)
        let lower = text.lowercased()

        if lower.contains("access denied") || lower.contains("password authentication failed")
            || lower.contains("authentication") && lower.contains("failed") {
            return .authenticationFailed(detail: cleanedDetail(text))
        }
        if lower.contains("unknown database") || (lower.contains("database") && lower.contains("does not exist")) {
            return .databaseNotFound(name: cleanedDetail(text))
        }
        if lower.contains("doesn't exist") || (lower.contains("relation") && lower.contains("does not exist"))
            || lower.contains("no such table") {
            return .tableNotFound(name: cleanedDetail(text))
        }
        if lower.contains("already exists") {
            return .tableAlreadyExists(name: cleanedDetail(text))
        }
        if lower.contains("connection reset") || lower.contains("connection closed")
            || lower.contains("broken pipe") || lower.contains("eof") {
            return .networkInterrupted(detail: cleanedDetail(text))
        }
        if whileConnecting || lower.contains("connection refused") || lower.contains("timed out")
            || lower.contains("nodename nor servname") || lower.contains("could not resolve") {
            return .connectionFailed(detail: cleanedDetail(text))
        }
        return .invalidSQL(detail: cleanedDetail(text))
    }

    /// Trims driver noise down to something a human can read in an alert.
    private static func cleanedDetail(_ text: String) -> String {
        var detail = text
        // Common driver wrappers like `MySQLError.server(...)` or PSQLError
        // descriptions are long; keep the last human-readable chunk.
        if let range = detail.range(of: "message:") {
            detail = String(detail[range.upperBound...])
        }
        detail = detail
            .replacingOccurrences(of: "\"", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ()[]"))
        if detail.count > 300 {
            detail = String(detail.prefix(300)) + "…"
        }
        return detail
    }
}
