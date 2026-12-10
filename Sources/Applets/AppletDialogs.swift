import SwiftUI

/// The questions and messages a script puts over the whole applet: the confirmation a `confirm` setting asks for
/// before a handler runs, and the alert a handler raises with `ui.alert`.
struct AppletDialogs: ViewModifier {
    let session: AppletSession

    private var isConfirming: Binding<Bool> {
        Binding(
            get: { session.confirmation != nil },
            set: { if !$0 { session.dismissConfirmation() } }
        )
    }

    private var isAlerting: Binding<Bool> {
        Binding(
            get: { session.alert != nil },
            set: { if !$0 { session.dismissAlert() } }
        )
    }

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                session.confirmation?.title ?? "",
                isPresented: isConfirming,
                titleVisibility: .visible,
                presenting: session.confirmation
            ) { confirmation in
                Button(confirmation.action, role: confirmation.isDestructive ? .destructive : nil) {
                    // The confirmation goes with the button, so the dialog closing first cannot lose it.
                    Task { await session.confirm(confirmation) }
                }
                Button("Cancel", role: .cancel) { session.dismissConfirmation() }
            } message: { confirmation in
                if let message = confirmation.message { Text(message) }
            }
            .alert(session.alert?.title ?? "", isPresented: isAlerting, presenting: session.alert) { _ in
                Button("OK") { session.dismissAlert() }
            } message: { alert in
                if let message = alert.message { Text(message) }
            }
    }
}
