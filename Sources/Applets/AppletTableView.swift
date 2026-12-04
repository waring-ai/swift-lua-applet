import SwiftUI

/// A table of the rows a script handed over, one `ui.column` a column. When the script made
/// it selectable, the picked row's key is the element's value.
struct AppletTableView: View {
    let node: AppletNode
    let session: AppletSession
    @Environment(\.appletTheme) private var theme

    /// A column and where its cells are in each row.
    private struct Column: Identifiable {
        let index: Int
        let node: AppletNode
        var id: String { node.id }
    }

    private static let headerHeight: CGFloat = 28
    private static let rowHeight: CGFloat = 24
    /// The room the table leaves above its first row and below its last.
    private static let inset: CGFloat = 6
    /// How many rows a table shows before it scrolls, when the script gave it no height.
    private static let shownRows = 12

    private var columns: [Column] {
        node.children.enumerated().compactMap { index, child in
            child.kind == .column && !child.flag("hidden") ? Column(index: index, node: child) : nil
        }
    }

    var body: some View {
        table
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
        Self.headerHeight + CGFloat(min(max(node.rows.count, 2), Self.shownRows)) * Self.rowHeight + Self.inset
    }

    @ViewBuilder private var table: some View {
        if node.flag("selectable") {
            Table(node.rows, selection: selection) { content }
        } else {
            Table(node.rows) { content }
        }
    }

    @TableColumnBuilder<AppletTableRow, Never>
    private var content: some TableColumnContent<AppletTableRow, Never> {
        TableColumnForEach(columns) { column in
            let width = column.node.number("width").flatMap { $0.isFinite ? CGFloat(max(20, $0)) : nil }
            TableColumn(Text(verbatim: column.node.string("label") ?? "")) { row in
                cell(row.cells[column.index], in: column.node)
            }
            .width(min: width ?? 40, ideal: width, max: width)
            .alignment(alignment(of: column.node))
        }
    }

    private func cell(_ value: AppletValue, in column: AppletNode) -> some View {
        Text(verbatim: value == .null ? "" : value.text)
            .font(.system(size: 12, design: column.flag("mono") ? .monospaced : .default))
            .foregroundStyle(theme.appletColor(column.string("color")) ?? theme.ink)
            .lineLimit(1)
    }

    private func alignment(of column: AppletNode) -> TableColumnAlignment {
        switch column.string("align") {
        case "trailing": .trailing
        case "center": .center
        default: .leading
        }
    }

    /// The table knows rows by position; the script knows them by key.
    private var selection: Binding<Int?> {
        Binding(
            get: {
                let key = session.value(for: node)
                return key == .null ? nil : node.rows.first { $0.key == key }?.id
            },
            set: { picked in
                let row = picked.flatMap { id in node.rows.first { $0.id == id } }
                session.setValue(row?.key ?? .null, for: node)
            }
        )
    }
}
