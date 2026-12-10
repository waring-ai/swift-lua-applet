import Foundation

extension AppletTableRow {
    /// Hangs each of `rows` under its parent. `parents` holds, for each row in order, its parent's position from
    /// one, or 0 for a row at the top; the prelude lists each parent before its children.
    nonisolated static func nested(_ rows: [AppletTableRow], parents: [Int]) -> [AppletTableRow] {
        var children: [Int: [Int]] = [:]
        // A parent must come before its child, which also keeps a malformed list from looping.
        for (position, parent) in parents.enumerated() where position < rows.count && parent <= position {
            children[parent, default: []].append(position + 1)
        }
        func build(_ position: Int) -> AppletTableRow {
            var row = rows[position - 1]
            if let below = children[position] { row.children = below.map(build) }
            return row
        }
        return (children[0] ?? []).map(build)
    }
}

extension [AppletTableRow] {
    /// Every row, each before the rows under it, in the order the data listed them.
    nonisolated var flattened: [AppletTableRow] {
        flatMap { [$0] + ($0.children ?? []).flattened }
    }

    /// The rows in `sort`'s order, and the rows under each in that order too. Rows that compare the same keep the
    /// order the data gave them.
    nonisolated func sorted(by sort: AppletTableSort?) -> [AppletTableRow] {
        guard let sort else { return self }
        return map { row in
            var row = row
            row.children = row.children?.sorted(by: sort)
            return row
        }
        .sorted { lhs, rhs in
            switch sort.compare(lhs, rhs) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: lhs.id < rhs.id
            }
        }
    }
}
