import Foundation
import Observation

/// Per-tab state and behaviour for the data grid: pagination, sorting,
/// filtering, selection, and the structure/info panel.
@MainActor
@Observable
final class TableViewerViewModel {
    let session: ConnectionSession
    let ref: TableRef

    // Data
    private(set) var details: TableDetails?
    private(set) var columns: [ColumnInfo] = []
    private(set) var rows: [RowItem] = []
    private(set) var totalRows: Int?

    // View state (each tab keeps its own)
    var page = QueryPage()
    var sort: RowSort?
    var filterText = ""
    var selection = Set<RowItem.ID>()
    var showInfoPanel = false

    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private var loadedOnce = false
    private var reloadTask: Task<Void, Never>?

    init(session: ConnectionSession, ref: TableRef) {
        self.session = session
        self.ref = ref
    }

    var title: String { ref.name }

    /// "Rows 1–100 of 1,234" for the pagination footer.
    var rangeDescription: String {
        guard !rows.isEmpty else { return "No rows" }
        let first = page.offset + 1
        let last = page.offset + rows.count
        if let totalRows {
            return "Rows \(first.formatted())–\(last.formatted()) of \(totalRows.formatted())"
        }
        return "Rows \(first.formatted())–\(last.formatted())"
    }

    var canGoPrevious: Bool { page.pageIndex > 0 }
    var canGoNext: Bool {
        if let totalRows { return page.pageIndex + 1 < page.pageCount(totalRows: totalRows) }
        return rows.count == page.pageSize
    }

    // MARK: - Loading

    func loadIfNeeded() {
        guard !loadedOnce else { return }
        loadedOnce = true
        reload(recount: true)
    }

    func refresh() {
        reload(recount: true)
    }

    /// Serialized reload; a newer request cancels the in-flight one.
    private func reload(recount: Bool) {
        reloadTask?.cancel()
        isLoading = true
        errorMessage = nil
        reloadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let client = try await session.client(forDatabase: ref.database)
                if details == nil {
                    let details = try await client.tableDetails(ref)
                    self.details = details
                    self.columns = details.columns.sorted { $0.ordinal < $1.ordinal }
                }
                let filter = RowFilter(text: filterText)
                if recount {
                    totalRows = try await client.rowCount(ref, filter: filter.isActive ? filter : nil)
                    if let totalRows { page = page.clamped(totalRows: totalRows) }
                }
                let result = try await client.fetchPage(
                    ref, columns: columns, page: page, sort: sort, filter: filter.isActive ? filter : nil
                )
                guard !Task.isCancelled else { return }
                let names = result.columnNames.isEmpty ? columns.map(\.name) : result.columnNames
                rows = result.rows.enumerated().map { index, row in
                    RowItem(
                        id: page.offset + index,
                        values: Dictionary(uniqueKeysWithValues: zip(names, row.values).map { ($0, $1) })
                    )
                }
                selection.removeAll()
                isLoading = false
            } catch is CancellationError {
                // superseded by a newer reload
            } catch {
                guard !Task.isCancelled else { return }
                let dbError = (error as? DatabaseError) ?? .wrap(error, engine: session.config.engine)
                errorMessage = dbError.errorDescription
                isLoading = false
            }
        }
    }

    // MARK: - User actions

    func applyFilter() {
        page.pageIndex = 0
        reload(recount: true)
    }

    func clearFilter() {
        guard !filterText.isEmpty else { return }
        filterText = ""
        applyFilter()
    }

    func setSort(column: String) {
        if sort?.column == column {
            sort?.ascending.toggle()
        } else {
            sort = RowSort(column: column, ascending: true)
        }
        reload(recount: false)
    }

    func setSort(_ newSort: RowSort?) {
        sort = newSort
        reload(recount: false)
    }

    func nextPage() {
        guard canGoNext else { return }
        page.pageIndex += 1
        reload(recount: false)
    }

    func previousPage() {
        guard canGoPrevious else { return }
        page.pageIndex -= 1
        reload(recount: false)
    }

    func setPageSize(_ size: Int) {
        guard size != page.pageSize else { return }
        page.pageSize = size
        page.pageIndex = 0
        reload(recount: true)
    }
}
