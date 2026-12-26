import SwiftUI

/// `ui.hsplit` and `ui.vsplit`: panes with a bar between them.
///
/// On a Mac the person drags the bars. iOS has no such split view, so the panes share the room evenly there, and
/// panes meant to sit side by side go one above another where the width is compact, as on an iPhone.
struct AppletSplitView<Panes: View>: View {
    let axis: Axis
    @ViewBuilder let panes: Panes
    #if !os(macOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    var body: some View {
        split.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    #if os(macOS)
    @ViewBuilder private var split: some View {
        switch axis {
        case .horizontal: HSplitView { panes }
        case .vertical: VSplitView { panes }
        }
    }
    #else
    private var split: some View {
        let isSideBySide = axis == .horizontal && horizontalSizeClass != .compact
        let layout = isSideBySide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return Group(subviews: panes) { panes in
            layout {
                ForEach(panes) { pane in
                    if pane.id != panes.first?.id { Divider() }
                    pane
                }
            }
        }
    }
    #endif
}
