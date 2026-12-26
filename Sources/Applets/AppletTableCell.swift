import SwiftUI

/// One cell of a table: a button when the column has a symbol and an `on_tap`, a capsule for `style = "badge"`, and
/// otherwise text, with the column's `subtitle` field under it.
struct AppletTableCell: View {
    let row: AppletTableRow
    /// Where the column's cells are in each row.
    let index: Int
    let column: AppletNode
    let session: AppletSession
    @Environment(\.appletTheme) private var theme

    var body: some View {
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
}

private struct AppletCellHelp: ViewModifier {
    let text: String?

    @ViewBuilder func body(content: Content) -> some View {
        if let text { content.help(text) } else { content }
    }
}
