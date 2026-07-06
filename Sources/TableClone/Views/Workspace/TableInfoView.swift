import SwiftUI

/// Structure/info side panel inside a table tab.
struct TableInfoView: View {
    let viewer: TableViewerViewModel

    var body: some View {
        if let details = viewer.details {
            TableInfoContent(details: details)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Standalone sheet version used by "Show Table Information" in the explorer.
struct TableInfoSheet: View {
    @Environment(\.dismiss) private var dismiss
    let details: TableDetails

    var body: some View {
        VStack(spacing: 0) {
            TableInfoContent(details: details)
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 440, height: 520)
    }
}

/// Shared table-information layout: overview, columns, indexes, foreign keys.
struct TableInfoContent: View {
    let details: TableDetails

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                overview
                section("Columns (\(details.columns.count))") {
                    ForEach(details.columns.sorted { $0.ordinal < $1.ordinal }) { column in
                        columnRow(column)
                    }
                }
                if !details.indexes.isEmpty {
                    section("Indexes (\(details.indexes.count))") {
                        ForEach(details.indexes) { index in
                            indexRow(index)
                        }
                    }
                }
                if !details.foreignKeys.isEmpty {
                    section("Foreign Keys (\(details.foreignKeys.count))") {
                        ForEach(details.foreignKeys) { fk in
                            foreignKeyRow(fk)
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(details.ref.name)
                .font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                if !details.ref.schema.isEmpty {
                    infoRow("Schema", details.ref.schema)
                }
                if !details.ref.database.isEmpty {
                    infoRow("Database", details.ref.database)
                }
                if let rows = details.rowCount {
                    infoRow("Rows", "≈\(rows.formatted())")
                }
                if let size = details.sizeBytes {
                    infoRow("Size", ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                }
                if let engine = details.storageEngine {
                    infoRow("Engine", engine)
                }
                if !details.primaryKeyColumns.isEmpty {
                    infoRow("Primary Key", details.primaryKeyColumns.joined(separator: ", "))
                }
            }
            .font(.caption)
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled)
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 5) {
                content()
            }
        }
    }

    private func columnRow(_ column: ColumnInfo) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if column.isPrimaryKey {
                Image(systemName: "key.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.yellow)
            } else {
                Spacer().frame(width: 13)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(column.name)
                        .font(.callout.weight(.medium))
                        .textSelection(.enabled)
                    if column.isAutoIncrement {
                        badge("auto")
                    }
                    if !column.isNullable {
                        badge("not null")
                    }
                }
                HStack(spacing: 6) {
                    Text(column.rawType)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let def = column.defaultValue {
                        Text("default: \(def)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    private func indexRow(_ index: IndexInfo) -> some View {
        HStack(spacing: 6) {
            Image(systemName: index.isPrimary ? "key.fill" : "list.number")
                .font(.system(size: 9))
                .foregroundStyle(index.isPrimary ? .yellow : .secondary)
            Text(index.name)
                .font(.callout)
            Text("(\(index.columns.joined(separator: ", ")))")
                .font(.caption)
                .foregroundStyle(.secondary)
            if index.isUnique {
                badge("unique")
            }
        }
    }

    private func foreignKeyRow(_ fk: ForeignKeyInfo) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(fk.name)
                .font(.callout)
            Text("\(fk.columns.joined(separator: ", ")) → \(fk.referencedTable)(\(fk.referencedColumns.joined(separator: ", ")))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.primary.opacity(0.08)))
            .foregroundStyle(.secondary)
    }
}
