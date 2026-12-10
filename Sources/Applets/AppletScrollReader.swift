import SwiftUI

/// Lets `ui.scroll_to` move the scroll view this wraps, when the target's nearest scroll view is this one.
struct AppletScrollReader: ViewModifier {
    /// The `ui.scroll` element this scroll view draws, or nil for the applet's own and a tab's.
    let scope: String?
    let session: AppletSession

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content.onChange(of: session.scrollRequest) { _, request in
                guard let request, request.scope == scope else { return }
                // The handler that asked may have added the target in the same render: scroll once it is laid out.
                Task { @MainActor in
                    withAnimation(.smooth) {
                        proxy.scrollTo(request.target.id, anchor: Self.unitPoint(request.target.anchor))
                    }
                }
            }
        }
    }

    private static func unitPoint(_ anchor: String?) -> UnitPoint? {
        switch anchor {
        case "top": .top
        case "center": .center
        case "bottom": .bottom
        case "leading": .leading
        case "trailing": .trailing
        default: nil
        }
    }
}
