import SwiftUI

/// `ui.image`: an SF Symbol, in the rendering mode and with the repeating effect the script chose. Symbols are the
/// only images an applet draws.
struct AppletSymbolView: View {
    let node: AppletNode
    @Environment(\.appletTheme) private var theme

    var body: some View {
        let name = node.string("label") ?? ""
        Image(systemName: name)
            .font(.system(size: node.number("size") ?? 14))
            .symbolRenderingMode(renderingMode)
            .modifier(AppletSymbolColors(colors: colors))
            .modifier(AppletSymbolEffect(name: node.string("effect")))
            .accessibilityLabel(node.string("help") ?? name)
    }

    private var renderingMode: SymbolRenderingMode? {
        switch node.string("rendering") {
        case "monochrome": .monochrome
        case "hierarchical": .hierarchical
        case "palette": .palette
        case "multicolor": .multicolor
        default: nil
        }
    }

    /// The palette's colours, or the single colour every other mode draws in.
    private var colors: [Color] {
        let palette = (node.string("colors") ?? "").split(separator: " ").compactMap { theme.appletColor(String($0)) }
        if node.string("rendering") == "palette", !palette.isEmpty { return palette }
        return [theme.appletColor(node.string("color")) ?? palette.first ?? theme.ink2]
    }
}

/// Up to three layer colours; a palette with more than three uses the first three, as SwiftUI does.
private struct AppletSymbolColors: ViewModifier {
    let colors: [Color]

    @ViewBuilder func body(content: Content) -> some View {
        switch colors.count {
        case 0: content
        case 1: content.foregroundStyle(colors[0])
        case 2: content.foregroundStyle(colors[0], colors[1])
        default: content.foregroundStyle(colors[0], colors[1], colors[2])
        }
    }
}

/// `effect` on a symbol, repeating for as long as it is drawn.
private struct AppletSymbolEffect: ViewModifier {
    let name: String?

    @ViewBuilder func body(content: Content) -> some View {
        switch name {
        case "pulse": content.symbolEffect(.pulse, options: .repeating)
        case "bounce": content.symbolEffect(.bounce, options: .repeating)
        case "variable_color": content.symbolEffect(.variableColor.iterative, options: .repeating)
        case "breathe": content.symbolEffect(.breathe, options: .repeating)
        default: content
        }
    }
}
