import AppKit
import SwiftUI

/// The colours an applet is drawn in. A script names them (`ink`, `accent`, `field`…) rather than choosing colours
/// of its own, so the host decides what they look like.
///
/// By default they come from the system, so an applet looks like the window around it. A host with a palette of its
/// own passes a theme to `appletTheme(_:)` on the `AppletView`.
public nonisolated struct AppletTheme: Sendable {
    /// Whether the colours are for a dark appearance. Chart palettes and shadows follow it.
    public var isDark: Bool
    /// Primary text.
    public var ink: Color
    /// Secondary text.
    public var ink2: Color
    /// Tertiary text, such as placeholders and captions.
    public var ink3: Color
    public var accent: Color
    public var ok: Color
    public var warn: Color
    public var bad: Color
    /// The background an applet sits on.
    public var panel: Color
    /// The background of fields and other inset areas.
    public var field: Color
    /// Borders and dividers.
    public var line: Color
    /// Hairline separators between the applet's own sections, such as above its log.
    public var hair: Color
    /// The background behind a warning.
    public var warnBg: Color

    // MARK: - Init

    /// The system's colours for the appearance, with any colour the host gives in their place.
    public init(
        isDark: Bool = false,
        ink: Color? = nil,
        ink2: Color? = nil,
        ink3: Color? = nil,
        accent: Color? = nil,
        ok: Color? = nil,
        warn: Color? = nil,
        bad: Color? = nil,
        panel: Color? = nil,
        field: Color? = nil,
        line: Color? = nil,
        hair: Color? = nil,
        warnBg: Color? = nil
    ) {
        self.isDark = isDark
        self.ink = ink ?? Color(nsColor: .labelColor)
        self.ink2 = ink2 ?? Color(nsColor: .secondaryLabelColor)
        self.ink3 = ink3 ?? Color(nsColor: .tertiaryLabelColor)
        self.accent = accent ?? .accentColor
        self.ok = ok ?? .green
        self.warn = warn ?? .orange
        self.bad = bad ?? .red
        self.panel = panel ?? Color(nsColor: .windowBackgroundColor)
        self.field = field ?? Color(nsColor: .labelColor).opacity(isDark ? 0.07 : 0.045)
        self.line = line ?? Color(nsColor: .separatorColor)
        self.hair = hair ?? Color(nsColor: .separatorColor)
        self.warnBg = warnBg ?? Color.orange.opacity(0.12)
    }

    // MARK: - Script colours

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

// MARK: - Environment

extension EnvironmentValues {
    @Entry var appletTheme = AppletTheme()
    /// The theme a host chose with `appletTheme(_:)`; nil to follow the system.
    @Entry var hostAppletTheme: AppletTheme?
}

public extension View {
    /// Draws the applets inside this view in `theme` instead of the system's colours.
    func appletTheme(_ theme: AppletTheme) -> some View {
        environment(\.hostAppletTheme, theme)
    }
}
