import SwiftUI

/// What a surface is painted with, as a script names it: a colour, a system material, or a gradient of colours.
///
/// The prelude keeps a list of colours as one space-separated setting, so a gradient travels as plain text like
/// every other setting.
enum AppletFill {
    /// Which way a gradient runs.
    enum Direction: String {
        case vertical, horizontal, diagonal, radial
    }

    case color(Color)
    case material(Material)
    case gradient([Color], Direction)

    /// The fill a setting names, or nil when it names nothing the theme knows. One colour in a list is that colour.
    init?(_ text: String?, direction: String? = nil, theme: AppletTheme) {
        guard let text else { return nil }
        if let material = Self.materials[text] {
            self = .material(material)
            return
        }
        let names = text.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        let colors = names.compactMap(theme.appletColor)
        // A list with a name the theme does not know draws nothing rather than a gradient missing a stop.
        guard !colors.isEmpty, colors.count == names.count else { return nil }
        if colors.count == 1 {
            self = .color(colors[0])
        } else {
            self = .gradient(colors, direction.flatMap(Direction.init(rawValue:)) ?? .vertical)
        }
    }

    /// The element's own surface: its `background`, or else its `gradient`. A shape fills itself with its gradient
    /// instead, so it never doubles as the surface behind it.
    static func background(of node: AppletNode, theme: AppletTheme) -> AppletFill? {
        let direction = node.string("gradient_direction")
        if let fill = AppletFill(node.string("background"), direction: direction, theme: theme) { return fill }
        guard node.kind != .shape else { return nil }
        return AppletFill(node.string("gradient"), direction: direction, theme: theme)
    }

    var style: AnyShapeStyle {
        switch self {
        case .color(let color):
            AnyShapeStyle(color)
        case .material(let material):
            AnyShapeStyle(material)
        case .gradient(let colors, .vertical):
            AnyShapeStyle(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
        case .gradient(let colors, .horizontal):
            AnyShapeStyle(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
        case .gradient(let colors, .diagonal):
            AnyShapeStyle(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
        case .gradient(let colors, .radial):
            AnyShapeStyle(EllipticalGradient(colors: colors))
        }
    }

    private static let materials: [String: Material] = [
        "material": .regularMaterial,
        "ultra_thin_material": .ultraThinMaterial,
        "thin_material": .thinMaterial,
        "thick_material": .thickMaterial,
        "ultra_thick_material": .ultraThickMaterial,
        "bar_material": .bar,
    ]
}
