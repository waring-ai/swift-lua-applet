import SwiftUI

/// A toggle's `style`: a `switch`, a `checkbox` or a `button` that stays pressed while it is on. iOS has no
/// checkbox and draws a switch.
struct AppletToggleStyle: ViewModifier {
    let name: String?

    @ViewBuilder func body(content: Content) -> some View {
        switch name {
        case "switch": content.toggleStyle(.switch)
        #if os(macOS)
        case "checkbox": content.toggleStyle(.checkbox)
        #endif
        case "button": content.toggleStyle(.button)
        default: content
        }
    }
}
