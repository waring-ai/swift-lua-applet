import SwiftUI

/// `ui.form`: a native form, its controls in labelled rows. A `ui.section` directly inside becomes one of the form's
/// own sections, with its title as the header, so a grouped form draws it as a separate group.
struct AppletFormView: View {
    let node: AppletNode
    let session: AppletSession

    var body: some View {
        let form = Form {
            ForEach(node.children) { child in
                if child.kind == .section {
                    section(child)
                } else {
                    AppletNodeView(node: child, session: session)
                }
            }
        }
        switch node.string("style") {
        case "grouped": form.formStyle(.grouped)
        case "columns": form.formStyle(.columns)
        default: form
        }
    }

    @ViewBuilder private func section(_ section: AppletNode) -> some View {
        if !section.flag("hidden") {
            Section {
                ForEach(section.children) { AppletNodeView(node: $0, session: session) }
            } header: {
                if let title = section.string("title") ?? section.string("label") { Text(title) }
            } footer: {
                if let footer = section.string("footer") { Text(footer) }
            }
        }
    }
}
