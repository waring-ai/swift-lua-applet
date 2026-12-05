import Charts
import SwiftUI

/// A chart an applet described, drawn with Swift Charts. It reads the picked value only when
/// the script made the chart selectable, so other charts do not redraw while someone types.
struct AppletChartView: View {
    let node: AppletNode
    let session: AppletSession

    @Environment(\.appletTheme) private var theme

    var body: some View {
        Group {
            if node.number("dimension") == 3 {
                if #available(macOS 26, *) {
                    chart3D.when(node.chartPresentation.legendEntries != nil) { plot in
                        let data = AppletChart3DData(node: node)
                        let colors = data.seriesColors(theme: theme, palette: data.palette(theme: theme))
                        plot.modifier(AppletChartLegend(node: node, seriesColors: colors, session: session))
                    }
                } else {
                    ContentUnavailableView("3D charts require macOS 26", systemImage: "chart.xyaxis.line")
                }
            } else {
                switch (AppletChart.Axis(node.string("x_type")), AppletChart.Axis(node.string("y_type"))) {
                case (.category, .category): plot(\.label, \.label)
                case (.category, .number): plot(\.label, \.number)
                case (.category, .date): plot(\.label, \.date)
                case (.number, .category): plot(\.number, \.label)
                case (.number, .number): plot(\.number, \.number)
                case (.number, .date): plot(\.number, \.date)
                case (.date, .category): plot(\.date, \.label)
                case (.date, .number): plot(\.date, \.number)
                case (.date, .date): plot(\.date, \.date)
                }
            }
        }
        .frame(height: node.number("height") == nil ? 220 : nil)
    }

    @available(macOS 26, *)
    @ViewBuilder
    private var chart3D: some View {
        if AppletChartSelection(node).isEnabled || !node.chartPresentation.annotations.isEmpty {
            AppletChart3DProjectedView(node: node, session: session)
        } else if AppletChart3DView.hasMetalDevice {
            AppletChart3DView(node: node, session: session)
        } else {
            ContentUnavailableView("3D charts require a Metal device", systemImage: "chart.xyaxis.line")
        }
    }

    private var picked: AppletValue? {
        guard AppletChartSelection(node).isEnabled, let value = session.values[node.id], value != .null else { return nil }
        return value
    }

    private func plot<X: Plottable, Y: Plottable>(
        _ x: KeyPath<AppletChartValue, X>,
        _ y: KeyPath<AppletChartValue, Y>
    ) -> AppletChartPlot<X, Y> {
        let picked = picked
        return AppletChartPlot(node: node, session: session, picked: picked, x: x, y: y) { key in
            guard AppletChartSelection(node).isEnabled else { return }
            // Picking the same thing again lets go of it.
            session.setValue(picked == key ? .null : key, for: node)
        }
    }
}

/// The chart itself, for one pair of axis types. Swift Charts needs those at compile time,
/// while a script only settles them when it renders.
struct AppletChartPlot<X: Plottable, Y: Plottable>: View {
    let node: AppletNode
    let session: AppletSession
    let picked: AppletValue?
    let x: KeyPath<AppletChartValue, X>
    let y: KeyPath<AppletChartValue, Y>
    let pick: (AppletValue) -> Void
    @Environment(\.appletTheme) var theme
    @State var hovered: AppletValue?
    @State var pinchAnchor: [String: AppletValue]?
    @State var lastHoverEvent: AppletValue?
    @GestureState var isMagnifying = false
    @GestureState var previewRange: AppletValue?

    var body: some View {
        let colors = seriesColors
        let colorsBySeries = Dictionary(uniqueKeysWithValues: colors.map { ($0.name, $0.color) })
        let colorDomain = numericColorDomain
        let sizeDomain = numericSizeDomain
        Chart {
            ForEach(AppletChart.plots(in: node)) { mark in
                let angles = mark.kind == .sector ? AppletChart.sectorAngles(in: mark) : []
                if usesVectorPlot(mark) {
                    vectorPlot(
                        mark,
                        angles: angles,
                        colorDomain: colorDomain,
                        colorsBySeries: colorsBySeries,
                        sizeDomain: sizeDomain
                    ).content
                } else {
                    ForEach(Array(mark.points.enumerated()), id: \.offset) { index, point in
                        let angle = angles.indices.contains(index) ? angles[index] : nil
                        styled(
                            shape(mark, point, angle: angle, sizeDomain: sizeDomain), mark, point,
                            at: index, colorDomain: colorDomain
                        )
                    }
                }
            }
            ForEach(node.children.filter { $0.kind == .rule && !$0.flag("hidden") }) { rule in
                if usesVectorPlot(rule) {
                    vectorPlot(rule, colorDomain: colorDomain, colorsBySeries: colorsBySeries).content
                } else {
                    self.rules(rule)
                }
            }
            if !isPie, let focus, let anchor = AppletChartSelection.rows(at: focus, in: node).first?.point {
                if selection.usesPointPicking {
                    PointMark(x: .value(xTitle, anchor.x[keyPath: x]), y: .value(yTitle, anchor.y[keyPath: y]))
                        .symbolSize(92)
                        .foregroundStyle(theme.ink.opacity(0.45))
                        .zIndex(-1)
                } else {
                    pointer(at: anchor, key: focus)
                }
            }
        }
        .when(!colors.isEmpty) { $0.chartForegroundStyleScale(domain: colors.map(\.name), range: colors.map(\.color)) }
        .when(!node.chartStyle.symbols.isEmpty && !colors.isEmpty) {
            $0.chartSymbolScale(domain: colors.map(\.name), range: colors.map { symbol(node.chartStyle.symbols[$0.name]) })
        }
        .modifier(AppletChartAxes(node: node, session: session))
        .chartOverlay { proxy in
            GeometryReader { geometry in
                interaction(proxy, geometry: geometry)
                presentationOverlay(proxy, geometry: geometry)
                coordinateQueries(proxy, geometry: geometry)
            }
        }
        .when(node.props["y2_type"] != nil && node.string("y2_label") != nil) { plot in
            HStack(spacing: 3) {
                plot
                Text(node.string("y2_label") ?? "").font(.caption).foregroundStyle(.secondary)
                    .fixedSize().rotationEffect(.degrees(90)).frame(width: 16)
            }
        }
        .accessibilityLabel(node.string("label") ?? node.string("y_label") ?? "Chart")
        .modifier(AppletChartLegend(node: node, seriesColors: colorsBySeries, session: session))
    }

    private func usesVectorPlot(_ mark: AppletNode) -> Bool {
        guard let first = mark.points.first else { return false }
        if mark.flag("function_plot") { return xAxis == .number && yAxis == .number }
        guard mark.flag("vectorized") || node.flag("vectorized"),
              mark.hasUniformAccessibilityOverrides,
              !mark.flag("labels"), !mark.flag("symbol"),
              mark.string("shape") == nil, mark.string("shape_by") == nil,
              mark.kind != .rule || mark.string("label") == nil else { return false }
        let hasHorizontalBounds = horizontalBounds(first) != nil
        let hasVerticalBounds = verticalBounds(first) != nil
        return mark.points.allSatisfy {
            (horizontalBounds($0) != nil) == hasHorizontalBounds
                && (verticalBounds($0) != nil) == hasVerticalBounds
        }
    }

    private func vectorPlot(
        _ mark: AppletNode,
        angles: [Range<Double>] = [],
        colorDomain: ClosedRange<Double>?,
        colorsBySeries: [String: Color],
        sizeDomain: ClosedRange<Double>? = nil
    ) -> AppletChartVectorPlot<X, Y> {
        let color = theme.appletColor(mark.string("color")) ?? (mark.kind == .rule ? theme.ink3 : palette[0])
        let rows = mark.points.enumerated().compactMap { index, point -> AppletChartVectorPlot<X, Y>.Row? in
            let angle = angles.indices.contains(index) ? angles[index] : 0..<0
            let radii = AppletChart.sectorRadii(point, in: mark)
            guard mark.kind != .sector || (!angle.isEmpty && radii.inner < radii.outer) else { return nil }
            let series = AppletChart.series(of: point, in: mark)
            let seriesColor = series.flatMap { colorsBySeries[$0] }
            return AppletChartVectorPlot<X, Y>.Row(
                x: point.x[keyPath: x],
                y: point.y[keyPath: y],
                date: point.x.date,
                xStart: (point.xStart ?? point.x)[keyPath: x],
                xEnd: (point.xEnd ?? point.x)[keyPath: x],
                yStart: (point.yStart ?? point.y)[keyPath: y],
                yEnd: (point.yEnd ?? point.y)[keyPath: y],
                angleStart: angle.lowerBound,
                angleEnd: angle.upperBound,
                innerRadius: radii.outer > 0 ? radii.inner / radii.outer : 0,
                outerRadius: radii.outer,
                size: symbolSize(mark, point, domain: sizeDomain, fallback: 50),
                stroke: stroke(mark, point: point, width: mark.kind == .rule ? 1 : 2),
                color: rowColor(point, in: mark, domain: colorDomain) ?? seriesColor ?? color,
                series: series ?? "",
                strand: mark.id + "/" + (point.series ?? ""),
                opacity: CGFloat(opacity(mark, point, at: index)),
                accessibilityLabel: mark.accessibilityLabel(for: point) ?? "",
                accessibilityValue: mark.accessibilityValue(for: point) ?? ""
            )
        }
        return AppletChartVectorPlot(
            mark: mark,
            rows: rows,
            xTitle: xTitle,
            yTitle: yTitle,
            xUnit: xAxis == .date ? unit : nil,
            isHorizontal: picksY,
            color: color,
            hasRowColors: mark.string("color_by") != nil,
            usesSeriesSymbols: mark.kind == .point && mark.points.contains { hasSeriesSymbol(mark, $0) },
            stroke: stroke(mark, point: mark.points.first, width: mark.kind == .rule ? 1 : 2),
            curve: curve(mark),
            stacking: stacking(mark)
        )
    }

    // MARK: - Marks

    @ChartContentBuilder
    private func shape(
        _ mark: AppletNode,
        _ point: AppletChartPoint,
        angle: Range<Double>?,
        sizeDomain: ClosedRange<Double>?
    ) -> some ChartContent {
        let px = PlottableValue.value(xTitle, point.x[keyPath: x])
        let py = PlottableValue.value(yTitle, point.y[keyPath: y])
        // Without a series of its own, every line in a chart would join into one.
        let strand = PlottableValue.value("Mark", mark.id + "/" + (point.series ?? ""))
        switch mark.kind {
        case .bar:
            labelled(bar(mark, point, x: px, y: py), mark, point)
                .cornerRadius(mark.number("corner_radius") ?? 2)
        case .line:
            LineMark(x: px, y: py, series: strand)
                .interpolationMethod(curve(mark))
                .lineStyle(stroke(mark, point: point, width: 2))
            if mark.flag("symbol") || mark.flag("labels") {
                labelled(symbolized(PointMark(x: px, y: py), mark, point), mark, point)
                    .symbolSize(mark.flag("symbol") ? symbolSize(mark, point, domain: sizeDomain, fallback: 36) : 0)
            }
        case .area:
            area(mark, point, x: px, y: py, series: strand)
                .interpolationMethod(curve(mark))
        case .rectangle:
            labelled(rectangle(mark, point, x: px, y: py), mark, point)
                .cornerRadius(mark.number("corner_radius") ?? 0)
        case .sector:
            if let angle, !angle.isEmpty {
                sector(mark, point, angle: angle)
            }
        case .point:
            labelled(symbolized(PointMark(x: px, y: py), mark, point), mark, point)
                .symbolSize(symbolSize(mark, point, domain: sizeDomain, fallback: 50))
        default: ChartContentBuilder.buildBlock()
        }
    }

    @ChartContentBuilder
    private func sector(_ mark: AppletNode, _ point: AppletChartPoint, angle: Range<Double>) -> some ChartContent {
        let radii = AppletChart.sectorRadii(point, in: mark)
        if radii.inner < radii.outer {
            labelled(
                SectorMark(
                    angle: .value(yTitle, angle),
                    innerRadius: .ratio(radii.inner / radii.outer),
                    outerRadius: .ratio(radii.outer),
                    angularInset: AppletChart.sectorGap(mark)
                ),
                mark,
                point
            )
            .cornerRadius(mark.number("corner_radius") ?? 2)
        }
    }

    private func bar(
        _ mark: AppletNode,
        _ point: AppletChartPoint,
        x px: PlottableValue<X>,
        y py: PlottableValue<Y>
    ) -> BarMark {
        if let (start, end) = horizontalBounds(point) {
            return BarMark(xStart: start, xEnd: end, y: py, height: thickness(mark))
        }
        if let (start, end) = verticalBounds(point) {
            return BarMark(x: px, yStart: start, yEnd: end, width: thickness(mark))
        }
        if xAxis == .date {
            return BarMark(x: .value(xTitle, point.x.date, unit: unit), y: py, stacking: stacking(mark))
        }
        if picksY {
            return BarMark(x: px, y: py, height: thickness(mark), stacking: stacking(mark))
        }
        return BarMark(x: px, y: py, width: thickness(mark), stacking: stacking(mark))
    }

    private func area(
        _ mark: AppletNode,
        _ point: AppletChartPoint,
        x px: PlottableValue<X>,
        y py: PlottableValue<Y>,
        series: PlottableValue<String>
    ) -> AreaMark {
        if let (start, end) = horizontalBounds(point) {
            return AreaMark(xStart: start, xEnd: end, y: py, series: series)
        }
        if let (start, end) = verticalBounds(point) {
            return AreaMark(x: px, yStart: start, yEnd: end, series: series)
        }
        return AreaMark(x: px, y: py, series: series, stacking: stacking(mark))
    }

    private func rectangle(
        _ mark: AppletNode,
        _ point: AppletChartPoint,
        x px: PlottableValue<X>,
        y py: PlottableValue<Y>
    ) -> RectangleMark {
        let width = thickness(mark)
        let height = mark.number("height").map { MarkDimension.fixed(max(1, $0)) } ?? .automatic
        switch (horizontalBounds(point), verticalBounds(point)) {
        case (let (xStart, xEnd)?, let (yStart, yEnd)?):
            return RectangleMark(xStart: xStart, xEnd: xEnd, yStart: yStart, yEnd: yEnd)
        case (let (start, end)?, nil):
            return RectangleMark(xStart: start, xEnd: end, y: py, height: height)
        case (nil, let (start, end)?):
            return RectangleMark(x: px, yStart: start, yEnd: end, width: width)
        case (nil, nil):
            return RectangleMark(x: px, y: py, width: width, height: height)
        }
    }

    private func horizontalBounds(_ point: AppletChartPoint) -> (PlottableValue<X>, PlottableValue<X>)? {
        guard let start = point.xStart, let end = point.xEnd else { return nil }
        return (.value(xTitle, start[keyPath: x]), .value(xTitle, end[keyPath: x]))
    }

    private func verticalBounds(_ point: AppletChartPoint) -> (PlottableValue<Y>, PlottableValue<Y>)? {
        guard let start = point.yStart, let end = point.yEnd else { return nil }
        return (.value(yTitle, start[keyPath: y]), .value(yTitle, end[keyPath: y]))
    }

    @ChartContentBuilder
    private func labelled(_ content: some ChartContent, _ mark: AppletNode, _ point: AppletChartPoint) -> some ChartContent {
        if mark.flag("labels") {
            content.annotation(position: mark.kind == .sector ? .overlay : picksY ? .trailing : .top, spacing: 3) {
                Text(valueText(point)).font(.system(size: 10)).foregroundStyle(mark.kind == .sector ? theme.ink : theme.ink2)
            }
        } else {
            content
        }
    }

    @ChartContentBuilder
    private func styled(
        _ content: some ChartContent,
        _ mark: AppletNode,
        _ point: AppletChartPoint,
        at index: Int,
        colorDomain: ClosedRange<Double>?
    ) -> some ChartContent {
        let shown = content.appletAccessibility(mark, point: point).opacity(opacity(mark, point, at: index))
        let series = AppletChart.series(of: point, in: mark)
        if let color = rowColor(point, in: mark, domain: colorDomain) {
            if mark.kind == .bar, mark.string("stack") == "grouped", let series {
                shown.foregroundStyle(color).position(by: .value("Series", series))
            } else {
                shown.foregroundStyle(color)
            }
        } else if let series {
            if mark.kind == .bar, mark.string("stack") == "grouped" {
                shown.foregroundStyle(by: .value("Series", series)).position(by: .value("Series", series))
            } else {
                shown.foregroundStyle(by: .value("Series", series))
            }
        } else {
            shown.foregroundStyle(theme.appletColor(mark.string("color")) ?? palette[0])
        }
    }

    @ChartContentBuilder
    private func rules(_ rule: AppletNode) -> some ChartContent {
        if rule.flag("rule_data") {
            ForEach(Array(rule.points.enumerated()), id: \.offset) { _, point in
                if let (start, end) = horizontalBounds(point) {
                    ruled(RuleMark(xStart: start, xEnd: end, y: .value(yTitle, point.y[keyPath: y])), rule, point: point)
                } else if let (start, end) = verticalBounds(point) {
                    ruled(RuleMark(x: .value(xTitle, point.x[keyPath: x]), yStart: start, yEnd: end), rule, point: point)
                } else if point.ruleAxis == "x" {
                    ruled(RuleMark(x: .value(xTitle, point.x[keyPath: x])), rule, point: point)
                } else if point.ruleAxis == "y" {
                    ruled(RuleMark(y: .value(yTitle, point.y[keyPath: y])), rule, point: point)
                }
            }
        } else if let value = AppletChart.ruleValue(rule, "x", on: xAxis) {
            let px = PlottableValue.value(xTitle, value[keyPath: x])
            if let start = AppletChart.ruleValue(rule, "y_start", on: yAxis),
               let end = AppletChart.ruleValue(rule, "y_end", on: yAxis) {
                ruled(RuleMark(x: px, yStart: .value(yTitle, start[keyPath: y]), yEnd: .value(yTitle, end[keyPath: y])), rule)
            } else {
                ruled(RuleMark(x: px), rule)
            }
        } else if let value = AppletChart.ruleValue(rule, "y", on: yAxis) {
            let py = PlottableValue.value(yTitle, value[keyPath: y])
            if let start = AppletChart.ruleValue(rule, "x_start", on: xAxis),
               let end = AppletChart.ruleValue(rule, "x_end", on: xAxis) {
                ruled(RuleMark(xStart: .value(xTitle, start[keyPath: x]), xEnd: .value(xTitle, end[keyPath: x]), y: py), rule)
            } else {
                ruled(RuleMark(y: py), rule)
            }
        }
    }

    private func ruled(_ mark: RuleMark, _ rule: AppletNode, point: AppletChartPoint? = nil) -> some ChartContent {
        mark
            .appletAccessibility(rule, point: point)
            .foregroundStyle(theme.appletColor(rule.string("color")) ?? theme.ink3)
            .lineStyle(stroke(rule, point: point, width: 1))
            .opacity(min(max(rule.number("opacity") ?? 1, 0), 1))
            .annotation(position: .top, alignment: .trailing, spacing: 2) {
                if let label = rule.string("label") {
                    Text(label).font(.system(size: 10)).foregroundStyle(theme.ink2)
                }
            }
    }

    /// The line under the pointer or through the picked value.
    private func pointer(at anchor: AppletChartPoint, key: AppletValue) -> some ChartContent {
        let line: RuleMark = if picksY {
            RuleMark(y: .value(yTitle, anchor.y[keyPath: y]))
        } else if xAxis == .date, hasBars {
            RuleMark(x: .value(xTitle, anchor.x.date, unit: unit))
        } else {
            RuleMark(x: .value(xTitle, anchor.x[keyPath: x]))
        }
        // Bars already step back around the one pointed at; the line would only cut through it.
        let onlyBars = AppletChart.plots(in: node).allSatisfy { $0.kind == .bar }
        return line
            .foregroundStyle(theme.ink3.opacity(onlyBars ? 0 : 0.6))
            .lineStyle(StrokeStyle(lineWidth: 1))
            .zIndex(-1)
    }

    // MARK: - Settings

    var xAxis: AppletChart.Axis { AppletChart.Axis(node.string("x_type")) }
    var yAxis: AppletChart.Axis { AppletChart.Axis(node.string("y_type")) }
    var isPie: Bool { AppletChart.isPie(node) }
    var picksY: Bool { AppletChart.picksY(node) }
    private var hasBars: Bool { node.children.contains { $0.kind == .bar } }
    var xTitle: String { node.string("x_label") ?? "x" }
    var yTitle: String { node.string("y_label") ?? "y" }
    private var focus: AppletValue? {
        hovered ?? (selection.usesDragSelection || selection == .points ? nil : picked)
    }

    /// How wide a bar on a date axis is: one of these units of time.
    private var unit: Calendar.Component {
        switch node.string("x_unit") {
        case "minute": .minute
        case "hour": .hour
        case "week": .weekOfYear
        case "month": .month
        case "year": .year
        default: .day
        }
    }

    /// The value a row measures: the number along the axis that is not its category.
    func valueText(_ point: AppletChartPoint) -> String {
        let value = picksY ? point.x : (point.sourceY ?? point.y)
        let axis = AppletChartAxisOptions(chart: node, name: point.sourceY != nil ? "y2" : (picksY ? "x" : "y"))
        if axis.format != nil { return axis.label(value) }
        guard case .number(let number) = value else { return value.label }
        return number.formatted(.number.precision(.fractionLength(0...2)))
    }

    private func stacking(_ mark: AppletNode) -> MarkStackingMethod {
        switch mark.string("stack") {
        case "normalized": .normalized
        case "centered": .center
        case "none": .unstacked
        default: .standard
        }
    }

    private func thickness(_ mark: AppletNode) -> MarkDimension {
        mark.number("width").map { .fixed(max(1, $0)) } ?? .automatic
    }

    /// A lone area is a wash under its line; stacked areas are read as fills. Everything but
    /// the picked or hovered value steps back, where a mark stands for one value.
    private func opacity(_ mark: AppletNode, _ point: AppletChartPoint, at index: Int) -> Double {
        let own = mark.number("opacity") ?? (mark.kind == .area ? (point.series == nil ? 0.3 : 0.8) : 1)
        let recedes = mark.kind == .bar || mark.kind == .point || mark.kind == .sector
        let fades = recedes && focus.map { selection.key(for: point, in: mark, at: index) != $0 } == true
        return min(max(own, 0), 1) * (fades ? 0.4 : 1)
    }

    // MARK: - Colours

    var palette: [Color] {
        let chosen = node.palette.compactMap { theme.appletColor($0) }
        return chosen.isEmpty ? AppletChartPalette.colors(dark: theme.isDark) : chosen
    }

    /// Each series with its colour: the one the script named for it, the colour of the mark
    /// that carries its name, or the next in the palette.
    private var seriesColors: [(name: String, color: Color)] {
        let palette = palette
        var named: [String: Color] = [:]
        for mark in AppletChart.plots(in: node) {
            guard let name = mark.string("label"), let color = theme.appletColor(mark.string("color")) else { continue }
            named[name] = color
        }
        return AppletChart.seriesNames(in: node).enumerated().map { index, name in
            (name, theme.appletColor(node.tints[name]) ?? named[name] ?? palette[index % palette.count])
        }
    }

    private var numericColorDomain: ClosedRange<Double>? {
        let values = AppletChart.plots(in: node).lazy.flatMap(\.points).compactMap { point in
            numericColorValue(point.color)
        }
        guard let low = values.min(), let high = values.max() else { return nil }
        let start = AppletChart.finiteSetting("color_min", in: node) ?? low
        let end = AppletChart.finiteSetting("color_max", in: node) ?? high
        return start <= end ? start...end : low...high
    }

    private func numericColorValue(_ value: AppletChartValue?) -> Double? {
        switch value {
        case .number(let number) where number.isFinite: number
        case .category(let label): Double(label).flatMap { $0.isFinite ? $0 : nil }
        default: nil
        }
    }

    private func rowColor(
        _ point: AppletChartPoint,
        in mark: AppletNode,
        domain: ClosedRange<Double>?
    ) -> Color? {
        guard let value = point.color else { return nil }
        if let number = numericColorValue(value), let domain {
            let range = domain.upperBound / 2 - domain.lowerBound / 2
            let clamped = min(max(number, domain.lowerBound), domain.upperBound)
            let fraction = range > 0 ? (clamped / 2 - domain.lowerBound / 2) / range : 0.5
            let low = theme.appletColor(mark.string("color_low") ?? node.string("color_low")) ?? theme.panel
            let high = theme.appletColor(mark.string("color_high") ?? node.string("color_high")) ?? palette[0]
            return low.mix(with: high, by: fraction)
        }
        return theme.appletColor(value.label)
    }

    func color(of point: AppletChartPoint, in mark: AppletNode) -> Color {
        if let color = rowColor(point, in: mark, domain: numericColorDomain) { return color }
        guard let name = AppletChart.series(of: point, in: mark) else {
            return theme.appletColor(mark.string("color")) ?? palette[0]
        }
        return seriesColors.first { $0.name == name }?.color ?? palette[0]
    }
}

/// The series colours a chart uses when its script names none: eight hues in a fixed order
/// chosen so that neighbours stay apart for colour-blind readers, stepped for each appearance.
enum AppletChartPalette {
    static func colors(dark: Bool) -> [Color] {
        (dark ? Self.dark : light).compactMap { AppletTheme.hex($0) }
    }

    private static let light = ["#257DE0", "#F47230", "#00B894", "#F2A600", "#EE7FAC", "#008A17", "#6A4CE2", "#EC4647"]
    private static let dark = ["#338CED", "#E76624", "#00A888", "#D28E05", "#E24D8B", "#0AAC23", "#9887EF", "#EB6263"]
}

extension View {
    @ViewBuilder
    func when<Changed: View>(_ condition: Bool, @ViewBuilder _ change: (Self) -> Changed) -> some View {
        if condition { change(self) } else { self }
    }

    @ViewBuilder
    func appletChartLegend(_ place: String?) -> some View {
        switch place {
        case "hidden": chartLegend(.hidden)
        case "top": chartLegend(position: .top, alignment: .leading)
        case "bottom": chartLegend(position: .bottom, alignment: .leading)
        case "leading": chartLegend(position: .leading)
        case "trailing": chartLegend(position: .trailing)
        default: self
        }
    }
}
