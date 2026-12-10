import Foundation

/// Where a handler asked to scroll with `ui.scroll_to`: an element, and the part of the scroll view it should end up in.
nonisolated struct AppletScrollTarget: Hashable, Sendable {
    /// The anchors a script may name. Without one the scroll view moves only as far as it takes to show the element.
    static let anchors = ["top", "center", "bottom", "leading", "trailing"]

    /// The element's id.
    var id: String
    /// One of `anchors`, or nil.
    var anchor: String?
}
