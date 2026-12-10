import SwiftUI

/// Lines of text from a list, such as a log. They are built lazily, so thousands of them stay cheap inside a scroll
/// view, and they do not count as elements.
struct AppletLinesView: View {
    /// The longest line shown in full, in bytes of UTF-8; a longer one is cut short.
    nonisolated static let maxLineLength = 2_000

    let node: AppletNode
    @Environment(\.appletTheme) private var theme

    var body: some View {
        if node.textLines.isEmpty, let empty = node.string("empty") {
            Text(empty).font(.system(size: fontSize)).foregroundStyle(theme.ink3)
        } else {
            LazyVStack(alignment: .leading, spacing: node.number("spacing").map { CGFloat(max(0, $0)) } ?? 1) {
                // Rows are named by position: a log grows at its end, so the rows already drawn keep their names.
                ForEach(node.textLines.indices, id: \.self) { index in
                    line(node.textLines[index])
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(AppletLineSelection(isEnabled: node.flag("selectable")))
        }
    }

    private func line(_ text: String) -> some View {
        let wraps = node.props["wrap"] != .bool(false)
        return Text(text.isEmpty ? " " : text)
            .font(.system(size: fontSize, design: node.flag("mono") ? .monospaced : .default))
            .foregroundStyle(theme.appletColor(node.string("color")) ?? theme.ink)
            .lineLimit(wraps ? nil : 1)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: wraps)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var fontSize: CGFloat {
        node.number("size").map { min(max($0, 6), 48) } ?? (node.flag("mono") ? 11.5 : 12.5)
    }
}

private struct AppletLineSelection: ViewModifier {
    let isEnabled: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if isEnabled { content.textSelection(.enabled) } else { content }
    }
}
