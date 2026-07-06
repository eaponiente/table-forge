import Foundation

/// User-facing database errors.
///
/// Every case carries a plain-language description and, where we can guess,
/// a concrete suggestion for fixing the problem. Driver-level errors are
/// wrapped into these cases at the client boundary so the UI never shows raw
/// NIO/C-API noise.
enum DatabaseError: LocalizedError, Sendable {
    case connectionFailed(detail: String)
    case authenticationFailed(detail: String)
    case databaseNotFound(name: String)
    case tableNotFound(name: String)
    case tableAlreadyExists(name: String)
    case invalidSQL(detail: String)
    case filePermissionDenied(path: String)
    case fileNotFound(path: String)
    case networkInterrupted(detail: String)
    case unsupportedClonePath(from: DatabaseEngine, to: DatabaseEngine)
    case cancelled
    case internalError(detail: String)

    var errorDescription: String? {
        switch self {
        case .connectionFailed(let detail):
            return "Could not connect to the server. \(detail)"
        case .authenticationFailed(let detail):
            return "Authentication failed. \(detail)"
        case .databaseNotFound(let name):
            return "Database “\(name)” was not found."
        case .tableNotFound(let name):
            return "Table “\(name)” was not found."
        case .tableAlreadyExists(let name):
            return "A table named “\(name)” already exists at the destination."
        case .invalidSQL(let detail):
            return "The SQL statement was rejected by the server. \(detail)"
        case .filePermissionDenied(let path):
            return "Permission denied reading “\(path)”."
        case .fileNotFound(let path):
            return "The file “\(path)” does not exist."
        case .networkInterrupted(let detail):
            return "The connection to the server was interrupted. \(detail)"
        case .unsupportedClonePath(let from, let to):
            return "Cloning from \(from.displayName) to \(to.displayName) is not supported."
        case .cancelled:
            return "The operation was cancelled."
        case .internalError(let detail):
            return detail
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .connectionFailed:
            return "Check that the host and port are correct and that the server is running and reachable from this Mac."
        case .authenticationFailed:
            return "Verify the username and password, and that this user is allowed to connect from your address."
        case .databaseNotFound:
            return "Check the database name, or leave the default database empty to browse all databases."
        case .tableNotFound:
            return "Refresh the table list — the table may have been renamed or dropped."
        case .tableAlreadyExists:
            return "Enable “Drop destination table if it exists”, or pick a different destination name."
        case .invalidSQL:
            return nil
        case .filePermissionDenied:
            return "Move the file somewhere readable (e.g. your home folder) or adjust its permissions, then reopen it."
        case .fileNotFound:
            return "The file may have been moved or deleted. Pick the file again in the connection settings."
        case .networkInterrupted:
            return "Check your network connection and try again; the operation can be retried safely."
        case .unsupportedClonePath:
            return "Supported paths are same-engine clones and clones to or from SQLite."
        case .cancelled, .internalError:
            return nil
        }
    }
}
