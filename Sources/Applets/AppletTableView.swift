import SwiftUI

/// A table of the rows a script handed over, one `ui.column` a column. When the script made
/// it selectable, the picked row's key is the element's value, or the list of picked keys when it takes several.
/// Rows sort by a column when the script allows it, open disclosure rows when it names a `children` field, and offer
/// the script's row actions on a double-click and a right-click.
struct AppletTableView: View {
    let node: AppletNode
    let session: AppletSession
    @Environment(\.appletTheme) private var theme
    #if os(macOS)
    /// The row a table that takes no picks shows as clicked, so that its row actions know which row they are for.
    @State private var clickedRow: AppletTableRow.ID?
    #endif

    /// A column, where its cells are in each row, and how it sorts.
    struct Column: Identifiable {
        let index: Int
        let node: AppletNode
        let sort: AppletTableSort
        var id: String { node.id }
    }

    #if os(macOS)
    static let headerHeight: CGFloat = 28
    static let rowHeight: CGFloat = 24
    /// A row whose cells carry a second line.
    static let tallRowHeight: CGFloat = 38
    #else
    // Tall enough to touch.
    static let headerHeight: CGFloat = 36
    static let rowHeight: CGFloat = 44
    static let tallRowHeight: CGFloat = 52
    #endif
    /// The room the table leaves above its first row and below its last.
    private static let inset: CGFloat = 6
    /// How many rows a table shows before it scrolls, when the script gave it no height.
    static let shownRows = 12

    private var columns: [Column] {
        node.children.enumerated().compactMap { index, child in
            guard child.kind == .column, !child.flag("hidden") else { return nil }
            return Column(index: index, node: child, sort: AppletTableSort(column: child, at: index, in: node))
        }
    }

    var body: some View {
        sized
            .background(theme.field)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.line, lineWidth: 0.5))
            .overlay {
                if node.rows.isEmpty {
                    Text(node.string("empty") ?? "No rows").font(.system(size: 12)).foregroundStyle(theme.ink3)
                        .padding(.top, Self.headerHeight)
                }
            }
            // The script's own height reaches the table through the settings every element takes.
            .frame(height: node.number("height") == nil ? naturalHeight : nil)
    }

    private var sized: some View {
        #if os(macOS)
        table
            .modifier(AppletTableRowActions(node: node, session: session))
            .scrollContentBackground(.hidden)
        #else
        AppletTouchTable(node: node, session: session, columns: columns, sort: currentSort, rowHeight: rowHeight)
        #endif
    }

    private var rowHeight: CGFloat {
        node.rows.contains { !$0.subtitles.isEmpty } ? Self.tallRowHeight : Self.rowHeight
    }

    private var naturalHeight: CGFloat {
        Self.headerHeight + CGFloat(min(max(node.rows.count, 2), Self.shownRows)) * rowHeight + Self.inset
    }

    private var currentSort: AppletTableSort? {
        let stored = AppletTableSort.valueID(of: node).flatMap { session.values[$0] }
        return AppletTableSort.current(of: node, stored: stored, columns: columns.map(\.sort))
    }

    #if os(macOS)
    // MARK: - The Mac's table

    /// One `Table` for each way of picking rows, flat or with disclosure rows. A table without picks still tracks
    /// the clicked row when it has row actions.
    @ViewBuilder private var table: some View {
        let rows = node.rows.sorted(by: currentSort)
        let layout = session.tableColumns.binding(for: node.id)
        let isNested = node.string("children") != nil
        switch selectionMode {
        case .multiple where isNested:
            Table(rows, children: \.children, selection: picks, sortOrder: sortOrder, columnCustomization: layout) {
                content
            }
        case .multiple:
            Table(rows, selection: picks, sortOrder: sortOrder, columnCustomization: layout) { content }
        case .single where isNested:
            Table(rows, children: \.children, selection: pick, sortOrder: sortOrder, columnCustomization: layout) {
                content
            }
        case .single:
            Table(rows, selection: pick, sortOrder: sortOrder, columnCustomization: layout) { content }
        case .none where isNested:
            Table(rows, children: \.children, sortOrder: sortOrder, columnCustomization: layout) { content }
        case .none:
            Table(rows, sortOrder: sortOrder, columnCustomization: layout) { content }
        }
    }

    private var selectionMode: AppletTableSelection.Mode {
        let mode = AppletTableSelection(node).mode
        return mode == .none && AppletTableRowActions.applies(to: node) ? .single : mode
    }

    @TableColumnBuilder<AppletTableRow, AppletTableSort>
    private var content: some TableColumnContent<AppletTableRow, AppletTableSort> {
        TableColumnForEach(columns) { column in
            let width = column.node.number("width").flatMap { $0.isFinite ? CGFloat(max(20, $0)) : nil }
            TableColumn(Text(verbatim: column.node.string("label") ?? ""), sortUsing: column.sort) { row in
                AppletTableCell(row: row, index: column.index, column: column.node, session: session)
            }
            .width(min: width ?? 40, ideal: width, max: width)
            .alignment(alignment(of: column.node))
            .customizationID(column.id)
            // Resizing stays as it always was; hiding and moving columns is the script's to offer.
            .disabledCustomizationBehavior(node.flag("customizable") ? [] : [.visibility, .reorder])
        }
    }

    private func alignment(of column: AppletNode) -> TableColumnAlignment {
        switch column.string("align") {
        case "trailing": .trailing
        case "center": .center
        default: .leading
        }
    }

    // MARK: - Sorting

    /// The table offers every header to click; a pick on a column that does not sort is ignored.
    private var sortOrder: Binding<[AppletTableSort]> {
        Binding(
            get: { currentSort.map { [$0] } ?? [] },
            set: { picked in
                guard let sort = picked.first, sort.isEnabled else { return }
                session.setTableSort(sort.value, for: node)
            }
        )
    }

    // MARK: - Selection

    /// The table knows rows by position; the script knows them by key.
    private var pick: Binding<AppletTableRow.ID?> {
        guard AppletTableSelection(node).mode == .single else { return $clickedRow }
        let selection = AppletTableSelection(node)
        return Binding(
            get: { selection.ids(of: session.value(for: node), in: node.rows).min() },
            set: { picked in
                session.setValue(selection.value(of: Set(picked.map { [$0] } ?? []), in: node.rows), for: node)
            }
        )
    }

    private var picks: Binding<Set<AppletTableRow.ID>> {
        let selection = AppletTableSelection(node)
        return Binding(
            get: { selection.ids(of: session.value(for: node), in: node.rows) },
            set: { session.setValue(selection.value(of: $0, in: node.rows), for: node) }
        )
    }
    #endif
}
