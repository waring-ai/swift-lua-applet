import SwiftUI

/// `ui.groupbox`: the system's titled box around a group of elements, laid out as a vstack.
struct AppletGroupBoxView: View {
    let node: AppletNode
    let session: AppletSession

    var body: some View {
        if let title = node.string("label") ?? node.string("title") {
            GroupBox { content } label: { Text(title) }
        } else {
            GroupBox { content }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: node.number("spacing").map { CGFloat($0) } ?? 8) {
            ForEach(node.children) { AppletNodeView(node: $0, session: session) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
