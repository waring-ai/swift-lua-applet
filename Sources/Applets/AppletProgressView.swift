import SwiftUI

/// `ui.progress`: a bar or ring filled to `value`, or a spinner when it has none, with an optional label.
struct AppletProgressView: View {
    let node: AppletNode
    @Environment(\.controlSize) private var controlSize

    var body: some View {
        switch node.string("style") {
        case "linear": progress.progressViewStyle(.linear)
        case "circular": progress.progressViewStyle(.circular)
        default: progress
        }
    }

    @ViewBuilder private var progress: some View {
        let label = node.string("label")
        if let value = node.number("value") {
            ProgressView(value: min(max(value, 0), 1)) {
                if let label { Text(label) }
            }
        } else if node.string("control_size") == nil, controlSize == .regular, node.string("style") != "linear" {
            // A spinner is small unless the script sized it or the controls around it.
            ProgressView { if let label { Text(label) } }.controlSize(.small)
        } else {
            ProgressView { if let label { Text(label) } }
        }
    }
}
