import Foundation

/// Which rows of a table the person can pick, and how the picked rows read as the table's value: the key of the
/// row with `selectable = true`, or the list of keys with `selectable = "multiple"`.
nonisolated struct AppletTableSelection: Sendable {
    enum Mode: Sendable {
        case none
        case single
        case multiple
    }

    let mode: Mode

    init(_ table: AppletNode) {
        if table.string("selectable") == "multiple" {
            mode = .multiple
        } else {
            mode = table.flag("selectable") ? .single : .none
        }
    }

    /// The table's value before anyone picks a row: the `value` the script gave, or nothing picked. Nil when the
    /// table takes no picks.
    func initialValue(_ given: AppletValue?) -> AppletValue? {
        mode == .none ? nil : fitted(given ?? .null)
    }

    /// `value` in the shape this table's value takes: one key, or the list of keys in a table that takes several.
    /// A list set while the table was not drawn, or a key kept from when it took one row, would otherwise reach
    /// `ui.get` and `on_change` in a shape the script does not expect.
    func fitted(_ value: AppletValue) -> AppletValue {
        switch (mode, value) {
        case (.none, _): value
        case (.single, .list(let keys)): keys.first ?? .null
        case (.single, _): value
        case (.multiple, .list): value
        case (.multiple, .null): .list([])
        case (.multiple, _): .list([value])
        }
    }

    /// What picking the rows with `ids` reads as: their keys in a table that takes several, in the order the data
    /// lists the rows, and otherwise the first one's key, or nil.
    func value(of ids: Set<AppletTableRow.ID>, in rows: [AppletTableRow]) -> AppletValue {
        let keys = rows.flattened.filter { ids.contains($0.id) }.map(\.key)
        return mode == .multiple ? .list(keys) : keys.first ?? .null
    }

    /// The rows the table's value picks: those whose key is the value, or one of the keys it lists.
    func ids(of value: AppletValue, in rows: [AppletTableRow]) -> Set<AppletTableRow.ID> {
        let keys: [AppletValue] = switch value {
        case .null: []
        case .list(let keys): keys
        default: [value]
        }
        guard !keys.isEmpty else { return [] }
        // A set, so a long list of keys from `ui.set` costs one lookup a row rather than a scan of the list.
        let wanted = Set(keys)
        return Set(rows.flattened.filter { wanted.contains($0.key) }.map(\.id))
    }
}
