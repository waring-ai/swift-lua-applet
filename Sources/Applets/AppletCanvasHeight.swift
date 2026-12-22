import SwiftUI

/// The height a canvas takes when the script gives no `height`: 240 points, or with a `max_height` as much of
/// the room as that allows. A canvas has no size of its own, so where nothing bounds its height, as in a
/// scrolling applet, it keeps the default.
struct AppletCanvasHeight: ViewModifier {
    private static let standard: CGFloat = 240

    let node: AppletNode

    @ViewBuilder func body(content: Content) -> some View {
        if node.number("height") != nil {
            content
        } else if node.string("max_height") == "fill" {
            content.frame(idealHeight: Self.standard, maxHeight: .infinity)
        } else if let limit = node.number("max_height"), limit.isFinite {
            content.frame(idealHeight: min(Self.standard, max(0, limit)), maxHeight: .infinity)
        } else {
            content.frame(height: Self.standard)
        }
    }
}
