import SwiftUI

/// Puts the keyboard in a text field or editor when it appears with `autofocus = true`, and when a handler asks for
/// it with `ui.focus(id)`.
struct AppletFocus: ViewModifier {
    let node: AppletNode
    let session: AppletSession
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .focused($isFocused)
            // A task rather than onAppear: a field in a popover can take focus only once its window is up.
            .task(id: node.id) {
                if node.flag("autofocus") { isFocused = true }
                takeFocusIfAsked()
            }
            .onChange(of: session.focusRequest) { takeFocusIfAsked() }
    }

    private func takeFocusIfAsked() {
        guard let request = session.focusRequest, request.elementID == node.id else { return }
        isFocused = true
        session.focusTaken(request)
    }
}
