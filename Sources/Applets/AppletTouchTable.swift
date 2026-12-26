#if !os(macOS)
import SwiftUI

/// A table on an iPhone or iPad. The system's `Table` shows only its first column at a compact width and squeezes
/// columns to nothing in a narrow pane; here they keep their widths and scroll sideways when they do not fit.
///
/// A tap picks a row, or opens it when the table takes no picks; touching and holding a row offers its actions.
struct AppletTouchTable: View {
    let node: AppletNode
    let session: AppletSession
    let columns: [AppletTableView.Column]
    let sort: AppletTableSort?
    let rowHeight: CGFloat
    @Environment(\.appletTheme) private var theme
    @State private var openRows: Set<AppletTableRow.ID> = []
    @State private var availableWidth: CGFloat = 0

    /// A row in view, and how many rows it sits under.
    private struct Line: Identifiable {
        let row: AppletTableRow
        let depth: Int
        var id: AppletTableRow.ID { row.id }
    }

    private static let padding: CGFloat = 10
    private static let indent: CGFloat = 16
    private static let disclosureWidth: CGFloat = 22
    /// How many rows are measured to give a column its width.
    private static let measuredRows = 60

    private var selection: AppletTableSelection { AppletTableSelection(node) }
    private var isNested: Bool { node.string("children") != nil }

    var body: some View {
        let lines = lines(of: node.rows.sorted(by: sort), depth: 0)
        let widths = widths
        let picked = selection.mode == .none ? [] : selection.ids(of: session.value(for: node), in: node.rows)
        // Up and down is left to the scroll view around a table that shows all of its rows.
        let shownRows = min(max(node.rows.count, 2), AppletTableView.shownRows)
        let scrollsDown = node.number("height") != nil || lines.count > shownRows
        ScrollView(scrollsDown ? [.horizontal, .vertical] : .horizontal) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                Section {
                    ForEach(lines) { line in
                        row(line, widths: widths, isPicked: picked.contains(line.id), picked: picked)
                        Rectangle().fill(theme.hair).frame(height: 0.5)
                    }
                } header: {
                    header(widths: widths)
                }
            }
            .frame(width: widths.reduce(0, +))
        }
        .scrollBounceBehavior(.basedOnSize, axes: [.horizontal, .vertical])
        .defaultScrollAnchor(.topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { availableWidth = $0 }
    }

    // MARK: - Header

    private func header(widths: [CGFloat]) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(columns.enumerated()), id: \.element.id) { position, column in
                Button { sortRows(by: column) } label: {
                    HStack(spacing: 4) {
                        Text(verbatim: column.node.string("label") ?? "").lineLimit(1)
                        if let sort, sort.index == column.index {
                            Image(systemName: sort.order == .forward ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                        }
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.ink2)
                    .padding(.horizontal, Self.padding)
                    .frame(width: widths[position], height: AppletTableView.headerHeight, alignment: alignment(of: column.node))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .allowsHitTesting(column.sort.isEnabled)
                .accessibilityRemoveTraits(column.sort.isEnabled ? [] : .isButton)
                .accessibilityAddTraits(.isHeader)
            }
        }
        // The rows pass under the header, so it needs a solid colour below the field's tint.
        .background(theme.field)
        .background(theme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(theme.line).frame(height: 0.5) }
    }

    /// A second tap on the column the rows run by turns them round.
    private func sortRows(by column: AppletTableView.Column) {
        guard column.sort.isEnabled else { return }
        var picked = column.sort
        if let sort, sort.index == column.index, sort.order == .forward { picked.order = .reverse }
        session.setTableSort(picked.value, for: node)
    }

    // MARK: - Rows

    @ViewBuilder private func row(
        _ line: Line,
        widths: [CGFloat],
        isPicked: Bool,
        picked: Set<AppletTableRow.ID>
    ) -> some View {
        let cells = cells(of: line, widths: widths)
            .background(isPicked ? theme.accent.opacity(0.18) : .clear)
            .contentShape(Rectangle())
        let isTappable = selection.mode != .none || node.handlers.contains("open")
        let actions = cells
            .modifier(AppletRowTap(isEnabled: isTappable) { tap(line.row, picked: picked) })
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(isPicked ? .isSelected : [])
        if AppletTableRowActions.applies(to: node) {
            // As on a Mac, the actions are for every picked row when the row held is one of them.
            let ids = isPicked ? picked : [line.id]
            actions.contextMenu {
                if node.handlers.contains("open") {
                    Button("Open", systemImage: "arrow.up.forward") { open(ids) }
                }
                AppletMenuItems(
                    items: AppletTableRowActions.menuItems(of: node),
                    session: session,
                    value: selection.value(of: ids, in: node.rows)
                )
            }
        } else {
            actions
        }
    }

    private func cells(of line: Line, widths: [CGFloat]) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(columns.enumerated()), id: \.element.id) { position, column in
                HStack(spacing: 0) {
                    if position == 0, isNested { disclosure(line) }
                    AppletTableCell(row: line.row, index: column.index, column: column.node, session: session)
                        .frame(maxWidth: .infinity, alignment: alignment(of: column.node))
                }
                .padding(.horizontal, Self.padding)
                .frame(width: widths[position], height: rowHeight)
            }
        }
    }

    @ViewBuilder private func disclosure(_ line: Line) -> some View {
        let isOpen = openRows.contains(line.id)
        Group {
            if line.row.children?.isEmpty == false {
                Button {
                    if isOpen { openRows.remove(line.id) } else { openRows.insert(line.id) }
                } label: {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.ink3)
                        .frame(width: Self.disclosureWidth, height: rowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isOpen ? "Collapse" : "Expand")
            } else {
                Color.clear.frame(width: Self.disclosureWidth)
            }
        }
        .padding(.leading, CGFloat(line.depth) * Self.indent)
    }

    private func lines(of rows: [AppletTableRow], depth: Int) -> [Line] {
        rows.flatMap { row in
            [Line(row: row, depth: depth)]
                + (openRows.contains(row.id) ? lines(of: row.children ?? [], depth: depth + 1) : [])
        }
    }

    // MARK: - Actions

    private func tap(_ row: AppletTableRow, picked: Set<AppletTableRow.ID>) {
        switch selection.mode {
        case .none:
            open([row.id])
        case .single:
            pick(picked.contains(row.id) ? [] : [row.id])
        case .multiple:
            pick(picked.symmetricDifference([row.id]))
        }
    }

    private func pick(_ ids: Set<AppletTableRow.ID>) {
        session.setValue(selection.value(of: ids, in: node.rows), for: node)
    }

    private func open(_ ids: Set<AppletTableRow.ID>) {
        guard node.handlers.contains("open") else { return }
        let keys = selection.value(of: ids, in: node.rows)
        Task { await session.send(AppletEvent(elementID: node.id, name: "open", value: keys)) }
    }

    // MARK: - Layout

    /// Each column's own width, or one that suits what it holds. Columns without a width share any room left over.
    private var widths: [CGFloat] {
        let rows = node.rows.flattened.prefix(Self.measuredRows)
        let depth = isNested ? Self.disclosureWidth + Self.indent : 0
        var widths = columns.enumerated().map { position, column in
            let extra = position == 0 ? depth : 0
            if let width = column.node.number("width"), width.isFinite { return CGFloat(max(20, width)) + extra }
            let longest = rows.reduce((column.node.string("label") ?? "").count + 2) { longest, row in
                let subtitle = column.index < row.subtitles.count ? row.subtitles[column.index] : .null
                return max(longest, length(row.cells[column.index]), length(subtitle))
            }
            return min(max(CGFloat(longest) * 7 + 2 * Self.padding, 56), 240) + extra
        }
        let spare = availableWidth - widths.reduce(0, +)
        guard spare > 0, !widths.isEmpty else { return widths }
        let flexible = columns.indices.filter { columns[$0].node.number("width") == nil }
        let shared = flexible.isEmpty ? [columns.count - 1] : Array(flexible)
        for position in shared { widths[position] += spare / CGFloat(shared.count) }
        return widths
    }

    private func length(_ value: AppletValue) -> Int {
        value == .null ? 0 : value.text.count
    }

    private func alignment(of column: AppletNode) -> Alignment {
        switch column.string("align") {
        case "trailing": .trailing
        case "center": .center
        default: .leading
        }
    }
}

/// A row that does something when tapped. A row that does not leaves the tap to what is around the table.
private struct AppletRowTap: ViewModifier {
    let isEnabled: Bool
    let action: () -> Void

    @ViewBuilder func body(content: Content) -> some View {
        if isEnabled {
            content.onTapGesture(perform: action).accessibilityAction { action() }
        } else {
            content
        }
    }
}
#endif
