import Charts
import SwiftUI

struct AppletChartVectorPlot<X: Plottable, Y: Plottable> {
    struct Row {
        let x: X
        let y: Y
        let date: Date
        let xStart: X
        let xEnd: X
        let yStart: Y
        let yEnd: Y
        let angleStart: Double
        let angleEnd: Double
        let innerRadius: CGFloat
        let outerRadius: CGFloat
        let size: CGFloat
        let stroke: StrokeStyle
        let color: Color
        let series: String
        let strand: String
        let opacity: CGFloat
        let accessibilityLabel: String
        let accessibilityValue: String
    }

    let mark: AppletNode
    let rows: [Row]
    let xTitle: String
    let yTitle: String
    let xUnit: Calendar.Component?
    let isHorizontal: Bool
    let color: Color
    let hasRowColors: Bool
    let usesSeriesSymbols: Bool
    let stroke: StrokeStyle
    let curve: InterpolationMethod
    let stacking: MarkStackingMethod

    @ChartContentBuilder
    var content: some ChartContent {
        if mark.flag("function_plot"), mark.string("accessibility_label_by") == nil,
           mark.string("accessibility_value_by") == nil, let samples = AppletChartSamples(mark: mark) {
            function(samples)
        } else {
            shape
        }
    }

    // MARK: - Geometry

    @ChartContentBuilder
    private var shape: some ChartContent {
        switch mark.kind {
        case .bar:
            bar
        case .line:
            style(LinePlot(rows, x: x, y: y, series: strand).lineStyle(\.stroke)).interpolationMethod(curve)
        case .area:
            area
        case .point:
            if usesSeriesSymbols {
                style(PointPlot(rows, x: x, y: y).symbolSize(\.size).symbol(by: series))
            } else {
                style(PointPlot(rows, x: x, y: y).symbolSize(\.size))
            }
        case .rectangle:
            rectangle.cornerRadius(mark.number("corner_radius") ?? 0)
        case .rule:
            rule
        case .sector:
            style(SectorPlot(
                rows,
                angle: .value(yTitle, \.angleStart, \.angleEnd),
                innerRadius: .ratio(\.innerRadius),
                outerRadius: .ratio(\.outerRadius),
                angularInset: AppletChart.sectorGap(mark)
            )).cornerRadius(mark.number("corner_radius") ?? 2)
        default:
            ChartContentBuilder.buildBlock()
        }
    }

    @ChartContentBuilder
    private var bar: some ChartContent {
        if hasXRange {
            barStyle(BarPlot(rows, xStart: xStart, xEnd: xEnd, y: y, height: thickness))
        } else if hasYRange {
            barStyle(BarPlot(rows, x: x, yStart: yStart, yEnd: yEnd, width: thickness))
        } else if let xUnit {
            let time = PlottableProjection<Row, Date>.value(xTitle, \.date, unit: xUnit)
            barStyle(BarPlot(rows, x: time, y: y, stacking: stacking))
        } else {
            barStyle(BarPlot(
                rows,
                x: x,
                y: y,
                width: isHorizontal ? .automatic : thickness,
                height: isHorizontal ? thickness : .automatic,
                stacking: stacking
            ))
        }
    }

    @ChartContentBuilder
    private var area: some ChartContent {
        if hasXRange {
            style(AreaPlot(rows, xStart: xStart, xEnd: xEnd, y: y, series: strand)).interpolationMethod(curve)
        } else if hasYRange {
            style(AreaPlot(rows, x: x, yStart: yStart, yEnd: yEnd, series: strand)).interpolationMethod(curve)
        } else {
            style(AreaPlot(rows, x: x, y: y, series: strand, stacking: stacking)).interpolationMethod(curve)
        }
    }

    @ChartContentBuilder
    private var rectangle: some ChartContent {
        switch (hasXRange, hasYRange) {
        case (true, true):
            style(RectanglePlot(rows, xStart: xStart, xEnd: xEnd, yStart: yStart, yEnd: yEnd))
        case (true, false):
            style(RectanglePlot(rows, xStart: xStart, xEnd: xEnd, y: y, height: rectangleHeight))
        case (false, true):
            style(RectanglePlot(rows, x: x, yStart: yStart, yEnd: yEnd, width: thickness))
        case (false, false):
            style(RectanglePlot(rows, x: x, y: y, width: thickness, height: rectangleHeight))
        }
    }

    @ChartContentBuilder
    private var rule: some ChartContent {
        if hasXRange {
            style(RulePlot(rows, xStart: xStart, xEnd: xEnd, y: y).lineStyle(\.stroke))
        } else if hasYRange {
            style(RulePlot(rows, x: x, yStart: yStart, yEnd: yEnd).lineStyle(\.stroke))
        } else if mark.points.first?.ruleAxis == "y" {
            style(RulePlot(rows, y: y).lineStyle(\.stroke))
        } else {
            style(RulePlot(rows, x: x).lineStyle(\.stroke))
        }
    }

    @ChartContentBuilder
    private func function(_ samples: AppletChartSamples) -> some ChartContent {
        if let domain = samples.parameterDomain {
            functionStyle(LinePlot(x: xTitle, y: yTitle, t: mark.string("t_label") ?? "t", domain: domain) {
                samples.point(at: $0)
            }).lineStyle(stroke)
        } else if mark.kind == .line {
            functionStyle(LinePlot(x: xTitle, y: yTitle, domain: samples.xDomain) { samples.height(at: $0) })
                .lineStyle(stroke)
        } else if samples.hasBounds {
            functionStyle(AreaPlot(x: xTitle, yStart: yTitle, yEnd: yTitle, domain: samples.xDomain) {
                samples.bounds(at: $0)
            })
        } else {
            functionStyle(AreaPlot(x: xTitle, y: yTitle, domain: samples.xDomain) { samples.height(at: $0) })
        }
    }

    // MARK: - Styling

    private func style(_ plot: some VectorizedChartContent<Row>, grouped: Bool = false) -> AnyChartContent {
        switch (mark.accessibilityLabel(for: mark.points.first), mark.accessibilityValue(for: mark.points.first)) {
        case (.some, .some):
            AnyChartContent(appearance(
                plot.accessibilityLabel(\.accessibilityLabel).accessibilityValue(\.accessibilityValue),
                grouped: grouped
            ))
        case (.some, nil):
            AnyChartContent(appearance(plot.accessibilityLabel(\.accessibilityLabel), grouped: grouped))
        case (nil, .some):
            AnyChartContent(appearance(plot.accessibilityValue(\.accessibilityValue), grouped: grouped))
        case (nil, nil):
            AnyChartContent(appearance(plot, grouped: grouped))
        }
    }

    @ChartContentBuilder
    private func appearance(_ plot: some VectorizedChartContent<Row>, grouped: Bool) -> some ChartContent {
        let content = plot.opacity(\.opacity)
        if grouped {
            if hasRowColors {
                content.foregroundStyle(\.color).position(by: series)
            } else {
                content.foregroundStyle(by: series).position(by: series)
            }
        } else if hasRowColors {
            content.foregroundStyle(\.color)
        } else if hasSeries {
            content.foregroundStyle(by: series)
        } else {
            content.foregroundStyle(color)
        }
    }

    private func barStyle(_ plot: some VectorizedChartContent<Row>) -> some ChartContent {
        style(plot, grouped: hasSeries && mark.string("stack") == "grouped")
            .cornerRadius(mark.number("corner_radius") ?? 2)
    }

    @ChartContentBuilder
    private func functionStyle(_ plot: some ChartContent) -> some ChartContent {
        let opacity = Double(rows.first?.opacity ?? 1)
        let content = plot.appletAccessibility(mark)
        if let label = mark.string("label") {
            content.foregroundStyle(by: .value("Series", label)).opacity(opacity)
        } else {
            content.foregroundStyle(color).opacity(opacity)
        }
    }

    private var x: PlottableProjection<Row, X> { .value(xTitle, \.x) }
    private var y: PlottableProjection<Row, Y> { .value(yTitle, \.y) }
    private var xStart: PlottableProjection<Row, X> { .value(xTitle, \.xStart) }
    private var xEnd: PlottableProjection<Row, X> { .value(xTitle, \.xEnd) }
    private var yStart: PlottableProjection<Row, Y> { .value(yTitle, \.yStart) }
    private var yEnd: PlottableProjection<Row, Y> { .value(yTitle, \.yEnd) }
    private var series: PlottableProjection<Row, String> { .value("Series", \.series) }
    private var strand: PlottableProjection<Row, String> { .value("Mark", \.strand) }
    private var thickness: MarkDimensions<Row> {
        mark.number("width").map { .fixed(max(1, $0)) } ?? .automatic
    }

    private var rectangleHeight: MarkDimensions<Row> {
        mark.number("height").map { .fixed(max(1, $0)) } ?? .automatic
    }

    private var hasXRange: Bool { mark.points.first?.xStart != nil && mark.points.first?.xEnd != nil }
    private var hasYRange: Bool { mark.points.first?.yStart != nil && mark.points.first?.yEnd != nil }
    private var hasSeries: Bool { mark.string("label") != nil || mark.points.contains { $0.series != nil } }
}
