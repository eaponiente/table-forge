import Foundation

/// Executes a clone plan: reads from the source client, writes to the
/// destination client, and reports progress along the way.
///
/// Engine-agnostic — all SQL comes from ``SQLGenerator`` and all I/O goes
/// through the ``DatabaseClient`` protocol, so every supported clone path
/// (same-engine and to/from SQLite) is this one code path.
struct CloneService: Sendable {
    struct Summary: Sendable {
        var rowsCopied: Int
        var elapsed: TimeInterval
    }

    /// Runs the clone. Cancellation is cooperative: cancel the surrounding
    /// `Task` and the service stops between batches.
    ///
    /// - Parameter onProgress: called with monotonically increasing progress;
    ///   hop to the main actor before touching UI state.
    func run(
        plan: ClonePlan,
        source: any DatabaseClient,
        destination: any DatabaseClient,
        onProgress: @escaping @Sendable (CloneProgress) -> Void
    ) async throws -> Summary {
        if let problem = plan.validationError {
            throw DatabaseError.internalError(detail: problem)
        }
        guard plan.sourceConnection.engine.canClone(to: plan.destinationConnection.engine) else {
            throw DatabaseError.unsupportedClonePath(
                from: plan.sourceConnection.engine,
                to: plan.destinationConnection.engine
            )
        }

        let generator = SQLGenerator(
            sourceEngine: plan.sourceConnection.engine,
            destinationEngine: plan.destinationConnection.engine
        )
        let options = plan.options
        let start = Date.now
        var progress = CloneProgress(phase: .preparing, startedAt: start)
        onProgress(progress)

        // 1. Introspect the source table.
        let details = try await source.tableDetails(plan.sourceTable)
        progress.totalRows = options.mode.copiesData ? details.rowCount : nil
        onProgress(progress)

        // 2. Prepare the destination.
        let destExists = try await destination.tableExists(plan.destinationTable)
        if options.dropDestinationIfExists {
            if destExists {
                try await destination.execute(generator.dropTableStatement(plan.destinationTable))
            }
        } else if destExists, options.mode.copiesStructure {
            throw DatabaseError.tableAlreadyExists(name: plan.destinationTable.name)
        }

        let needsCreate = options.mode.copiesStructure
            || (options.mode == .dataOnly && options.createDestinationIfMissing
                && (!destExists || options.dropDestinationIfExists))
        if needsCreate {
            progress.phase = .creatingTable
            onProgress(progress)
            try await destination.execute(
                generator.createTableStatement(details: details, destination: plan.destinationTable, options: options)
            )
        } else if options.mode == .dataOnly && !destExists {
            throw DatabaseError.tableNotFound(name: plan.destinationTable.name)
        }

        // 3. Copy rows.
        var rowsCopied = 0
        if options.mode.copiesData {
            progress.phase = .copyingRows
            onProgress(progress)

            let columns = details.columns.sorted { $0.ordinal < $1.ordinal }
            let counter = CopyCounter()
            let destTable = plan.destinationTable
            // Immutable snapshot: the @Sendable handler below can't capture
            // the mutable `progress` var.
            let baseProgress = progress
            try await source.streamRows(
                plan.sourceTable,
                columns: columns,
                batchSize: options.batchSize
            ) { batch in
                try Task.checkCancellation()
                try await destination.insertBatch(destTable, columns: columns, rows: batch)
                let total = await counter.add(batch.count)
                var p = baseProgress
                p.rowsCopied = total
                onProgress(p)
                return true
            }
            rowsCopied = await counter.value
            progress.rowsCopied = rowsCopied
        }

        // 4. Secondary structure, after the data for speed.
        if options.mode.copiesStructure {
            if options.copyIndexes {
                progress.phase = .creatingIndexes
                onProgress(progress)
                for statement in generator.createIndexStatements(details: details, destination: plan.destinationTable) {
                    try Task.checkCancellation()
                    try await destination.execute(statement)
                }
            }
            if options.copyForeignKeys, !plan.isCrossEngine {
                for statement in generator.addForeignKeyStatements(details: details, destination: plan.destinationTable) {
                    try Task.checkCancellation()
                    try await destination.execute(statement)
                }
            }
        }

        progress.phase = .finished
        onProgress(progress)
        return Summary(rowsCopied: rowsCopied, elapsed: Date.now.timeIntervalSince(start))
    }
}

/// Serializes progress accounting across the streaming closure.
private actor CopyCounter {
    private(set) var value = 0

    func add(_ n: Int) -> Int {
        value += n
        return value
    }
}
