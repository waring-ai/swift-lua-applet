import Foundation

/// How a table orders its rows: by one column's cells, either way. The table sorts on the host, so the person can
/// order the rows without the script handing them over again.
nonisolated struct AppletTableSort: SortComparator, Hashable, Sendable {
    /// Where the column's cells are in each row.
    var index: Int
    /// The row field the column shows, which is how the script names the sort.
    var field: String
    /// False for a column that does not sort. Its header can still be clicked, so the table ignores the pick.
    var isEnabled = true
    var order: SortOrder = .forward

    /// Empty cells go last whichever way the rows run, numbers come before text, and text compares as Finder does,
    /// so `"item 2"` comes before `"item 10"`.
    func compare(_ lhs: AppletTableRow, _ rhs: AppletTableRow) -> ComparisonResult {
        let left = index < lhs.cells.count ? lhs.cells[index] : .null
        let right = index < rhs.cells.count ? rhs.cells[index] : .null
        switch (left == .null, right == .null) {
        case (true, true): return .orderedSame
        case (true, false): return .orderedDescending
        case (false, true): return .orderedAscending
        case (false, false): break
        }
        let result = Self.compare(left, right)
        guard order == .reverse else { return result }
        switch result {
        case .orderedAscending: return .orderedDescending
        case .orderedDescending: return .orderedAscending
        case .orderedSame: return .orderedSame
        }
    }

    private static func compare(_ lhs: AppletValue, _ rhs: AppletValue) -> ComparisonResult {
        switch (lhs.number, rhs.number) {
        case let (left?, right?):
            left < right ? .orderedAscending : left > right ? .orderedDescending : .orderedSame
        case (.some, nil): .orderedAscending
        case (nil, .some): .orderedDescending
        case (nil, nil): lhs.text.localizedStandardCompare(rhs.text)
        }
    }
}

extension AppletTableSort {
    /// The sort of the column at `index` of `table`'s children. A column sorts when it says so with `sortable`, or
    /// when its table does and it does not say otherwise; a column of buttons never does.
    init(column: AppletNode, at index: Int, in table: AppletNode) {
        let field = column.string("field") ?? column.string("label") ?? ""
        let isButton = column.string("field") == nil && column.string("symbol") != nil && column.handlers.contains("tap")
        let wanted = column.props["sortable"]?.bool ?? table.flag("sortable")
        self.init(index: index, field: field, isEnabled: wanted && !isButton && !field.isEmpty)
    }

    /// The session value a table's sort is kept under, as `{ field, ascending }`. A script's ids cannot start with
    /// `_` and positional ids hold no colon, so no element can take it.
    static func valueID(of node: AppletNode) -> String? {
        node.kind == .table ? "_sort:" + node.id : nil
    }

    /// What the session keeps for this sort, which `ui.sort` reads.
    var value: AppletValue {
        .list([.string(field), .bool(order == .forward)])
    }

    /// The sort `table` shows: the person's last pick, or else the table's `sort` and `sort_order` settings, on the
    /// first of `columns` that sorts and shows that field. Nil when nothing matches, and the rows keep their order.
    static func current(of table: AppletNode, stored: AppletValue?, columns: [AppletTableSort]) -> AppletTableSort? {
        let field: String?
        let isAscending: Bool
        if case .list(let parts) = stored, parts.count == 2 {
            field = parts[0].string
            isAscending = parts[1].bool ?? true
        } else {
            field = table.string("sort")
            isAscending = table.string("sort_order") != "descending"
        }
        guard let field, var sort = columns.first(where: { $0.isEnabled && $0.field == field }) else { return nil }
        sort.order = isAscending ? .forward : .reverse
        return sort
    }
}
