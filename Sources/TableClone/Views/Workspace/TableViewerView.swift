import SwiftUI

/// Server-side sort descriptor bridged into SwiftUI's `Table` sort machinery.
/// Comparison is a no-op locally — the view model re-fetches sorted rows.
struct GridSortComparator: SortComparator, Hashable {
    var column: String
    var order: SortOrder = .forward

    func compare(_ lhs: RowItem, _ rhs: RowItem) -> ComparisonResult { .orderedSame }
}

/// One workspace tab: toolbar, data grid, pagination footer, and the
/// optional structure/info side panel.
struct TableViewerView: View {
    @Environment(AppModel.self) private var model
    let tab: TableTab
    @State private var sortOrder: [GridSortComparator] = []

    private var viewer: TableViewerViewModel { tab.viewer }

    var body: some View {
        @Bindable var viewer = viewer
        VStack(spacing: 0) {
            toolbar
            Divider()
            HStack(spacing: 0) {
                grid
                if viewer.showInfoPanel {
                    Divider()
                    TableInfoView(viewer: viewer)
                        .frame(width: 300)
                }
            }
            Divider()
            footer
        }
        .onChange(of: sortOrder) { _, newOrder in
            if let first = newOrder.first {
                viewer.setSort(RowSort(column: first.column, ascending: first.order == .forward))
            } else {
                viewer.setSort(nil)
            }
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        @Bindable var viewer = viewer
        return HStack(spacing: 10) {
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.caption)
                TextField("Filter rows", text: $viewer.filterText)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .frame(maxWidth: 220)
                    .onSubmit { viewer.applyFilter() }
                if !viewer.filterText.isEmpty {
                    Button {
                        viewer.clearFilter()
                    } label: {
                        Image(systemName: "xmark.circle.fill").font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))

            Button {
                viewer.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("Refresh (⌘R)")

            if tab.ref.kind == .table {
                Button {
                    if let session = model.session(for: tab.sessionID) {
                        model.beginClone(of: tab.ref, from: session)
                    }
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .help("Clone Table… (⇧⌘D)")
            }

            Spacer()

            if viewer.isLoading {
                ProgressView().controlSize(.small)
            }

            Toggle(isOn: $viewer.showInfoPanel) {
                Image(systemName: "sidebar.trailing")
            }
            .toggleStyle(.button)
            .help("Table Information (⌘I)")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    // MARK: Grid

    @ViewBuilder private var grid: some View {
        @Bindable var viewer = viewer
        if let errorMessage = viewer.errorMessage {
            EmptyStateView(
                symbol: "exclamationmark.triangle",
                title: "Could Not Load Data",
                message: errorMessage,
                actionTitle: "Try Again"
            ) {
                viewer.refresh()
            }
        } else if viewer.columns.isEmpty && viewer.isLoading {
            ProgressView("Loading table…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if viewer.rows.isEmpty && !viewer.isLoading {
            EmptyStateView(
                symbol: "tray",
                title: viewer.filterText.isEmpty ? "Empty Table" : "No Matching Rows",
                message: viewer.filterText.isEmpty
                    ? "This table has no rows."
                    : "No rows match “\(viewer.filterText)”."
            )
        } else {
            Table(viewer.rows, selection: $viewer.selection, sortOrder: $sortOrder) {
                TableColumnForEach(viewer.columns) { column in
                    TableColumn(
                        headerTitle(for: column),
                        sortUsing: GridSortComparator(column: column.name)
                    ) { row in
                        CellView(value: row[column.name])
                    }
                    .width(min: 60, ideal: 140)
                }
            }
            .font(.system(.callout, design: .monospaced))
        }
    }

    private func headerTitle(for column: ColumnInfo) -> String {
        column.isPrimaryKey ? "\(column.name) ᴾᴷ" : column.name
    }

    // MARK: Footer

    private var footer: some View {
        @Bindable var viewer = viewer
        return HStack(spacing: 10) {
            Text(viewer.rangeDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()

            if !viewer.selection.isEmpty {
                Text("· \(viewer.selection.count) selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Picker("Rows per page", selection: Binding(
                get: { viewer.page.pageSize },
                set: { viewer.setPageSize($0) }
            )) {
                ForEach(QueryPage.pageSizeOptions, id: \.self) { size in
                    Text("\(size) rows").tag(size)
                }
            }
            .labelsHidden()
            .fixedSize()
            .controlSize(.small)

            HStack(spacing: 2) {
                Button {
                    viewer.previousPage()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(!viewer.canGoPrevious)
                .help("Previous Page")

                Button {
                    viewer.nextPage()
                } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(!viewer.canGoNext)
                .help("Next Page")
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }
}

/// Renders a single cell with type-appropriate styling.
private struct CellView: View {
    let value: DBValue

    var body: some View {
        switch value {
        case .null:
            Text("NULL")
                .italic()
                .foregroundStyle(.tertiary)
        case .integer, .real, .decimal:
            Text(value.displayString)
                .monospacedDigit()
                .foregroundStyle(.primary)
        case .boolean(let b):
            Text(b ? "true" : "false")
                .foregroundStyle(b ? Color.green : Color.red)
        case .date:
            Text(value.displayString)
                .foregroundStyle(.secondary)
        case .blob:
            Text(value.displayString)
                .foregroundStyle(.orange)
                .lineLimit(1)
        case .text(let s):
            Text(s.count > 500 ? String(s.prefix(500)) + "…" : s)
                .lineLimit(1)
                .help(s.count > 80 ? String(s.prefix(2000)) : "")
        }
    }
}
