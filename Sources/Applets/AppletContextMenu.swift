import SwiftUI

/// The `context_menu` a script gave an element: the menu a secondary click on it opens, with the same items and
/// rules as `ui.menu`.
struct AppletContextMenu: ViewModifier {
    let items: [AppletNode]
    let session: AppletSession

    @ViewBuilder func body(content: Content) -> some View {
        if items.contains(where: { !$0.flag("hidden") }) {
            content.contextMenu { AppletMenuItems(items: items, session: session) }
        } else {
            content
        }
    }
}
