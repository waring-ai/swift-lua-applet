import Charts
import SwiftUI

/// A chart an applet described, drawn with Swift Charts. It reads the picked value only when
/// the script made the chart selectable, so other charts do not redraw while someone types.
struct AppletChartView: View {
    let node: AppletNode
    let session: AppletSession

    var body: some View {
        Group {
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
        .frame(height: node.number("height") == nil ? 220 : nil)
    }

    private var picked: AppletValue? {
        guard node.flag("selectable"), let value = session.values[node.id], value != .null else { return nil }
        return value
    }

    private func plot<X: Plottable, Y: Plottable>(
        _ x: KeyPath<AppletChartValue, X>,
        _ y: KeyPath<AppletChartValue, Y>
    ) -> AppletChartPlot<X, Y> {
        let picked = picked
        return AppletChartPlot(node: node, picked: picked, x: x, y: y) { key in
            guard node.flag("selectable") else { return }
            // Picking the same thing again lets go of it.
            session.setValue(picked == key ? .null : key, for: node)
        }
    }
}

/// The chart itself, for one pair of axis types. Swift Charts needs those at compile time,
/// while a script only settles them when it renders.
private struct AppletChartPlot<X: Plottable, Y: Plottable>: View {
    let node: AppletNode
    let picked: AppletValue?
    let x: KeyPath<AppletChartValue, X>
    let y: KeyPath<AppletChartValue, Y>
    let pick: (AppletValue) -> Void
    @Environment(\.appletTheme) private var theme
    @State private var hovered: AppletValue?

    var body: some View {
        let colors = seriesColors
        Chart {
            ForEach(AppletChart.plots(in: node)) { mark in
                ForEach(Array(mark.points.enumerated()), id: \.offset) { _, point in
                    styled(shape(mark, point), mark, point)
                }
            }
            ForEach(node.children.filter { $0.kind == .rule && !$0.flag("hidden") }) { rule in
                self.rule(rule)
            }
            if !isPie, let focus, let anchor = AppletChart.rows(at: focus, in: node).first?.point {
                pointer(at: anchor, key: focus)
            }
        }
        .when(!colors.isEmpty) { $0.chartForegroundStyleScale(domain: colors.map(\.name), range: colors.map(\.color)) }
        .chartXAxis(node.props["x_axis"] == .bool(false) ? .hidden : .automatic)
        .chartYAxis(node.props["y_axis"] == .bool(false) ? .hidden : .automatic)
        .when(node.string("x_label") != nil) { $0.chartXAxisLabel(node.string("x_label") ?? "") }
        .when(node.string("y_label") != nil) { $0.chartYAxisLabel(node.string("y_label") ?? "") }
        .when(domain("x") != nil) { $0.chartXScale(domain: domain("x") ?? 0...1) }
        .when(domain("y") != nil) { $0.chartYScale(domain: domain("y") ?? 0...1) }
        .when(domain("y") == nil && yAxis == .number && node.props["y_zero"] == .bool(false)) {
            $0.chartYScale(domain: .automatic(includesZero: false))
        }
        .appletChartLegend(node.string("legend"))
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location): hovered = key(at: location, proxy: proxy, geometry: geometry)
                        case .ended: hovered = nil
                        }
                    }
                    .onTapGesture { location in
                        if let key = key(at: location, proxy: proxy, geometry: geometry) { pick(key) }
                    }
                if let hovered {
                    placedTooltip(hovered, proxy: proxy, geometry: geometry)
                }
            }
        }
        .accessibilityLabel(node.string("label") ?? node.string("y_label") ?? "Chart")
    }

    // MARK: - Marks

    @ChartContentBuilder
    private func shape(_ mark: AppletNode, _ point: AppletChartPoint) -> some ChartContent {
        let px = PlottableValue.value(xTitle, point.x[keyPath: x])
        let py = PlottableValue.value(yTitle, point.y[keyPath: y])
        // Without a series of its own, every line in a chart would join into one.
        let strand = PlottableValue.value("Mark", mark.id + "/" + (point.series ?? ""))
        switch mark.kind {
        case .bar:
            if xAxis == .date {
                labelled(BarMark(x: .value(xTitle, point.x.date, unit: unit), y: py, stacking: stacking(mark)), mark, point)
                    .cornerRadius(mark.number("corner_radius") ?? 2)
            } else if picksY {
                labelled(BarMark(x: px, y: py, height: thickness(mark), stacking: stacking(mark)), mark, point)
                    .cornerRadius(mark.number("corner_radius") ?? 2)
            } else {
                labelled(BarMark(x: px, y: py, width: thickness(mark), stacking: stacking(mark)), mark, point)
                    .cornerRadius(mark.number("corner_radius") ?? 2)
            }
        case .line:
            LineMark(x: px, y: py, series: strand)
                .interpolationMethod(curve(mark))
                .lineStyle(stroke(mark, width: 2))
            if mark.flag("symbol") || mark.flag("labels") {
                labelled(PointMark(x: px, y: py), mark, point)
                    .symbolSize(mark.flag("symbol") ? mark.number("size") ?? 36 : 0)
            }
        case .area:
            AreaMark(x: px, y: py, series: strand, stacking: stacking(mark))
                .interpolationMethod(curve(mark))
        case .sector:
            labelled(
                SectorMark(
                    angle: .value(yTitle, point.y.number),
                    innerRadius: .ratio(min(max(mark.number("inner_radius") ?? 0, 0), 0.95)),
                    angularInset: mark.number("gap") ?? 1
                ),
                mark, point
            )
            .cornerRadius(mark.number("corner_radius") ?? 2)
        default:
            // Points, and nothing else: rules are drawn apart from the rows.
            labelled(PointMark(x: px, y: py), mark, point)
                .symbolSize(mark.number("size") ?? 50)
        }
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
    private func styled(_ content: some ChartContent, _ mark: AppletNode, _ point: AppletChartPoint) -> some ChartContent {
        let shown = content.opacity(opacity(mark, point))
        if let series = AppletChart.series(of: point, in: mark) {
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
    private func rule(_ rule: AppletNode) -> some ChartContent {
        if let value = AppletChart.ruleValue(rule, "x", on: xAxis) {
            ruled(RuleMark(x: .value(xTitle, value[keyPath: x])), rule)
        } else if let value = AppletChart.ruleValue(rule, "y", on: yAxis) {
            ruled(RuleMark(y: .value(yTitle, value[keyPath: y])), rule)
        }
    }

    private func ruled(_ mark: RuleMark, _ rule: AppletNode) -> some ChartContent {
        mark
            .foregroundStyle(theme.appletColor(rule.string("color")) ?? theme.ink3)
            .lineStyle(stroke(rule, width: 1))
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

    // MARK: - Reading the pointer

    private func key(at location: CGPoint, proxy: ChartProxy, geometry: GeometryProxy) -> AppletValue? {
        guard let anchor = proxy.plotFrame else { return nil }
        let frame = geometry[anchor]
        guard frame.contains(location) else { return nil }
        let local = CGPoint(x: location.x - frame.minX, y: location.y - frame.minY)
        if isPie { return AppletChart.slice(at: local, in: frame.size, of: node) }
        let value: AppletChartValue? = switch (picksY ? yAxis : xAxis, picksY) {
        case (.category, false): proxy.value(atX: local.x, as: String.self).map(AppletChartValue.category)
        case (.category, true): proxy.value(atY: local.y, as: String.self).map(AppletChartValue.category)
        case (.number, false): proxy.value(atX: local.x, as: Double.self).map(AppletChartValue.number)
        case (.number, true): proxy.value(atY: local.y, as: Double.self).map(AppletChartValue.number)
        case (.date, false): proxy.value(atX: local.x, as: Date.self).map(AppletChartValue.date)
        case (.date, true): proxy.value(atY: local.y, as: Date.self).map(AppletChartValue.date)
        }
        return value.flatMap { AppletChart.key(nearest: $0, in: node) }
    }

    /// The values under the pointer, beside what they belong to: right of it, or left when
    /// that would run out of room. A pie keeps them in its corner.
    private func placedTooltip(_ key: AppletValue, proxy: ChartProxy, geometry: GeometryProxy) -> some View {
        let frame = proxy.plotFrame.map { geometry[$0] } ?? .zero
        let anchor = isPie ? nil : AppletChart.rows(at: key, in: node).first?.point
        var span: ClosedRange<CGFloat> = 0...0
        var top = frame.minY + 6
        if let anchor, picksY {
            // Horizontal bars: at the far end of the row, clear of the names on the left.
            let value = anchor.y[keyPath: y]
            top = frame.minY + (proxy.positionRange(forY: value)?.lowerBound ?? proxy.position(forY: value) ?? 0)
            span = frame.width...frame.width
        } else if let anchor {
            let value = anchor.x[keyPath: x]
            span = proxy.positionRange(forX: value) ?? proxy.position(forX: value).map { $0...$0 } ?? span
        }
        let flips = frame.minX + span.upperBound > geometry.size.width * 0.55
        // It takes no room of its own: laid out over the chart it would come between the pointer
        // and the hover area, which would then see the pointer leave.
        return tooltip(key)
            .frame(width: 0, height: 0, alignment: flips ? .topTrailing : .topLeading)
            .offset(
                x: frame.minX + (flips ? span.lowerBound - 8 : span.upperBound + 8),
                y: max(0, min(top, geometry.size.height - 40))
            )
            .allowsHitTesting(false)
    }

    private func tooltip(_ key: AppletValue) -> some View {
        // An area and the line along its edge plot the same value: say it once.
        var seen = Set<String>()
        let rows = AppletChart.rows(at: key, in: node).filter { row in
            seen.insert((AppletChart.series(of: row.point, in: row.mark) ?? "") + "\u{1F}" + valueText(row.point)).inserted
        }
        return VStack(alignment: .leading, spacing: 3) {
            Text(key.text).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(theme.ink)
            ForEach(Array(rows.prefix(10).enumerated()), id: \.offset) { _, row in
                HStack(spacing: 5) {
                    Circle().fill(color(of: row.point, in: row.mark)).frame(width: 6, height: 6)
                    if !isPie, let name = AppletChart.series(of: row.point, in: row.mark) {
                        Text(name).foregroundStyle(theme.ink2)
                    }
                    Spacer(minLength: 6)
                    Text(valueText(row.point)).foregroundStyle(theme.ink).monospacedDigit()
                }
            }
            if rows.count > 10 {
                Text("and \(rows.count - 10) more").foregroundStyle(theme.ink3)
            }
        }
        .font(.system(size: 10.5))
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(theme.line, lineWidth: 0.5))
        .fixedSize()
    }

    // MARK: - Settings

    private var xAxis: AppletChart.Axis { AppletChart.Axis(node.string("x_type")) }
    private var yAxis: AppletChart.Axis { AppletChart.Axis(node.string("y_type")) }
    private var isPie: Bool { AppletChart.isPie(node) }
    private var picksY: Bool { AppletChart.picksY(node) }
    private var hasBars: Bool { node.children.contains { $0.kind == .bar } }
    private var xTitle: String { node.string("x_label") ?? "x" }
    private var yTitle: String { node.string("y_label") ?? "y" }
    private var focus: AppletValue? { hovered ?? picked }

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
    private func valueText(_ point: AppletChartPoint) -> String {
        let value = picksY ? point.x : point.y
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

    private func curve(_ mark: AppletNode) -> InterpolationMethod {
        switch mark.string("curve") {
        case "smooth": .catmullRom
        case "monotone": .monotone
        case "step": .stepCenter
        case "step_start": .stepStart
        case "step_end": .stepEnd
        default: .linear
        }
    }

    private func stroke(_ mark: AppletNode, width: CGFloat) -> StrokeStyle {
        StrokeStyle(
            lineWidth: mark.number("width").map { min(max($0, 0.5), 12) } ?? width,
            lineCap: .round,
            lineJoin: .round,
            dash: mark.flag("dash") ? [5, 4] : []
        )
    }

    /// A lone area is a wash under its line; stacked areas are read as fills. Everything but
    /// the picked or hovered value steps back, where a mark stands for one value.
    private func opacity(_ mark: AppletNode, _ point: AppletChartPoint) -> Double {
        let own = mark.number("opacity") ?? (mark.kind == .area ? (point.series == nil ? 0.3 : 0.8) : 1)
        let recedes = mark.kind == .bar || mark.kind == .point || mark.kind == .sector
        return min(max(own, 0), 1) * (recedes && focus != nil && point.key != focus ? 0.4 : 1)
    }

    // MARK: - Colours

    private var palette: [Color] {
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

    private func color(of point: AppletChartPoint, in mark: AppletNode) -> Color {
        guard let name = AppletChart.series(of: point, in: mark) else {
            return theme.appletColor(mark.string("color")) ?? palette[0]
        }
        return seriesColors.first { $0.name == name }?.color ?? palette[0]
    }

    private func domain(_ axis: String) -> ClosedRange<Double>? {
        guard (axis == "x" ? xAxis : yAxis) == .number, !isPie,
              let low = node.number(axis + "_min"), let high = node.number(axis + "_max"), high > low else { return nil }
        return low...high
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

private extension View {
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
