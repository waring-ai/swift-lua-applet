import Charts
import Spatial
import SwiftUI

@available(macOS 26, *)
extension AppletChart3DView {
    func symbol(_ name: String?) -> BasicChart3DSymbolShape {
        switch name {
        case "cone": .cone
        case "cube": .cube
        case "cylinder": .cylinder
        default: .sphere
        }
    }

    func symbolRotation(_ mark: AppletNode) -> Rotation3D {
        func angle(_ name: String) -> Angle2D {
            guard let value = mark.number(name), value.isFinite else { return .zero }
            return .degrees(value.truncatingRemainder(dividingBy: 360))
        }

        let x = Rotation3D(angle: angle("symbol_rotation_x"), axis: .x)
        let y = Rotation3D(angle: angle("symbol_rotation_y"), axis: .y)
        let z = Rotation3D(angle: angle("symbol_rotation_z"), axis: .z)
        return z * y * x
    }

    @Chart3DContentBuilder
    func surfaceStyle(_ surface: SurfacePlot, mark: AppletNode, color: Color) -> some Chart3DContent {
        switch mark.string("surface_style") {
        case "height":
            let heightRange = surfaceHeightRange(mark)
            if let low = theme.appletColor(mark.string("surface_low_color")),
               let high = theme.appletColor(mark.string("surface_high_color")) {
                let opacity = min(max(mark.number("opacity") ?? 1, 0), 1)
                let gradient = Gradient(colors: [low.opacity(opacity), high.opacity(opacity)])
                surface.foregroundStyle(.heightBased(gradient, yRange: heightRange))
            } else if let heightRange {
                surface.foregroundStyle(.heightBased(yRange: heightRange))
            } else {
                surface.foregroundStyle(.heightBased)
            }
        case "normal":
            surface.foregroundStyle(.normalBased)
        default:
            surface.foregroundStyle(color)
        }
    }

    @Chart3DContentBuilder
    func surfaceMaterial(_ surface: some Chart3DContent, mark: AppletNode) -> some Chart3DContent {
        let roughness = materialRatio(mark.number("roughness"))
        let metalness = materialRatio(mark.number("metalness"))
        switch (roughness, metalness) {
        case let (roughness?, metalness?): surface.roughness(roughness).metalness(metalness)
        case let (roughness?, nil): surface.roughness(roughness)
        case let (nil, metalness?): surface.metalness(metalness)
        case (nil, nil): surface
        }
    }

    private func materialRatio(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return min(max(value, 0), 1)
    }

    private func surfaceHeightRange(_ mark: AppletNode) -> ClosedRange<CGFloat>? {
        guard let low = mark.number("surface_y_min"), let high = mark.number("surface_y_max"),
              (high - low).isFinite, low < high else { return nil }
        return CGFloat(low)...CGFloat(high)
    }
}
