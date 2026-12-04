import SwiftUI

/// A titled group the person opens and closes. Whether it is open is the element's value.
struct AppletDisclosureView: View {
    let node: AppletNode
    let session: AppletSession
    @Environment(\.appletTheme) private var theme

    private var isOpen: Bool { session.value(for: node).bool ?? false }
    private var title: String { node.string("label") ?? node.string("title") ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { session.setValue(.bool(!isOpen), for: node) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(theme.ink3)
                        .rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 10)
                    if let symbol = node.string("symbol") {
                        Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(theme.ink2)
                    }
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.ink)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(isOpen ? "Open" : "Closed")
            if isOpen {
                VStack(alignment: .leading, spacing: node.number("spacing").map { CGFloat($0) } ?? 8) {
                    ForEach(node.children) { AppletNodeView(node: $0, session: session) }
                }
                .padding(.leading, 16)
            }
        }
    }
}
