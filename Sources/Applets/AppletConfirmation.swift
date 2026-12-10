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
    /// Which load of the script asked, so a question asked before the script started over runs nothing after.
    var load = 0
    /// The settings of the element that asked, to tell it from another element given its id by a later render.
    private var settings: [String: AppletValue]

    /// Nil when `node` asks for no confirmation.
    init?(_ node: AppletNode, event: AppletEvent) {
        guard let title = node.string("confirm"), !title.isEmpty else { return nil }
        self.title = title
        message = node.string("confirm_message")
        let label = node.string("label") ?? ""
        action = node.string("confirm_action") ?? (label.isEmpty ? "Confirm" : label)
        isDestructive = node.string("style") == "destructive"
        self.event = event
        settings = node.props
    }

    /// Whether the element that asked is still in `tree` and still asks the same. A render that gave its id to
    /// another element, such as a positional id now naming the next row of a list, means going ahead would run a
    /// handler the person was not asked about.
    func isAsked(in tree: AppletNode) -> Bool {
        guard let node = tree.flattened.first(where: { $0.id == event.elementID }),
              node.handlers.contains(event.name),
              var asked = AppletConfirmation(node, event: event) else { return false }
        asked.load = load
        return asked == self
    }
}
