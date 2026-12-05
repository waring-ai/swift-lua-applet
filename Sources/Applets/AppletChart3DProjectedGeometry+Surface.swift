import SwiftUI
import simd

@available(macOS 26, *)
extension AppletChart3DProjectedGeometry {
    func surface(
        _ mark: AppletNode,
        base: Color,
        opacity: Double,
        isPickable: Bool = false
    ) -> [AppletChart3DProjectedMark] {
        guard let samples = AppletChartSamples(mark: mark, surface: true),
              let coordinates = samples.surfaceCoordinates(x: projection.domains[0], z: projection.domains[2]) else {
            return []
        }

        let grid = coordinates.x.map { x in
            coordinates.z.map { z in
                SIMD3(x, samples.height(at: x, z: z), z)
            }
        }

        return grid.indices.dropLast().flatMap { column in
            coordinates.z.indices.dropLast().flatMap { row -> [AppletChart3DProjectedMark] in
                let a = grid[column][row]
                let b = grid[column][row + 1]
                let c = grid[column + 1][row + 1]
                let d = grid[column + 1][row]
                return [[a, b, d], [b, c, d]].compactMap { vertices in
                    let clipped = clipSurface(vertices)
                    let color = surfaceColor(vertices, mark: mark, base: base).opacity(opacity)
                    return polygon(clipped, color: color, surfaceID: isPickable ? mark.id : nil)
                }
            }
        }
    }

    private func clipSurface(_ vertices: [SIMD3<Double>]) -> [SIMD3<Double>] {
        let domain = projection.domains[1]
        return clip(
            clip(vertices, boundary: domain.lowerBound, sign: 1),
            boundary: domain.upperBound,
            sign: -1
        )
    }

    private func clip(_ vertices: [SIMD3<Double>], boundary: Double, sign: Double) -> [SIMD3<Double>] {
        guard let last = vertices.last else { return [] }
        var output: [SIMD3<Double>] = []
        var previous = last
        for vertex in vertices {
            let startsInside = sign * (previous.y - boundary) >= 0
            let endsInside = sign * (vertex.y - boundary) >= 0
            if startsInside != endsInside {
                let fraction = (boundary - previous.y) / (vertex.y - previous.y)
                var intersection = previous + (vertex - previous) * fraction
                intersection.y = boundary
                output.append(intersection)
            }
            if endsInside { output.append(vertex) }
            previous = vertex
        }
        return output
    }

    private func surfaceColor(_ vertices: [SIMD3<Double>], mark: AppletNode, base: Color) -> Color {
        switch mark.string("surface_style") {
        case "height":
            let domain = projection.domains[1]
            let low = mark.number("surface_y_min") ?? domain.lowerBound
            let high = mark.number("surface_y_max") ?? domain.upperBound
            let height = vertices.map(\.y).reduce(0, +) / Double(vertices.count)
            let ratio = high > low ? min(1, max(0, (height - low) / (high - low))) : 0.5
            let from = theme.appletColor(mark.string("surface_low_color")) ?? .blue
            let to = theme.appletColor(mark.string("surface_high_color")) ?? .red
            return from.mix(with: to, by: ratio)
        case "normal":
            let units = vertices.compactMap(projection.unit)
            guard units.count == 3 else { return base }
            let normal = simd_normalize(simd_cross(units[1] - units[0], units[2] - units[0]))
            return Color(red: abs(normal.x), green: abs(normal.y), blue: abs(normal.z))
        default:
            let roughness = min(1, max(0, mark.number("roughness") ?? 0.5))
            let metalness = min(1, max(0, mark.number("metalness") ?? 0))
            let units = vertices.compactMap(projection.unit)
            guard units.count == 3 else { return base }
            let normal = simd_normalize(simd_cross(units[1] - units[0], units[2] - units[0]))
            let light = simd_normalize(SIMD3(0.35, 0.85, 0.40))
            let intensity = max(0, simd_dot(normal, light))
            let shade = (0.25 + metalness * 0.3) * (1 - intensity) * (1 - roughness * 0.5)
            return base.mix(with: .black, by: shade)
        }
    }
}
