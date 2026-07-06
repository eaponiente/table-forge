import AppKit
import SwiftUI

/// Database explorer tree for one connected session:
/// databases → schemas (PostgreSQL) → tables & views.
struct ExplorerView: View {
    @Environment(AppModel.self) private var model
    @Bindable var session: ConnectionSession

    var body: some View {
        // Instant table filter across the whole connection.
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Filter tables", text: $session.tableSearchText)
                .textFieldStyle(.plain)
                .font(.caption)
            if !session.tableSearchText.isEmpty {
                Button {
                    session.tableSearchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)

        ForEach(session.databases, id: \.self) { database in
            DatabaseNodeView(session: session, database: database)
        }
    }
}

private struct DatabaseNodeView: View {
    @Environment(AppModel.self) private var model
    let session: ConnectionSession
    let database: String
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            if session.config.engine.hasSchemas {
                SchemaListView(session: session, database: database)
            } else {
                TableListView(session: session, database: database, schema: "")
            }
        } label: {
            Label(database, systemImage: "cylinder")
                .contextMenu {
                    Button("Refresh") {
                        Task {
                            if session.config.engine.hasSchemas {
                                await session.loadSchemas(database: database)
                            } else {
                                await session.loadTables(database: database, schema: "")
                            }
                        }
                    }
                    Button("Copy Database Name") { copyToPasteboard(database) }
                }
        }
        // SQLite has a single pseudo-database; open it by default.
        .onAppear { if session.config.engine == .sqlite { isExpanded = true } }
    }
}

private struct SchemaListView: View {
    let session: ConnectionSession
    let database: String

    var body: some View {
        if let schemas = session.schemasByDatabase[database] {
            if schemas.isEmpty {
                Text("No schemas").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(schemas, id: \.self) { schema in
                SchemaNodeView(session: session, database: database, schema: schema)
            }
        } else {
            LoadingRow()
                .task { await session.loadSchemas(database: database) }
        }
    }
}

private struct SchemaNodeView: View {
    let session: ConnectionSession
    let database: String
    let schema: String
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            TableListView(session: session, database: database, schema: schema)
        } label: {
            Label(schema, systemImage: "square.grid.3x1.folder.badge.plus")
                .contextMenu {
                    Button("Refresh") {
                        Task { await session.loadTables(database: database, schema: schema) }
                    }
                    Button("Copy Schema Name") { copyToPasteboard(schema) }
                }
        }
        .onAppear { if schema == "public" { isExpanded = true } }
    }
}

private struct TableListView: View {
    @Environment(AppModel.self) private var model
    let session: ConnectionSession
    let database: String
    let schema: String

    var body: some View {
        if let tables = session.visibleTables(database: database, schema: schema) {
            if tables.isEmpty {
                Text(session.tableSearchText.isEmpty ? "No tables" : "No matches")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(tables) { table in
                TableRowView(session: session, summary: table)
            }
        } else {
            LoadingRow()
                .task { await session.loadTables(database: database, schema: schema) }
        }
    }
}

/// One table/view row with metadata badges and the table context menu.
private struct TableRowView: View {
    @Environment(AppModel.self) private var model
    let session: ConnectionSession
    let summary: TableSummary

    private var ref: TableRef { summary.ref }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: ref.kind == .view ? "eye" : "tablecells")
                .foregroundStyle(ref.kind == .view ? Color.purple : Color.accentColor)
                .font(.caption)
                .frame(width: 14)
            Text(ref.name)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let count = summary.estimatedRowCount {
                Text("≈\(count.formatted())")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .help(helpText)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            model.openTable(ref, session: session)
        }
        .contextMenu {
            Button("View Data") { model.openTable(ref, session: session) }
            Button("Open in New Tab") { model.openTable(ref, session: session, inNewTab: true) }
            Button("View Structure") {
                model.openTable(ref, session: session)
                model.workspace.activeTab?.viewer.showInfoPanel = true
            }
            Divider()
            if ref.kind == .table {
                Button("Clone Table…") { model.beginClone(of: ref, from: session) }
                Divider()
            }
            Button("Refresh") { session.refreshTables(database: database, schema: ref.schema) }
            Button("Copy Table Name") { copyToPasteboard(ref.name) }
            Button("Show Table Information") { model.inspectTable(ref, session: session) }
        }
    }

    private var database: String { ref.database }

    private var helpText: String {
        var parts: [String] = [ref.kind == .view ? "View (read-only)" : "Table"]
        if let count = summary.estimatedRowCount { parts.append("≈\(count.formatted()) rows") }
        if let size = summary.formattedSize { parts.append(size) }
        if let engine = summary.storageEngine { parts.append(engine) }
        return parts.joined(separator: " · ")
    }
}

private struct LoadingRow: View {
    var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text("Loading…").font(.caption).foregroundStyle(.secondary)
        }
    }
}

@MainActor
func copyToPasteboard(_ string: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(string, forType: .string)
}
