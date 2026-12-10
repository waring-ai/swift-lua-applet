import Foundation

/// A question asked before a button's or a menu item's `on_tap` runs, from its `confirm` setting. The handler runs
/// only once the person picks the action.
nonisolated struct AppletConfirmation: Hashable, Sendable {
    var title: String
    var message: String?
    /// The label of the button that goes ahead.
    var action: String
    /// Whether the action is drawn as destructive, as the element's `style = "destructive"` says.
    var isDestructive: Bool
    /// What is sent once the person goes ahead.
    var event: AppletEvent

    /// Nil when `node` asks for no confirmation.
    init?(_ node: AppletNode, event: AppletEvent) {
        guard let title = node.string("confirm"), !title.isEmpty else { return nil }
        self.title = title
        message = node.string("confirm_message")
        let label = node.string("label") ?? ""
        action = node.string("confirm_action") ?? (label.isEmpty ? "Confirm" : label)
        isDestructive = node.string("style") == "destructive"
        self.event = event
    }
}
