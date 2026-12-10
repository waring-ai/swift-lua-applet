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
    /// A row whose cells carry a second line.
    private static let tallRowHeight: CGFloat = 38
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
        let rowHeight = node.rows.contains { !$0.subtitles.isEmpty } ? Self.tallRowHeight : Self.rowHeight
        return Self.headerHeight + CGFloat(min(max(node.rows.count, 2), Self.shownRows)) * rowHeight + Self.inset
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
                cell(row, at: column.index, in: column.node)
            }
            .width(min: width ?? 40, ideal: width, max: width)
            .alignment(alignment(of: column.node))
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

private struct AppletCellHelp: ViewModifier {
    let text: String?

    @ViewBuilder func body(content: Content) -> some View {
        if let text { content.help(text) } else { content }
    }
}
