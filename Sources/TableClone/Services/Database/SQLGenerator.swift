import Foundation

/// Generates all SQL used by the clone workflow.
///
/// Pure and deterministic: given the same table details and options it always
/// produces the same script, which is what the SQL Preview screen shows and
/// exactly what ``CloneService`` executes.
struct SQLGenerator: Sendable {
    let sourceEngine: DatabaseEngine
    let destinationEngine: DatabaseEngine

    private var dialect: SQLDialect { SQLDialect(engine: destinationEngine) }
    private var isCrossEngine: Bool { sourceEngine != destinationEngine }

    // MARK: Script assembly

    /// The full DDL script shown in the SQL preview (statements joined for display).
    func previewScript(details: TableDetails, destination: TableRef, options: CloneOptions) -> String {
        var statements: [String] = []
        if options.dropDestinationIfExists {
            statements.append(dropTableStatement(destination))
        }
        if options.mode.copiesStructure || options.createDestinationIfMissing {
            statements.append(createTableStatement(details: details, destination: destination, options: options))
        }
        if options.mode.copiesData {
            statements.append(sampleInsertComment(details: details, destination: destination))
        }
        if options.mode.copiesStructure, options.copyIndexes {
            statements.append(contentsOf: createIndexStatements(details: details, destination: destination))
        }
        if options.mode.copiesStructure, options.copyForeignKeys, !isCrossEngine {
            statements.append(contentsOf: addForeignKeyStatements(details: details, destination: destination))
        }
        return statements.filter { !$0.isEmpty }.joined(separator: "\n\n") + "\n"
    }

    // MARK: Individual statements

    func dropTableStatement(_ ref: TableRef) -> String {
        "DROP TABLE IF EXISTS \(dialect.qualifiedName(ref));"
    }

    /// CREATE TABLE for the destination engine.
    ///
    /// Same-engine clones reuse the source's raw column types verbatim;
    /// cross-engine clones map through ``GenericColumnType``.
    func createTableStatement(details: TableDetails, destination: TableRef, options: CloneOptions) -> String {
        let pkColumns = options.copyPrimaryKeys ? details.primaryKeyColumns : []
        let singleIntegerPK = pkColumns.count == 1
            && details.columns.first(where: { $0.name == pkColumns[0] })?.genericType == .integer

        var lines: [String] = []
        for column in details.columns.sorted(by: { $0.ordinal < $1.ordinal }) {
            lines.append(columnDefinition(
                column,
                isPK: pkColumns.contains(column.name),
                inlinePK: singleIntegerPK && column.name == pkColumns.first,
                options: options
            ))
        }

        // Composite (or non-inline) primary key as a table constraint.
        if pkColumns.count > 1 || (pkColumns.count == 1 && !singleIntegerPK) {
            let cols = pkColumns.map(dialect.quote).joined(separator: ", ")
            lines.append("    PRIMARY KEY (\(cols))")
        }

        // SQLite cannot ALTER TABLE ADD FOREIGN KEY, so FKs go inline there.
        if options.mode.copiesStructure, options.copyForeignKeys, !isCrossEngine, destinationEngine == .sqlite {
            for fk in details.foreignKeys {
                lines.append("    " + inlineForeignKeyClause(fk))
            }
        }

        var sql = "CREATE TABLE \(dialect.qualifiedName(destination)) (\n"
        sql += lines.joined(separator: ",\n")
        sql += "\n)"
        if destinationEngine == .mysql, let engine = details.storageEngine, !isCrossEngine {
            sql += " ENGINE=\(engine)"
        }
        return sql + ";"
    }

    private func columnDefinition(_ column: ColumnInfo, isPK: Bool, inlinePK: Bool, options: CloneOptions) -> String {
        var parts = ["    " + dialect.quote(column.name)]

        if isCrossEngine {
            parts.append(dialect.columnType(for: column.genericType, isPrimaryKey: isPK))
        } else {
            parts.append(column.rawType)
        }

        if inlinePK {
            parts.append("PRIMARY KEY")
            if column.isAutoIncrement {
                let clause = dialect.autoIncrementClause()
                if !clause.isEmpty { parts.append(clause) }
            }
        } else if !column.isNullable {
            parts.append("NOT NULL")
        }

        // Defaults are only carried within the same engine: expressions like
        // nextval(...) or CURRENT_TIMESTAMP variants rarely translate across.
        if !isCrossEngine, let def = column.defaultValue, !def.isEmpty, !column.isAutoIncrement {
            parts.append("DEFAULT \(def)")
        }

        return parts.joined(separator: " ")
    }

    func createIndexStatements(details: TableDetails, destination: TableRef) -> [String] {
        details.indexes
            .filter { !$0.isPrimary }
            .map { index in
                let unique = index.isUnique ? "UNIQUE " : ""
                // Index names are database-unique in PG/SQLite; prefix with the
                // destination table name to avoid collisions when cloning
                // alongside the source.
                let name = dialect.quote("\(destination.name)_\(index.name)")
                let cols = index.columns.map(dialect.quote).joined(separator: ", ")
                return "CREATE \(unique)INDEX \(name) ON \(dialect.qualifiedName(destination)) (\(cols));"
            }
    }

    func addForeignKeyStatements(details: TableDetails, destination: TableRef) -> [String] {
        guard destinationEngine != .sqlite else { return [] } // inline in CREATE TABLE
        return details.foreignKeys.map { fk in
            let name = dialect.quote("\(destination.name)_\(fk.name)")
            var sql = "ALTER TABLE \(dialect.qualifiedName(destination)) "
            sql += "ADD CONSTRAINT \(name) " + inlineForeignKeyClause(fk)
            return sql + ";"
        }
    }

    private func inlineForeignKeyClause(_ fk: ForeignKeyInfo) -> String {
        let cols = fk.columns.map(dialect.quote).joined(separator: ", ")
        let refCols = fk.referencedColumns.map(dialect.quote).joined(separator: ", ")
        var clause = "FOREIGN KEY (\(cols)) REFERENCES \(dialect.quote(fk.referencedTable)) (\(refCols))"
        if let onDelete = fk.onDelete, !onDelete.isEmpty, onDelete != "NO ACTION" {
            clause += " ON DELETE \(onDelete)"
        }
        if let onUpdate = fk.onUpdate, !onUpdate.isEmpty, onUpdate != "NO ACTION" {
            clause += " ON UPDATE \(onUpdate)"
        }
        return clause
    }

    /// Multi-row INSERT for one batch.
    func insertStatement(destination: TableRef, columns: [ColumnInfo], rows: [DBRow]) -> String {
        let colList = columns.map { dialect.quote($0.name) }.joined(separator: ", ")
        let tuples = rows.map { row in
            "(" + row.values.map(dialect.literal).joined(separator: ", ") + ")"
        }
        return "INSERT INTO \(dialect.qualifiedName(destination)) (\(colList)) VALUES\n"
            + tuples.joined(separator: ",\n") + ";"
    }

    private func sampleInsertComment(details: TableDetails, destination: TableRef) -> String {
        let colList = details.columns.map { dialect.quote($0.name) }.joined(separator: ", ")
        let rows = details.rowCount.map { "≈\($0) rows" } ?? "all rows"
        return "-- Data copy (\(rows), batched):\n"
            + "-- INSERT INTO \(dialect.qualifiedName(destination)) (\(colList)) VALUES (…), (…), …;"
    }
}
