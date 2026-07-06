import Foundation

/// What gets cloned.
enum CloneMode: String, CaseIterable, Identifiable, Sendable {
    case structureOnly
    case dataOnly
    case structureAndData

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .structureOnly: return "Structure Only"
        case .dataOnly: return "Data Only"
        case .structureAndData: return "Structure + Data"
        }
    }

    var copiesStructure: Bool { self != .dataOnly }
    var copiesData: Bool { self != .structureOnly }
}

/// User-configurable knobs for a clone run.
struct CloneOptions: Hashable, Sendable {
    var mode: CloneMode = .structureAndData
    var copyPrimaryKeys = true
    var copyIndexes = true
    /// Foreign keys are only emitted for same-engine clones; see `SQLGenerator`.
    var copyForeignKeys = false
    var dropDestinationIfExists = false
    /// When cloning data only, create the table first if it doesn't exist.
    var createDestinationIfMissing = true
    var batchSize = 500
}

/// A fully-specified clone operation, validated before execution.
struct ClonePlan: Sendable {
    var sourceConnection: ConnectionConfig
    var destinationConnection: ConnectionConfig
    var sourceTable: TableRef
    var destinationTable: TableRef
    var options: CloneOptions
    var estimatedRows: Int?

    /// Validates the engine pair and naming. Returns a user-facing error, or `nil` if OK.
    var validationError: String? {
        guard sourceConnection.engine.canClone(to: destinationConnection.engine) else {
            return "Cloning from \(sourceConnection.engine.displayName) to "
                + "\(destinationConnection.engine.displayName) is not supported. "
                + "Supported paths are same-engine clones and clones to or from SQLite."
        }
        if destinationTable.name.trimmingCharacters(in: .whitespaces).isEmpty {
            return "Enter a name for the destination table."
        }
        let samePlace = sourceConnection.id == destinationConnection.id
            && sourceTable == TableRef(
                database: destinationTable.database,
                schema: destinationTable.schema,
                name: destinationTable.name,
                kind: sourceTable.kind
            )
        if samePlace {
            return "Source and destination are the same table. Choose a different name, schema, or database."
        }
        return nil
    }

    var isCrossEngine: Bool { sourceConnection.engine != destinationConnection.engine }
}

/// Progress reported by ``CloneService`` while a clone runs.
struct CloneProgress: Sendable {
    enum Phase: Sendable, Equatable {
        case preparing
        case creatingTable
        case copyingRows
        case creatingIndexes
        case finished
        case cancelled
        case failed(String)

        var displayName: String {
            switch self {
            case .preparing: return "Preparing…"
            case .creatingTable: return "Creating destination table…"
            case .copyingRows: return "Copying rows…"
            case .creatingIndexes: return "Creating indexes…"
            case .finished: return "Finished"
            case .cancelled: return "Cancelled"
            case .failed(let msg): return "Failed: \(msg)"
            }
        }
    }

    var phase: Phase = .preparing
    var rowsCopied: Int = 0
    var totalRows: Int?
    var startedAt: Date = .now

    /// 0...1 when the total is known, `nil` for indeterminate.
    var fraction: Double? {
        guard let totalRows, totalRows > 0 else { return nil }
        return min(1, Double(rowsCopied) / Double(totalRows))
    }

    var elapsed: TimeInterval { Date.now.timeIntervalSince(startedAt) }

    /// Naive linear ETA once at least a few rows have been copied.
    var estimatedRemaining: TimeInterval? {
        guard let fraction, fraction > 0.02, phase == .copyingRows else { return nil }
        let total = elapsed / fraction
        return max(0, total - elapsed)
    }
}
