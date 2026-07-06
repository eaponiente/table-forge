import SwiftUI

/// The multi-tab table workspace occupying the window's main area.
struct WorkspaceView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            if model.workspace.tabs.isEmpty {
                EmptyStateView(
                    symbol: "tablecells.badge.ellipsis",
                    title: "No Table Open",
                    message: "Connect to a database in the sidebar and double-click a table to view its data."
                )
            } else {
                TabBarView()
                Divider()
                // All tabs stay mounted so each keeps its scroll position,
                // selection and pagination; only the active one is visible.
                ZStack {
                    ForEach(model.workspace.tabs) { tab in
                        TableViewerView(tab: tab)
                            .opacity(tab.id == model.workspace.activeTabID ? 1 : 0)
                            .allowsHitTesting(tab.id == model.workspace.activeTabID)
                    }
                }
            }
        }
    }
}

/// Custom closable/pinnable tab strip.
struct TabBarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 1) {
                ForEach(model.workspace.tabs) { tab in
                    TabItemView(tab: tab, isActive: tab.id == model.workspace.activeTabID)
                }
            }
            .padding(.horizontal, 6)
        }
        .frame(height: 30)
        .background(.bar)
    }
}

private struct TabItemView: View {
    @Environment(AppModel.self) private var model
    let tab: TableTab
    let isActive: Bool
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 5) {
            if tab.isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(.orange)
            }
            Image(systemName: tab.ref.kind == .view ? "eye" : "tablecells")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(tab.ref.name)
                .font(.callout)
                .lineLimit(1)

            Button {
                model.workspace.close(tab)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(isHovering || isActive ? 1 : 0)
            .help("Close Tab (⌘W)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(isActive ? Color.accentColor.opacity(0.18) : (isHovering ? Color.primary.opacity(0.06) : .clear))
        )
        .contentShape(Rectangle())
        .onTapGesture { model.workspace.activeTabID = tab.id }
        .onHover { isHovering = $0 }
        .contextMenu {
            Button(tab.isPinned ? "Unpin Tab" : "Pin Tab") { model.workspace.togglePin(tab) }
            Divider()
            Button("Close Tab") { model.workspace.close(tab) }
            Button("Close All Tabs") { model.workspace.closeAll() }
            Button("Reopen Closed Tab") {
                model.workspace.reopenLastClosed { model.session(for: $0) }
            }
        }
        .help(tab.ref.displayPath)
    }
}
