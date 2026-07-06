import Foundation

/// Pagination state for a table viewer tab.
struct QueryPage: Hashable, Sendable {
    var pageIndex: Int          // zero-based
    var pageSize: Int

    static let pageSizeOptions = [50, 100, 250, 500, 1000]

    init(pageIndex: Int = 0, pageSize: Int = 100) {
        self.pageIndex = pageIndex
        self.pageSize = pageSize
    }

    var offset: Int { pageIndex * pageSize }

    /// Total number of pages for `totalRows`, always at least 1.
    func pageCount(totalRows: Int) -> Int {
        max(1, Int(ceil(Double(totalRows) / Double(pageSize))))
    }

    /// Clamps the page index into the valid range for `totalRows`.
    func clamped(totalRows: Int) -> QueryPage {
        var copy = self
        copy.pageIndex = min(max(0, pageIndex), pageCount(totalRows: totalRows) - 1)
        return copy
    }
}

/// Server-side sort request.
struct RowSort: Hashable, Sendable {
    var column: String
    var ascending: Bool
}

/// Server-side filter: a case-insensitive substring match across text-like columns.
struct RowFilter: Hashable, Sendable {
    var text: String

    var isActive: Bool { !text.trimmingCharacters(in: .whitespaces).isEmpty }
}

/// A row prepared for the SwiftUI `Table`: stable identity plus values keyed
/// by column. (Named to avoid clashing with SwiftUI's `GridRow`.)
struct RowItem: Identifiable, Sendable {
    let id: Int                       // row index within the current page
    let values: [String: DBValue]

    subscript(column: String) -> DBValue { values[column] ?? .null }
}
