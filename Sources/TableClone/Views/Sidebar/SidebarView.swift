import SwiftUI

/// Left sidebar: saved connections (searchable, with favorites and recents)
/// and, for connected sessions, the database explorer tree.
struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var searchText = ""

    var body: some View {
        List {
            if searchText.isEmpty && !model.store.favorites.isEmpty {
                Section("Favorites") {
                    ForEach(model.store.favorites) { config in
                        ConnectionItemView(config: config)
                    }
                }
            }
            if searchText.isEmpty && !model.store.recents.isEmpty {
                Section("Recent") {
                    ForEach(model.store.recents) { config in
                        ConnectionRowLabel(config: config, compact: true)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { model.connect(config) }
                            .contextMenu { ConnectionContextMenu(config: config) }
                    }
                }
            }
            Section("Connections") {
                if model.store.connections.isEmpty {
                    EmptyStateView(
                        symbol: "cylinder.split.1x2",
                        title: "No Connections",
                        message: "Create a connection to get started.",
                        actionTitle: "New Connection…"
                    ) {
                        model.beginNewConnection(engine: .postgresql)
                    }
                } else {
                    ForEach(model.store.search(searchText)) { config in
                        ConnectionItemView(config: config)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $searchText, placement: .sidebar, prompt: "Search connections")
    }
}

/// A connection row that expands into the database explorer when connected.
private struct ConnectionItemView: View {
    @Environment(AppModel.self) private var model
    let config: ConnectionConfig
    @State private var isExpanded = false

    private var session: ConnectionSession? { model.session(for: config.id) }

    var body: some View {
        if let session, session.isConnected {
            DisclosureGroup(isExpanded: $isExpanded) {
                ExplorerView(session: session)
            } label: {
                label
            }
            .onAppear { isExpanded = true }
        } else {
            label
        }
    }

    private var label: some View {
        ConnectionRowLabel(config: config, compact: false)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                if session?.isConnected != true { model.connect(config) }
            }
            .contextMenu { ConnectionContextMenu(config: config) }
    }
}

/// Name + engine icon + status dot + subtitle.
struct ConnectionRowLabel: View {
    @Environment(AppModel.self) private var model
    let config: ConnectionConfig
    let compact: Bool

    private var status: ConnectionStatus {
        model.session(for: config.id)?.status ?? .disconnected
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: config.engine.symbolName)
                .foregroundStyle(.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(config.name.isEmpty ? "Untitled" : config.name)
                        .lineLimit(1)
                    if config.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.yellow)
                    }
                }
                if !compact {
                    Text(config.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            StatusDot(status: status)
        }
        .help(statusHelp)
    }

    private var statusHelp: String {
        if case .failed(let message) = status { return "Connection failed: \(message)" }
        return status.displayName
    }
}

struct StatusDot: View {
    let status: ConnectionStatus

    var body: some View {
        switch status {
        case .connecting:
            ProgressView().controlSize(.mini)
        case .connected:
            Circle().fill(.green).frame(width: 7, height: 7)
        case .failed:
            Circle().fill(.red).frame(width: 7, height: 7)
        case .disconnected:
            Circle().fill(.quaternary).frame(width: 7, height: 7)
        }
    }
}

/// Right-click menu for a saved connection.
struct ConnectionContextMenu: View {
    @Environment(AppModel.self) private var model
    let config: ConnectionConfig

    private var isConnected: Bool { model.session(for: config.id)?.isConnected == true }

    var body: some View {
        if isConnected {
            Button("Disconnect") { model.disconnect(config) }
            Button("Refresh Databases") {
                Task { await model.session(for: config.id)?.loadDatabases() }
            }
        } else {
            Button("Connect") { model.connect(config) }
        }
        Divider()
        Button("Edit…") { model.beginEdit(config) }
        Button("Duplicate") { model.duplicate(config) }
        Button(config.isFavorite ? "Remove from Favorites" : "Add to Favorites") {
            model.store.toggleFavorite(config)
        }
        Divider()
        Button("Delete…", role: .destructive) { model.delete(config) }
    }
}
