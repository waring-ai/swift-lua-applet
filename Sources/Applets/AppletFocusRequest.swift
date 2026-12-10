import Foundation

/// A handler's `ui.focus(id)`: the text field or editor that should take the keyboard once it is showing.
nonisolated struct AppletFocusRequest: Hashable, Sendable {
    var elementID: String
    /// Tells two requests for the same element apart, so asking again focuses it again.
    var serial: Int
}
