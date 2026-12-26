import SwiftUI

/// The system's own colours, which AppKit and UIKit name differently.
nonisolated enum AppletSystemColor {
    #if os(macOS)
    static var ink: Color { Color(nsColor: .labelColor) }
    static var ink2: Color { Color(nsColor: .secondaryLabelColor) }
    static var ink3: Color { Color(nsColor: .tertiaryLabelColor) }
    static var panel: Color { Color(nsColor: .windowBackgroundColor) }
    static var separator: Color { Color(nsColor: .separatorColor) }
    #else
    static var ink: Color { Color(uiColor: .label) }
    static var ink2: Color { Color(uiColor: .secondaryLabel) }
    static var ink3: Color { Color(uiColor: .tertiaryLabel) }
    static var panel: Color { Color(uiColor: .systemBackground) }
    static var separator: Color { Color(uiColor: .separator) }
    #endif
}
