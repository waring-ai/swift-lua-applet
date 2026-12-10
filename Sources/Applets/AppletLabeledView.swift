import SwiftUI

/// `ui.labeled`: a label beside its children, or beside `value` when it has none, lined up with the other labels
/// in a form.
struct AppletLabeledView: View {
    let node: AppletNode
    let session: AppletSession

    var body: some View {
        let label = node.string("label") ?? ""
        if node.children.isEmpty {
            LabeledContent(label, value: node.props["value"]?.text ?? "")
        } else {
            LabeledContent {
                // Several children share the row, side by side, as the controls of one setting.
                HStack(spacing: node.number("spacing").map { CGFloat($0) } ?? 8) {
                    ForEach(node.children) { AppletNodeView(node: $0, session: session) }
                }
            } label: {
                Text(label)
            }
        }
    }
}
