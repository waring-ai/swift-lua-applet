import Charts
import Metal
import SwiftUI

@available(macOS 26, *)
struct AppletChart3DView: View {
    // RealityKit assumes a default device is present when Charts constructs its renderer.
    static let hasMetalDevice = MTLCreateSystemDefaultDevice() != nil

    let node: AppletNode
    let session: AppletSession
    @Environment(\.appletTheme) var theme

    var body: some View {
        let palette = data.palette(theme: theme)
        let colors = data.seriesColors(theme: theme, palette: palette)
        return Chart3D {
            ForEach(data.visibleMarks) { mark in
                content(mark, colors: colors, fallback: palette[0])
            }
        }
        .chartXScale(domain: data.domain("x"), type: axis("x").numericScale.native)
        .chartYScale(domain: data.domain("y"), type: axis("y").numericScale.native)
        .chartZScale(domain: data.domain("z"), type: axis("z").numericScale.native)
        .chartXAxis(axis("x").isVisible ? .automatic : .hidden)
        .when(axis("x").isVisible && axis("x").hasCustomMarks) { $0.chartXAxis { axisMarks(axis("x")) } }
        .chartYAxis(axis("y").isVisible ? .automatic : .hidden)
        .when(axis("y").isVisible && axis("y").hasCustomMarks) { $0.chartYAxis { axisMarks(axis("y")) } }
        .chartZAxis(axis("z").isVisible ? .automatic : .hidden)
        .when(axis("z").isVisible && axis("z").hasCustomMarks) { $0.chartZAxis { axisMarks(axis("z")) } }
        .chartXAxisLabel(xTitle)
        .chartYAxisLabel(yTitle)
        .chartZAxisLabel(zTitle)
        .modifier(AppletChartCameraModifier(node: node, session: session))
        .accessibilityLabel(node.string("label") ?? "3D chart")
        .accessibilityChildren { AppletChart3DAccessibilityRows(data: data) }
    }

    @Chart3DContentBuilder
    private func content(
        _ mark: AppletNode,
        colors: [String: Color],
        fallback: Color
    ) -> some Chart3DContent {
        let base = theme.appletColor(mark.string("color")) ?? fallback
        if mark.kind == .surface, let samples = AppletChartSamples(mark: mark, surface: true) {
            let surface = SurfacePlot(x: xTitle, y: yTitle, z: zTitle) { x, z in
                guard samples.xDomain.contains(x), samples.zDomain?.contains(z) == true else { return .nan }
                return samples.height(at: x, z: z)
            }
            surfaceMaterial(surfaceStyle(surface, mark: mark, color: color(base, for: mark)), mark: mark)
        } else {
            ForEach(Array(mark.points.enumerated()), id: \.offset) { _, point in
                shape(mark, point, colors: colors, base: base)
            }
            if mark.kind == .rule, mark.points.isEmpty {
                shape(mark, data.rulePoint(mark), colors: colors, base: base)
            }
        }
    }

    @Chart3DContentBuilder
    private func shape(
        _ mark: AppletNode,
        _ point: AppletChartPoint,
        colors: [String: Color],
        base: Color
    ) -> some Chart3DContent {
        let px = coordinate(xTitle, value: point.x, start: point.xStart, end: point.xEnd)
        let py = coordinate(yTitle, value: point.y, start: point.yStart, end: point.yEnd)
        let pz = coordinate(zTitle, value: point.z, start: point.zStart, end: point.zEnd)
        let series = AppletChart.series(of: point, in: mark)
        let tint = series.flatMap { colors[$0] }
        let color = color(theme.appletColor(point.color?.label) ?? tint ?? base, for: mark)
        switch mark.kind {
        case .rectangle:
            RectangleMark(x: px, y: py, z: pz)
                .foregroundStyle(color)
        case .rule:
            RuleMark(x: px, y: py, z: pz)
                .foregroundStyle(color)
        case .point:
            PointMark(x: px, y: py, z: pz)
                .foregroundStyle(color)
                .symbol(symbol(point.shape ?? mark.string("shape") ?? mark.string("symbol")))
                .symbolRotation(symbolRotation(mark))
                .symbolSize(max(0, point.size ?? mark.number("size") ?? 50))
        default:
            Chart3DContentBuilder.buildBlock()
        }
    }

    private func coordinate(
        _ title: String,
        value: AppletChartValue?,
        start: AppletChartValue?,
        end: AppletChartValue?
    ) -> PlottableValue<Double> {
        if let low = start?.number, let high = end?.number, low < high {
            return .value(title, low..<high)
        }
        return .value(title, value?.number ?? 0)
    }

    private var data: AppletChart3DData { AppletChart3DData(node: node) }
    private var xTitle: String { data.title("x") }
    private var yTitle: String { data.title("y") }
    private var zTitle: String { data.title("z") }

    private func color(_ color: Color, for mark: AppletNode) -> Color {
        color.opacity(min(max(mark.number("opacity") ?? 1, 0), 1))
    }
}
