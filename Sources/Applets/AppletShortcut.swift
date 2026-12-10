import Foundation
import LuaSandbox

/// A keyboard shortcut a script gave a button or a menu item, such as `"cmd+shift+k"` or `"return"`: modifiers
/// joined by `+`, then one key.
nonisolated struct AppletShortcut: Hashable, Sendable {
    enum Modifier: Hashable, Sendable {
        case command, shift, option, control
    }

    /// Keys that have a name rather than a character of their own.
    enum NamedKey: String, CaseIterable, Sendable {
        case `return`, escape, delete, deleteForward = "deleteforward", tab, space
        case up, down, left, right, home, end, pageUp = "pageup", pageDown = "pagedown"
    }

    enum Key: Hashable, Sendable {
        case character(Character)
        case named(NamedKey)

        /// Whether the key types something, and so would be taken from a text field without a modifier.
        var isTyped: Bool {
            switch self {
            case .character: true
            case .named(let name): name == .space
            }
        }
    }

    /// The characters a shortcut may use besides letters and digits.
    static let symbols: Set<Character> = [",", ".", "/", ";", "'", "[", "]", "-", "=", "`", "\\"]

    private static let modifierNames: [String: Modifier] = [
        "cmd": .command, "command": .command, "shift": .shift,
        "option": .option, "opt": .option, "alt": .option, "ctrl": .control, "control": .control,
    ]

    private static let keyAliases: [String: NamedKey] = ["esc": .escape, "enter": .return, "backspace": .delete]

    /// The standard commands of the app around the applet. A button in its window would take them from the app's
    /// menus, so Quit, Close, Copy and the rest would run the script instead.
    private static let reserved: [String: Self] = [
        "Quit": .command("q"), "Close": .command("w"), "Hide": .command("h"), "Minimize": .command("m"),
        "Settings": .command(","), "Undo": .command("z"), "Redo": .command("z", also: .shift),
        "Cut": .command("x"), "Copy": .command("c"), "Paste": .command("v"), "Select All": .command("a"),
        "Hide Others": .command("h", also: .option), "Cycle Windows": .command("`"),
    ]

    var key: Key
    var modifiers: Set<Modifier>

    // MARK: - Parsing

    /// Reads `text`, the `shortcut` setting of element `id`, and says what is wrong with it when it names a key or a
    /// modifier there is none of.
    init(parsing text: String, for id: String) throws {
        let parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        let what = "shortcut '\(text)' on '\(id)'"
        guard let last = parts.last, !parts.contains(where: \.isEmpty) else {
            throw LuaError(kind: .host, message: "\(what) needs modifiers and a key joined by +, such as \"cmd+r\"")
        }
        var modifiers: Set<Modifier> = []
        for name in parts.dropLast() {
            guard let modifier = Self.modifierNames[name] else {
                throw LuaError(
                    kind: .host,
                    message: "\(what): unknown modifier '\(name)'; use cmd, shift, option or ctrl"
                )
            }
            modifiers.insert(modifier)
        }
        if let named = NamedKey(rawValue: last) ?? Self.keyAliases[last] {
            key = .named(named)
        } else if last.count == 1, let character = last.first, Self.isCharacterKey(character) {
            key = .character(character)
        } else {
            let names = NamedKey.allCases.map(\.rawValue).joined(separator: ", ")
            throw LuaError(
                kind: .host,
                message: "\(what): unknown key '\(last)'; use a letter, a digit, one of , . / ; ' [ ] - = ` \\ "
                    + "or \(names)"
            )
        }
        if key.isTyped, modifiers.isDisjoint(with: [.command, .option, .control]) {
            throw LuaError(
                kind: .host,
                message: "\(what): a letter, digit, symbol or space needs cmd, option or ctrl, so typing is not taken"
            )
        }
        self.modifiers = modifiers
        if let command = Self.reserved.first(where: { $0.value == self })?.key {
            throw LuaError(
                kind: .host,
                message: "\(what) is the app's \(command) command; pick another key or add a modifier"
            )
        }
    }

    private init(key: Key, modifiers: Set<Modifier>) {
        self.key = key
        self.modifiers = modifiers
    }

    private static func command(_ character: Character, also modifier: Modifier? = nil) -> Self {
        Self(key: .character(character), modifiers: Set([.command] + [modifier].compactMap(\.self)))
    }

    private static func isCharacterKey(_ character: Character) -> Bool {
        (character.isASCII && (character.isLetter || character.isNumber)) || symbols.contains(character)
    }

    /// Checks the `shortcut` setting of `node`, so a render with a key there is none of fails and says why.
    static func validate(_ node: AppletNode) throws {
        guard let value = node.props["shortcut"] else { return }
        guard node.kind == .button else {
            throw LuaError(
                kind: .host,
                message: "shortcut on '\(node.id)' works on ui.button and menu items, not ui.\(node.kind.rawValue)"
            )
        }
        guard let text = value.string else {
            throw LuaError(kind: .host, message: "shortcut on '\(node.id)' must be text such as \"cmd+r\"")
        }
        _ = try AppletShortcut(parsing: text, for: node.id)
    }
}
