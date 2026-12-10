import SwiftUI

/// A button that opens a small panel beside it, holding the popover's children. Whether it is open is the
/// element's value, so a handler closes it with `ui.set(id, false)`.
struct AppletPopoverView: View {
    let node: AppletNode
    let session: AppletSession
    @Environment(\.appletTheme) private var theme
    @Environment(\.controlSize) private var controlSize

    private var isPresented: Binding<Bool> {
        Binding(
            get: { session.value(for: node).bool ?? false },
            set: { session.setValue(.bool($0), for: node) }
        )
    }

    var body: some View {
        trigger.popover(isPresented: isPresented, arrowEdge: arrowEdge) {
            VStack(alignment: .leading, spacing: node.number("spacing").map { CGFloat($0) } ?? 8) {
                ForEach(node.children) { AppletNodeView(node: $0, session: session) }
            }
            .padding(12)
            .frame(width: node.number("popover_width").flatMap { $0.isFinite ? CGFloat(min(max($0, 120), 800)) : nil },
                   alignment: .leading)
            // A popover is a window of its own; it is handed what the applet's controls see.
            .environment(\.appletTheme, theme)
            .controlSize(controlSize)
        }
    }

    @ViewBuilder private var trigger: some View {
        let button = Button { isPresented.wrappedValue.toggle() } label: {
            AppletButtonLabel(title: node.string("label") ?? "", symbol: node.string("symbol"))
        }
        switch node.string("style") {
        case "prominent": button.buttonStyle(.borderedProminent).tint(theme.accent)
        case "plain": button.buttonStyle(.plain)
        default: button.buttonStyle(.bordered)
        }
    }

    private var arrowEdge: Edge {
        switch node.string("edge") {
        case "top": .top
        case "leading": .leading
        case "trailing": .trailing
        default: .bottom
        }
    }
}
