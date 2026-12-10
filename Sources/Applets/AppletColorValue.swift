import Foundation
import LuaSandbox

/// A colour picker's value as the script sees it: `#RRGGBB`, or `#RRGGBBAA` when the picker offers opacity.
nonisolated enum AppletColorValue {
    /// Red, green, blue and opacity, each from 0 to 1.
    struct Components: Hashable, Sendable {
        var red: Double
        var green: Double
        var blue: Double
        var opacity = 1.0
    }

    /// The colour `text` names, or nil for anything but `#RRGGBB` and `#RRGGBBAA`.
    static func components(from text: String?) -> Components? {
        guard let text, text.hasPrefix("#"), text.count == 7 || text.count == 9,
              let value = UInt32(text.dropFirst(), radix: 16) else { return nil }
        let rgb = text.count == 9 ? value >> 8 : value
        return Components(
            red: Double((rgb >> 16) & 0xFF) / 255,
            green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255,
            opacity: text.count == 9 ? Double(value & 0xFF) / 255 : 1
        )
    }

    /// `components` as upper-case hex, with the opacity only when the picker offers it.
    static func text(for components: Components, includesOpacity: Bool) -> String {
        // A colour picked outside sRGB can come back with channels past either end.
        func byte(_ channel: Double) -> String {
            String(format: "%02X", Int((min(max(channel, 0), 1) * 255).rounded()))
        }
        let rgb = "#" + byte(components.red) + byte(components.green) + byte(components.blue)
        return includesOpacity ? rgb + byte(components.opacity) : rgb
    }

    /// The picker's `value` setting written the way the picker writes it, or black when it has none.
    static func initialValue(for node: AppletNode) -> AppletValue {
        let start = components(from: node.string("value")) ?? Components(red: 0, green: 0, blue: 0)
        return .string(text(for: start, includesOpacity: node.flag("supports_opacity")))
    }

    /// Fails the render when the picker's `value` is not a colour it can show.
    static func validate(_ node: AppletNode) throws {
        guard let given = node.props["value"], components(from: given.string) == nil else { return }
        throw LuaError(
            kind: .host,
            message: "value on ui.colorpicker '\(node.id)' must be a colour such as \"#FF8000\""
        )
    }
}
