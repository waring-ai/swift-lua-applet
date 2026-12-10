import SwiftUI

/// A button that opens a list of actions. Each item is a `ui.button` whose `on_tap` runs when it is chosen, a
/// `ui.divider` between groups, or a `ui.menu` that opens to the side.
struct AppletMenuView: View {
    let node: AppletNode
    let session: AppletSession

    var body: some View {
        let menu = Menu {
            AppletMenuItems(items: node.children, session: session)
        } label: {
            AppletButtonLabel(title: node.string("label") ?? "", symbol: node.string("symbol"))
        }
        // A menu stretches across its row unless held to the size of its title.
        if node.string("style") == "plain" {
            menu.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        } else {
            menu.menuStyle(.button).fixedSize()
        }
    }
}

/// A menu's or a context menu's items, drawn as menu items rather than with the settings every element takes, which a
/// menu ignores.
struct AppletMenuItems: View {
    let items: [AppletNode]
    let session: AppletSession
    /// What choosing an item hands its `on_tap`, such as the keys of the table rows a row menu was opened on.
    var value: AppletValue = .null

    var body: some View {
        ForEach(items.filter { !$0.flag("hidden") }) { item in
            let label = AppletButtonLabel(title: item.string("label") ?? "", symbol: item.string("symbol"))
            switch item.kind {
            case .divider:
                Divider()
            case .menu:
                Menu {
                    AppletMenuItems(items: item.children, session: session, value: value)
                } label: {
                    label
                }
                .disabled(item.flag("disabled"))
            default:
                Button(role: item.string("style") == "destructive" ? .destructive : nil) {
                    session.tap(item, value: value)
                } label: {
                    label
                }
                .modifier(AppletKeyboardShortcut(node: item))
                .disabled(item.flag("disabled"))
            }
        }
    }
}
