import SwiftUI

/// `ui.shape`: a circle, capsule, rectangle, rounded rectangle or ellipse, filled with a colour or a gradient, or
/// outlined when it has a `line_width`.
struct AppletShapeView: View {
    /// The shapes a script can name, checked when the interface is built so a misspelt one fails the render.
    nonisolated static let names: Set<String> = ["circle", "capsule", "rectangle", "rounded", "ellipse"]
    /// How big a shape is along an axis the script did not size, since a shape alone would take all the room.
    private static let defaultLength: CGFloat = 24

    let node: AppletNode
    @Environment(\.appletTheme) private var theme

    var body: some View {
        shape
            .frame(
                width: isSized("width") ? nil : Self.defaultLength,
                height: isSized("height") ? nil : Self.defaultLength
            )
            .accessibilityHidden(node.string("help") == nil)
    }

    @ViewBuilder private var shape: some View {
        switch node.string("label") {
        case "circle": paint(Circle())
        case "capsule": paint(Capsule())
        case "rounded": paint(RoundedRectangle(cornerRadius: node.number("corner_radius") ?? 8))
        case "ellipse": paint(Ellipse())
        default: paint(Rectangle())
        }
    }

    private func paint(_ shape: some InsettableShape) -> some View {
        let style = AppletFill(
            node.string("gradient"),
            direction: node.string("gradient_direction"),
            theme: theme
        )?.style ?? AnyShapeStyle(theme.appletColor(node.string("color")) ?? theme.accent)
        return Group {
            if let width = node.number("line_width"), width.isFinite, width > 0 {
                shape.strokeBorder(style, lineWidth: min(width, 40))
            } else {
                shape.fill(style)
            }
        }
    }

    /// Whether the script sized the shape along an axis, so that it takes the room the script gave it.
    private func isSized(_ axis: String) -> Bool {
        ["", "min_", "ideal_", "max_"].contains { node.props[$0 + axis] != nil }
    }
}
