import Charts
import SwiftUI

extension AppletChartPlot {
    func symbol(_ name: String?) -> BasicChartSymbolShape {
        switch name {
        case "square": .square
        case "triangle": .triangle
        case "diamond": .diamond
        case "pentagon": .pentagon
        case "plus": .plus
        case "cross": .cross
        case "asterisk": .asterisk
        default: .circle
        }
    }

    func hasSeriesSymbol(_ mark: AppletNode, _ point: AppletChartPoint) -> Bool {
        guard point.shape == nil, mark.string("shape") == nil,
              let name = AppletChart.series(of: point, in: mark) else { return false }
        return node.chartStyle.symbols[name] != nil
    }

    @ChartContentBuilder
    func symbolized(_ content: PointMark, _ mark: AppletNode, _ point: AppletChartPoint) -> some ChartContent {
        if hasSeriesSymbol(mark, point), let name = AppletChart.series(of: point, in: mark) {
            content.symbol(by: .value("Series", name))
        } else {
            content.symbol(symbol(point.shape ?? mark.string("shape")))
        }
    }

    func curve(_ mark: AppletNode) -> InterpolationMethod {
        switch mark.string("curve") {
        case "smooth", "catmull_rom":
            AppletChart.finiteSetting("alpha", in: mark).map {
                .catmullRom(alpha: min(max($0, 0), 1))
            } ?? .catmullRom
        case "cardinal":
            .cardinal(tension: min(max(AppletChart.finiteSetting("tension", in: mark) ?? 0, 0), 1))
        case "monotone": .monotone
        case "step": .stepCenter
        case "step_start": .stepStart
        case "step_end": .stepEnd
        default: .linear
        }
    }

    func stroke(_ mark: AppletNode, point: AppletChartPoint?, width: CGFloat) -> StrokeStyle {
        let series = point.flatMap { AppletChart.series(of: $0, in: mark) } ?? mark.string("label")
        let mapped = series.flatMap { node.chartStyle.strokes[$0] }
        let booleanDash: [Double]? = mark.props["dash"] == nil ? nil : (mark.flag("dash") ? [5, 4] : [])
        let dash = mark.chartStyle.dash ?? booleanDash ?? mapped?.dash ?? []
        return StrokeStyle(
            lineWidth: (AppletChart.finiteSetting("width", in: mark) ?? mapped?.width)
                .map { min(max($0, 0.5), 12) } ?? width,
            lineCap: .round,
            lineJoin: .round,
            dash: dash.map { CGFloat($0) }
        )
    }

    var numericSizeDomain: ClosedRange<Double>? {
        guard node.chartStyle.sizeRange != nil else { return nil }
        let values = AppletChart.plots(in: node)
            .filter { $0.kind == .point || ($0.kind == .line && $0.flag("symbol")) }
            .lazy.flatMap(\.points).compactMap(\.size).filter(\.isFinite)
        guard let low = values.min(), let high = values.max() else { return nil }
        return low...high
    }

    func symbolSize(
        _ mark: AppletNode,
        _ point: AppletChartPoint,
        domain: ClosedRange<Double>?,
        fallback: Double
    ) -> CGFloat {
        if let value = point.size, value.isFinite {
            guard let domain, let range = node.chartStyle.sizeRange else { return max(0, value) }
            let span = domain.upperBound / 2 - domain.lowerBound / 2
            let fraction = span > 0 ? (value / 2 - domain.lowerBound / 2) / span : 0.5
            return (1 - fraction) * range.lowerBound + fraction * range.upperBound
        }
        let mapped = AppletChart.series(of: point, in: mark).flatMap { node.chartStyle.symbolSizes[$0] }
        return max(0, AppletChart.finiteSetting("size", in: mark) ?? mapped ?? fallback)
    }
}
