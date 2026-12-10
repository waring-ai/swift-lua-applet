import SwiftUI

/// A toggle's `style`: a `switch`, a `checkbox` or a `button` that stays pressed while it is on.
struct AppletToggleStyle: ViewModifier {
    let name: String?

    @ViewBuilder func body(content: Content) -> some View {
        switch name {
        case "switch": content.toggleStyle(.switch)
        case "checkbox": content.toggleStyle(.checkbox)
        case "button": content.toggleStyle(.button)
        default: content
        }
    }
}
