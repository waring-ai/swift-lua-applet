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
            .modifier(AppletFocusTrigger(node: node, session: session, isFocused: $isFocused))
    }
}

/// Moves focus into a field through focus state the field already keeps, such as a number field that also watches
/// focus to tidy its text when the person leaves it.
struct AppletFocusTrigger: ViewModifier {
    let node: AppletNode
    let session: AppletSession
    let isFocused: FocusState<Bool>.Binding

    func body(content: Content) -> some View {
        content
            // A task rather than onAppear: a field in a popover can take focus only once its window is up.
            .task(id: node.id) {
                if node.flag("autofocus") { isFocused.wrappedValue = true }
                takeFocusIfAsked()
            }
            .onChange(of: session.focusRequest) { takeFocusIfAsked() }
    }

    private func takeFocusIfAsked() {
        guard let request = session.focusRequest, request.elementID == node.id else { return }
        isFocused.wrappedValue = true
        session.focusTaken(request)
    }
}
