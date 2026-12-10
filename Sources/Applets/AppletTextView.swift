import SwiftUI

/// `ui.text`: one run of text, optionally inline Markdown and optionally after an SF Symbol.
struct AppletTextView: View {
    let node: AppletNode
    @Environment(\.appletTheme) private var theme

    var body: some View {
        let lines = node.integer("lines").map { max(1, $0) } ?? (truncation == nil ? nil : 1)
        return content
            .font(.system(size: fontSize, weight: fontWeight, design: node.flag("mono") ? .monospaced : .default))
            .italic(node.flag("italic"))
            .strikethrough(node.flag("strikethrough"))
            .underline(node.flag("underline"))
            .foregroundStyle(theme.ink)
            .multilineTextAlignment(alignment)
            .lineLimit(lines)
            .truncationMode(truncation ?? .tail)
            .fixedSize(horizontal: false, vertical: lines == nil)
            .modifier(AppletSelectable(enabled: node.flag("selectable")))
            // A script's Markdown may carry links; an applet shows them but never leaves the app for one.
            .environment(\.openURL, OpenURLAction { _ in .discarded })
    }

    @ViewBuilder private var content: some View {
        if let symbol = node.string("symbol") {
            Label { Text(Self.text(of: node)) } icon: { Image(systemName: symbol) }
                .labelStyle(.titleAndIcon)
        } else {
            Text(Self.text(of: node))
        }
    }

    /// The text to draw: the label as written, or its inline Markdown when the script asked for it. Markdown that
    /// does not parse is shown as written rather than lost.
    static func text(of node: AppletNode) -> AttributedString {
        let label = node.string("label") ?? ""
        guard node.flag("markdown") else { return AttributedString(label) }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: label, options: options)) ?? AttributedString(label)
    }

    private var alignment: TextAlignment {
        switch node.string("text_align") {
        case "center": .center
        case "trailing": .trailing
        default: .leading
        }
    }

    private var truncation: Text.TruncationMode? {
        switch node.string("truncate") {
        case "head": .head
        case "middle": .middle
        case "tail": .tail
        default: nil
        }
    }

    private var fontSize: CGFloat {
        if let size = node.number("size") { return min(max(size, 6), 96) }
        switch node.string("font") {
        case "title": return 20
        case "headline": return 14
        case "caption": return 11
        default: return 13
        }
    }

    private var fontWeight: Font.Weight {
        switch node.string("weight") {
        case "regular": return .regular
        case "medium": return .medium
        case "semibold": return .semibold
        case "bold": return .bold
        default: return node.string("font") == "title" || node.string("font") == "headline" ? .semibold : .regular
        }
    }
}
