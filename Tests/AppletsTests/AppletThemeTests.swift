import SwiftUI
import Testing
@testable import Applets

struct AppletThemeTests {
    @Test func aHostsColoursReplaceTheSystemsAndScriptsNameThem() {
        let theme = AppletTheme(isDark: true, accent: .purple, panel: .black)

        #expect(theme.isDark)
        #expect(theme.appletColor("accent") == .purple)
        #expect(theme.appletColor("panel") == .black)
        #expect(theme.appletColor("ink") == Color(nsColor: .labelColor))
        #expect(theme.appletColor("#FF0000") == Color(red: 1, green: 0, blue: 0))
        #expect(theme.appletColor("chartreuse") == nil)
    }
}
