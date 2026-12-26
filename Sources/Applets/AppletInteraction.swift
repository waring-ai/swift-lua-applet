import SwiftUI

/// What an element does with the pointer and over time: `on_tap` on an element that is not a control, `on_hover`,
/// the animation it asks for, and how it comes and goes.
struct AppletInteraction: ViewModifier {
    let node: AppletNode
    let session: AppletSession

    func body(content: Content) -> some View {
        let motion = AppletMotion(node)
        content
            .modifier(AppletPointerTarget(node: node, session: session))
            .animation(motion.animation, value: motion.key)
            // Named outright so that ui.scroll_to finds the element wherever it sits, not only in a list.
            .id(node.id)
            .transition(AppletMotion.transition(named: node.string("transition")))
    }
}

extension AppletNode.Kind {
    /// Kinds that show something rather than take input, which `on_tap` makes clickable. Controls handle their own
    /// clicks, and scroll views, splits, tables and charts need the pointer for themselves.
    var takesTapGesture: Bool {
        switch self {
        case .vstack, .hstack, .zstack, .grid, .flow, .section, .text, .image, .badge, .progress, .lines: true
        case .gauge, .shape, .groupbox, .canvas2d: true
        default: false
        }
    }
}

/// Clicks and the pointer on an element whose script listens for them. The whole frame takes the pointer, gaps and
/// padding included, so a card is one target rather than the text inside it.
private struct AppletPointerTarget: ViewModifier {
    let node: AppletNode
    let session: AppletSession
    @Environment(\.isEnabled) private var isEnabled

    private var tracksHover: Bool { node.handlers.contains("hover") }
    private var isTapTarget: Bool { node.handlers.contains("tap") && node.kind.takesTapGesture }
    private var isActive: Bool { isEnabled && !node.flag("disabled") }

    @ViewBuilder func body(content: Content) -> some View {
        if isTapTarget {
            content
                .contentShape(Rectangle())
                .onTapGesture { if isActive { session.tap(node) } }
                .onHover(perform: hover)
                .modifier(AppletLinkPointer(isActive: isActive))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { if isActive { session.tap(node) } }
        } else if tracksHover {
            content.contentShape(Rectangle()).onHover(perform: hover)
        } else {
            content
        }
    }

    private func hover(_ inside: Bool) {
        if tracksHover { session.hover(node, inside: inside) }
    }
}

/// Shows that an element can be clicked: the link pointer on a Mac, and a highlight under an iPad's pointer.
private struct AppletLinkPointer: ViewModifier {
    let isActive: Bool

    func body(content: Content) -> some View {
        #if os(macOS)
        content.pointerStyle(isActive ? .link : nil)
        #else
        content.hoverEffect(.highlight, isEnabled: isActive)
        #endif
    }
}
