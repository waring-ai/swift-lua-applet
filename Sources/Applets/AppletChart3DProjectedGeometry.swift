import SwiftUI
import simd

@available(macOS 26, *)
struct AppletChart3DProjectedGeometry {
    let data: AppletChart3DData
    let theme: AppletTheme
    let projection: AppletChart3DProjection

    func marks(selection: AppletChartSelection) -> [AppletChart3DProjectedMark] {
        let palette = data.palette(theme: theme)
        let colors = data.seriesColors(theme: theme, palette: palette)
        return data.visibleMarks.flatMap { mark -> [AppletChart3DProjectedMark] in
            let opacity = min(max(mark.number("opacity") ?? 1, 0), 1)
            guard opacity > 0 else { return [] }
            let base = theme.appletColor(mark.string("color")) ?? palette[0]
            if mark.kind == .surface {
                return surface(mark, base: base, opacity: opacity, isPickable: selection.usesPointPicking)
            }
            return data.points(in: mark).enumerated().compactMap { index, point in
                let tint = AppletChart.series(of: point, in: mark).flatMap { colors[$0] }
                let color = (theme.appletColor(point.color?.label) ?? tint ?? base).opacity(opacity)
                if mark.kind == .point {
                    let key = selection.key(for: point, in: mark, at: index, includesZ: true)
                    return symbol(mark, row: point, color: color, key: key)
                }
                let key = selection.usesPointPicking
                    ? selection.key(for: point, in: mark, at: index, includesZ: true)
                    : nil
                return intervalShape(mark, row: point, color: color, key: key)
            }
        }
    }

    private func symbol(
        _ mark: AppletNode,
        row: AppletChartPoint,
        color: Color,
        key: AppletValue
    ) -> AppletChart3DProjectedMark? {
        let raw = SIMD3(row.x.number, row.y.number, row.z?.number ?? 0)
        let size = row.size ?? mark.number("size") ?? 50
        guard size > 0, let unit = projection.normalized(raw) else { return nil }
        let position = projection.project(unit)
        let radius = sqrt(min(size, 10_000) / .pi)
        let path = symbolPath(
            mark,
            kind: row.shape ?? mark.string("shape") ?? mark.string("symbol"),
            unit: unit,
            center: position.point,
            radius: radius
        )
        return AppletChart3DProjectedMark(
            path: path,
            depth: position.depth,
            color: color,
            point: position.point,
            hitRadius: max(9, radius),
            key: key,
            tooltip: tooltip(for: row)
        )
    }

    private func symbolPath(
        _ mark: AppletNode,
        kind: String?,
        unit: SIMD3<Double>,
        center: CGPoint,
        radius: CGFloat
    ) -> Path {
        let vertices: [SIMD3<Double>]
        switch kind {
        case "cube":
            vertices = [-1.0, 1.0].flatMap { x in
                [-1.0, 1.0].flatMap { y in [-1.0, 1.0].map { SIMD3(x, y, $0) } }
            }
        case "cone":
            vertices = ring(y: -1) + [SIMD3(0, 1, 0)]
        case "cylinder":
            vertices = ring(y: -1) + ring(y: 1)
        default:
            return AppletChart3DProjectedMark.disc(center, radius: radius)
        }
        let extent = max(1, min(projection.size.width, projection.size.height) - 48)
        let scale = min(0.25, radius * 1.65 / extent)
        let rotation = symbolRotation(mark)
        let projected = vertices.map { projection.project(unit + rotation.act($0) * scale).point }
        return AppletChart3DProjectedMark.path(hull(projected), closed: true)
    }

    private func symbolRotation(_ mark: AppletNode) -> simd_quatd {
        func rotation(_ axis: SIMD3<Double>, _ name: String) -> simd_quatd {
            let raw = mark.number("symbol_rotation_" + name) ?? 0
            let degrees = raw.isFinite ? raw.truncatingRemainder(dividingBy: 360) : 0
            return simd_quatd(angle: degrees * .pi / 180, axis: axis)
        }
        return rotation(SIMD3(0, 0, 1), "z") * rotation(SIMD3(0, 1, 0), "y") * rotation(SIMD3(1, 0, 0), "x")
    }

    private func ring(y: Double) -> [SIMD3<Double>] {
        (0..<12).map { index in
            let angle = Double(index) * .pi / 6
            return SIMD3(cos(angle), y, sin(angle))
        }
    }

    private func hull(_ points: [CGPoint]) -> [CGPoint] {
        let sorted = points.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }

        func half(_ points: [CGPoint]) -> [CGPoint] {
            var result: [CGPoint] = []
            for point in points {
                while result.count >= 2 {
                    let a = result[result.count - 2]
                    let b = result[result.count - 1]
                    let cross = (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x)
                    if cross > 0 { break }
                    result.removeLast()
                }
                result.append(point)
            }
            return result
        }
        return Array(half(sorted).dropLast()) + half(sorted.reversed()).dropLast()
    }

    private func intervalShape(
        _ mark: AppletNode,
        row: AppletChartPoint,
        color: Color,
        key: AppletValue?
    ) -> AppletChart3DProjectedMark? {
        let lower = [row.xStart ?? row.x, row.yStart ?? row.y, row.zStart ?? row.z ?? .number(0)]
        let upper = [row.xEnd ?? row.x, row.yEnd ?? row.y, row.zEnd ?? row.z ?? .number(0)]
        let spans = (0..<3).compactMap { axis in
            (lower[axis].number...upper[axis].number).clampedOverlap(projection.domains[axis])
        }
        guard spans.count == 3 else { return nil }
        var vertices = [SIMD3(spans[0].lowerBound, spans[1].lowerBound, spans[2].lowerBound)]
        for axis in 0..<3 where spans[axis].lowerBound != spans[axis].upperBound {
            vertices += vertices.reversed().map { vertex in
                var next = vertex
                next[axis] = spans[axis].upperBound
                return next
            }
        }
        return polygon(
            vertices,
            color: color,
            lineWidth: mark.kind == .rule ? 1 : nil,
            key: key,
            tooltip: key.map { _ in tooltip(for: row) }
        )
    }

    func polygon(
        _ vertices: [SIMD3<Double>],
        color: Color,
        lineWidth: CGFloat? = nil,
        key: AppletValue? = nil,
        tooltip: String? = nil,
        surfaceID: String? = nil
    ) -> AppletChart3DProjectedMark? {
        let projected = vertices.compactMap { raw -> AppletChart3DProjectedMark.Vertex? in
            guard let unit = projection.normalized(raw) else { return nil }
            return AppletChart3DProjectedMark.Vertex(unit: unit, position: projection.project(unit))
        }
        guard projected.count == vertices.count, projected.count > 1 else { return nil }
        return AppletChart3DProjectedMark(
            path: AppletChart3DProjectedMark.path(projected.map(\.position.point), closed: lineWidth == nil),
            depth: projected.map(\.position.depth).reduce(0, +) / Double(projected.count),
            color: color,
            lineWidth: lineWidth,
            hitRadius: lineWidth == nil ? 0 : 6,
            key: key,
            tooltip: tooltip,
            vertices: key != nil || surfaceID != nil ? projected : [],
            surfaceID: surfaceID
        )
    }

    private func tooltip(for row: AppletChartPoint) -> String {
        row.tooltip ?? [row.x.label, row.y.label, row.z?.label].compactMap { $0 }.joined(separator: ", ")
    }
}

private extension ClosedRange<Double> {
    func clampedOverlap(_ other: Self) -> Self? {
        let low = Swift.max(lowerBound, other.lowerBound)
        let high = Swift.min(upperBound, other.upperBound)
        return low <= high ? low...high : nil
    }
}
