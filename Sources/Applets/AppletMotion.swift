import SwiftUI

/// How an element animates the changes between renders, and how it comes and goes, as its `animation`,
/// `animated` and `transition` settings say.
struct AppletMotion {
    /// What the animation watches: the element's whole tree when it asked to animate, or else which of its children
    /// with a `transition` are showing, so that they come and go with it even when nothing asked to animate.
    enum Key: Equatable {
        case tree(AppletNode)
        case arrivals([String])
    }

    let animation: Animation?
    let key: Key

    init(_ node: AppletNode) {
        if let name = node.string("animation") ?? Self.animatedName(node) {
            animation = Self.animation(named: name)
            key = .tree(node)
        } else {
            animation = .default
            key = .arrivals(node.children.filter { $0.props["transition"] != nil && !$0.flag("hidden") }.map(\.id))
        }
    }

    /// `animation = "none"` stops the animations of the elements around it reaching this one's changes.
    static func animation(named name: String) -> Animation? {
        switch name {
        case "none": nil
        case "spring": .spring
        default: .default
        }
    }

    static func transition(named name: String?) -> AnyTransition {
        switch name {
        case "slide": .slide
        case "scale": .scale(scale: 0.85).combined(with: .opacity)
        // Fading is SwiftUI's own default, so an element that names no transition behaves as it always has.
        default: .opacity
        }
    }

    /// `animated = true` is short for `animation = "default"`, and false for `"none"`, except on a canvas, where it
    /// runs the canvas's frame clock instead.
    private static func animatedName(_ node: AppletNode) -> String? {
        guard node.kind != .canvas, let isAnimated = node.props["animated"]?.bool else { return nil }
        return isAnimated ? "default" : "none"
    }
}
