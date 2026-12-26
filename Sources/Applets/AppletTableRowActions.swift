import SwiftUI

/// A table's row actions: `on_open` on a double-click or Return, and the `row_menu` items on a right-click. Each
/// is handed the row's key, or the list of the rows' keys when the table takes several.
struct AppletTableRowActions: ViewModifier {
    let node: AppletNode
    let session: AppletSession

    /// Whether `table` has row actions. The prelude puts its `row_menu` items after its columns.
    static func applies(to table: AppletNode) -> Bool {
        table.handlers.contains("open") || table.children.contains { $0.kind != .column }
    }

    /// The table's `row_menu`.
    static func menuItems(of table: AppletNode) -> [AppletNode] {
        table.children.filter { $0.kind != .column }
    }

    @ViewBuilder func body(content: Content) -> some View {
        if Self.applies(to: node) {
            content.contextMenu(forSelectionType: AppletTableRow.ID.self) { ids in
                // A click below the last row opens no menu.
                if !ids.isEmpty {
                    AppletMenuItems(items: menuItems, session: session, value: keys(ids))
                }
            } primaryAction: { ids in
                guard node.handlers.contains("open"), !ids.isEmpty else { return }
                let keys = keys(ids)
                Task { await session.send(AppletEvent(elementID: node.id, name: "open", value: keys)) }
            }
        } else {
            content
        }
    }

    private var menuItems: [AppletNode] {
        Self.menuItems(of: node)
    }

    private func keys(_ ids: Set<AppletTableRow.ID>) -> AppletValue {
        AppletTableSelection(node).value(of: ids, in: node.rows)
    }
}
