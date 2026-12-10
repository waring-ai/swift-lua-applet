import SwiftUI

/// `ui.controlgroup`: buttons and menus drawn joined, as one control. Each `ui.button` runs its `on_tap` and
/// each `ui.menu` opens its items, as they would on their own.
struct AppletControlGroupView: View {
    let node: AppletNode
    let session: AppletSession

    var body: some View {
        ControlGroup {
            ForEach(node.children.filter { !$0.flag("hidden") }) { item in
                control(item)
                    .disabled(item.flag("disabled"))
                    .help(item.string("help") ?? "")
                    .accessibilityIdentifier("applet-" + item.id)
            }
        } label: {
            Text(node.string("label") ?? "")
        }
        // Like a menu, the group stays the size of its controls rather than stretching across its row.
        .fixedSize()
    }

    @ViewBuilder private func control(_ item: AppletNode) -> some View {
        let label = AppletButtonLabel(title: item.string("label") ?? "", symbol: item.string("symbol"))
        if item.kind == .menu {
            Menu {
                AppletMenuItems(items: item.children, session: session)
            } label: {
                label
            }
        } else {
            Button(role: item.string("style") == "destructive" ? .destructive : nil) {
                session.tap(item)
            } label: {
                label
            }
            .modifier(AppletKeyboardShortcut(node: item))
        }
    }
}
