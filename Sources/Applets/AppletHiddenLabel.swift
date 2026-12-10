import SwiftUI

/// A control with no label of its own leaves out the room a label would take.
struct AppletHiddenLabel: ViewModifier {
    let isHidden: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if isHidden { content.labelsHidden() } else { content }
    }
}
