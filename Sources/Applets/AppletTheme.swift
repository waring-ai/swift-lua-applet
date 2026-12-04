import AppKit
import SwiftUI

/// The colours an applet is drawn in, taken from the system so an applet looks like the window around it. A script
/// names them (`ink`, `accent`, `field`…) rather than choosing colours of its own.
nonisolated struct AppletTheme: Sendable {
    var isDark = false

    var ink: Color { Color(nsColor: .labelColor) }
    var ink2: Color { Color(nsColor: .secondaryLabelColor) }
    var ink3: Color { Color(nsColor: .tertiaryLabelColor) }
    var accent: Color { .accentColor }
    var ok: Color { .green }
    var warn: Color { .orange }
    var bad: Color { .red }
    var panel: Color { Color(nsColor: .windowBackgroundColor) }
    var field: Color { Color(nsColor: .labelColor).opacity(isDark ? 0.07 : 0.045) }
    var line: Color { Color(nsColor: .separatorColor) }
    var hair: Color { Color(nsColor: .separatorColor) }
    var warnBg: Color { Color.orange.opacity(0.12) }

    /// A colour as a script names it: one of the theme's own, or `#RRGGBB`.
    func appletColor(_ name: String?) -> Color? {
        switch name {
        case nil: nil
        case "ink": ink
        case "ink2": ink2
        case "ink3": ink3
        case "accent": accent
        case "ok": ok
        case "warn": warn
        case "bad": bad
        case "panel": panel
        case "field": field
        case "line": line
        case let name?: Self.hex(name)
        }
    }

    /// `#RRGGBB`, or nil for anything else.
    static func hex(_ text: String) -> Color? {
        guard text.hasPrefix("#"), text.count == 7, let value = UInt32(text.dropFirst(), radix: 16) else { return nil }
        return Color(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

extension EnvironmentValues {
    @Entry var appletTheme = AppletTheme()
}
