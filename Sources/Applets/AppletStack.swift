import SwiftUI

/// A vertical or horizontal stack of an element's children. With `lazy = true` it builds only the children a scroll
/// view around it shows, so a long list stays cheap.
struct AppletStack<Content: View>: View {
    let axis: Axis
    let isLazy: Bool
    let alignment: Alignment
    let spacing: CGFloat?
    @ViewBuilder let content: Content

    var body: some View {
        switch (axis, isLazy) {
        case (.vertical, false): VStack(alignment: alignment.horizontal, spacing: spacing) { content }
        case (.vertical, true): LazyVStack(alignment: alignment.horizontal, spacing: spacing) { content }
        case (.horizontal, false): HStack(alignment: alignment.vertical, spacing: spacing) { content }
        case (.horizontal, true): LazyHStack(alignment: alignment.vertical, spacing: spacing) { content }
        }
    }
}
