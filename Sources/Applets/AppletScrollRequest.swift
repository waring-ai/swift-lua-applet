import Foundation

/// A scroll the session asks the views for: where to go, and which scroll view goes there.
nonisolated struct AppletScrollRequest: Hashable, Sendable {
    var target: AppletScrollTarget
    /// The `ui.scroll` element nearest above the target, or nil when there is none and the applet's own scroll view
    /// (or that of the tab showing it) does the scrolling.
    var scope: String?
    /// Tells two requests for the same place apart, so asking again scrolls again after the person scrolled away.
    var serial: Int

    /// Nil when the interface has no element with the target's id.
    init?(_ target: AppletScrollTarget, in tree: AppletNode, serial: Int) {
        guard let path = Self.path(to: target.id, in: tree) else { return nil }
        self.target = target
        scope = path.dropLast().last { $0.kind == .scroll }?.id
        self.serial = serial
    }

    /// The elements from `node` down to the one called `id`, both included.
    private static func path(to id: String, in node: AppletNode) -> [AppletNode]? {
        if node.id == id { return [node] }
        for child in node.children {
            if let rest = path(to: id, in: child) { return [node] + rest }
        }
        return nil
    }
}
