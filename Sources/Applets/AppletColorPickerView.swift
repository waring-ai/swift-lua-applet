import SwiftUI

/// `ui.colorpicker`: a colour well that opens the system colour panel. Its value is `#RRGGBB`, or `#RRGGBBAA`
/// with `supports_opacity = true`.
struct AppletColorPickerView: View {
    let node: AppletNode
    let session: AppletSession

    var body: some View {
        ColorPicker(label, selection: selection, supportsOpacity: includesOpacity)
            .modifier(AppletHiddenLabel(isHidden: label.isEmpty))
            .fixedSize()
            .accessibilityLabel(label.isEmpty ? node.id : label)
    }

    private var label: String { node.string("label") ?? "" }

    private var includesOpacity: Bool { node.flag("supports_opacity") }

    private var selection: Binding<Color> {
        Binding(
            get: {
                let value = AppletColorValue.components(from: session.value(for: node).string)
                    ?? AppletColorValue.Components(red: 0, green: 0, blue: 0)
                return Color(.sRGB, red: value.red, green: value.green, blue: value.blue, opacity: value.opacity)
            },
            set: { color in
                guard let value = Self.components(of: color) else { return }
                session.setValue(.string(AppletColorValue.text(for: value, includesOpacity: includesOpacity)), for: node)
            }
        )
    }

    private static func components(of color: Color) -> AppletColorValue.Components? {
        #if os(macOS)
        guard let srgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        return AppletColorValue.Components(
            red: srgb.redComponent,
            green: srgb.greenComponent,
            blue: srgb.blueComponent,
            opacity: srgb.alphaComponent
        )
        #else
        var (red, green, blue, opacity) = (CGFloat.zero, CGFloat.zero, CGFloat.zero, CGFloat.zero)
        guard UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &opacity) else { return nil }
        return AppletColorValue.Components(red: red, green: green, blue: blue, opacity: opacity)
        #endif
    }
}
