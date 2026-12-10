import SwiftUI

/// The `shortcut` a script gave a button or a menu item, as a SwiftUI keyboard shortcut. The runtime has already
/// refused shortcuts that name no key, so one that fails to parse here is simply left off.
struct AppletKeyboardShortcut: ViewModifier {
    let node: AppletNode

    private var shortcut: AppletShortcut? {
        node.string("shortcut").flatMap { try? AppletShortcut(parsing: $0, for: node.id) }
    }

    @ViewBuilder func body(content: Content) -> some View {
        if let shortcut {
            content.keyboardShortcut(
                Self.keyEquivalent(shortcut.key),
                modifiers: Self.eventModifiers(shortcut.modifiers)
            )
        } else {
            content
        }
    }

    private static func keyEquivalent(_ key: AppletShortcut.Key) -> KeyEquivalent {
        switch key {
        case .character(let character): KeyEquivalent(character)
        case .named(let name):
            switch name {
            case .return: .return
            case .escape: .escape
            case .delete: .delete
            case .deleteForward: .deleteForward
            case .tab: .tab
            case .space: .space
            case .up: .upArrow
            case .down: .downArrow
            case .left: .leftArrow
            case .right: .rightArrow
            case .home: .home
            case .end: .end
            case .pageUp: .pageUp
            case .pageDown: .pageDown
            }
        }
    }

    private static func eventModifiers(_ modifiers: Set<AppletShortcut.Modifier>) -> EventModifiers {
        var result: EventModifiers = []
        for modifier in modifiers {
            switch modifier {
            case .command: result.insert(.command)
            case .shift: result.insert(.shift)
            case .option: result.insert(.option)
            case .control: result.insert(.control)
            }
        }
        return result
    }
}
