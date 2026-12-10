import SwiftUI

/// A table of the rows a script handed over, one `ui.column` a column. When the script made
/// it selectable, the picked row's key is the element's value, or the list of picked keys when it takes several.
/// Rows sort by a column when the script allows it, open disclosure rows when it names a `children` field, and offer
/// the script's row actions on a double-click and a right-click.
struct AppletTableView: View {
    let node: AppletNode
    let session: AppletSession
    @Environment(\.appletTheme) private var theme
    /// The row a table that takes no picks shows as clicked, so that its row actions know which row they are for.
    @State private var clickedRow: AppletTableRow.ID?

    /// A column, where its cells are in each row, and how it sorts.
    private struct Column: Identifiable {
        let index: Int
        let node: AppletNode
        let sort: AppletTableSort
        var id: String { node.id }
    }

    private static let headerHeight: CGFloat = 28
    private static let rowHeight: CGFloat = 24
    /// A row whose cells carry a second line.
    private static let tallRowHeight: CGFloat = 38
    /// The room the table leaves above its first row and below its last.
    private static let inset: CGFloat = 6
    /// How many rows a table shows before it scrolls, when the script gave it no height.
    private static let shownRows = 12

    private var columns: [Column] {
        node.children.enumerated().compactMap { index, child in
            guard child.kind == .column, !child.flag("hidden") else { return nil }
            return Column(index: index, node: child, sort: AppletTableSort(column: child, at: index, in: node))
        }
    }

    var body: some View {
        table
            .modifier(AppletTableRowActions(node: node, session: session))
            .scrollContentBackground(.hidden)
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

    private var naturalHeight: CGFloat {
        let rowHeight = node.rows.contains { !$0.subtitles.isEmpty } ? Self.tallRowHeight : Self.rowHeight
        return Self.headerHeight + CGFloat(min(max(node.rows.count, 2), Self.shownRows)) * rowHeight + Self.inset
    }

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
                cell(row, at: column.index, in: column.node)
            }
            .width(min: width ?? 40, ideal: width, max: width)
            .alignment(alignment(of: column.node))
            .customizationID(column.id)
            // Resizing stays as it always was; hiding and moving columns is the script's to offer.
            .disabledCustomizationBehavior(node.flag("customizable") ? [] : [.visibility, .reorder])
        }
    }

    /// One cell: a button when the column has a symbol and an `on_tap`, a capsule for `style = "badge"`, and
    /// otherwise text, with the column's `subtitle` field under it.
    @ViewBuilder private func cell(_ row: AppletTableRow, at index: Int, in column: AppletNode) -> some View {
        let value = row.cells[index]
        let text = value == .null ? "" : value.text
        let tint = theme.appletColor(column.tints[text] ?? column.string("color"))
        if let symbol = column.string("symbol"), column.handlers.contains("tap") {
            Button { session.tap(column, value: row.key) } label: {
                AppletButtonLabel(title: text, symbol: symbol)
            }
            .buttonStyle(.plain)
            .foregroundStyle(tint ?? theme.ink2)
            .accessibilityLabel(column.string("help") ?? column.string("label") ?? symbol)
            .modifier(AppletCellHelp(text: column.string("help")))
        } else if column.string("style") == "badge" {
            if value != .null {
                Text(verbatim: text).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(tint ?? theme.accent)
                    .lineLimit(1)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill((tint ?? theme.accent).opacity(0.14)))
            }
        } else {
            let subtitle = index < row.subtitles.count ? row.subtitles[index] : .null
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    if let symbol = column.string("symbol") { Image(systemName: symbol) }
                    Text(verbatim: text).font(.system(size: 12, design: column.flag("mono") ? .monospaced : .default))
                }
                .foregroundStyle(tint ?? theme.ink)
                if subtitle != .null {
                    Text(verbatim: subtitle.text).font(.system(size: 11)).foregroundStyle(theme.ink3)
                }
            }
            .lineLimit(1)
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

    private var currentSort: AppletTableSort? {
        let stored = AppletTableSort.valueID(of: node).flatMap { session.values[$0] }
        return AppletTableSort.current(of: node, stored: stored, columns: columns.map(\.sort))
    }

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
}

private struct AppletCellHelp: ViewModifier {
    let text: String?

    @ViewBuilder func body(content: Content) -> some View {
        if let text { content.help(text) } else { content }
    }
}
