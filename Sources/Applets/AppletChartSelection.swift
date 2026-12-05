import Foundation
import LuaSandbox

/// The script-facing value of a chart selection.
nonisolated enum AppletChartSelection {
    case none, axis, point, range, brush, points

    nonisolated struct Input {
        let selection: AppletChartSelection
        let x: AppletChart.Axis
        let y: AppletChart.Axis
        let rangeAxis: AppletChart.Axis
        private let chart: AppletNode

        init?(_ chart: AppletNode) {
            let selection = AppletChartSelection(chart)
            guard selection != .none, selection != .axis else { return nil }
            self.selection = selection
            self.chart = chart
            x = AppletChart.Axis(chart.string("x_type"))
            y = AppletChart.Axis(chart.string("y_type"))
            rangeAxis = chart.string("selection_axis") == "y" ? y : x
        }

        func value(_ table: LuaTable) -> AppletValue? {
            switch selection {
            case .range:
                guard let interval = bounds(table, lower: "lower", upper: "upper", axis: rangeAxis) else { return nil }
                return .chartRange(lower: interval.lowerBound, upper: interval.upperBound)
            case .brush:
                if chart.number("dimension") == 3 { return points(table) }
                guard let horizontal = bounds(table, lower: "x_lower", upper: "x_upper", axis: x),
                      let vertical = bounds(table, lower: "y_lower", upper: "y_upper", axis: y) else { return nil }
                return AppletChartSelection.brush(x: horizontal, y: vertical, in: chart)
            case .point:
                return point(table)
            case .points:
                return points(table)
            case .none, .axis:
                return nil
            }
        }

        private func points(_ table: LuaTable) -> AppletValue? {
            var keys: [AppletValue] = []
            var seen = Set<AppletValue>()
            guard table.fields.isEmpty else { return nil }
            for raw in table.array {
                guard let key = raw.tableValue.flatMap(point) ?? AppletValue(lua: raw), key != .null else {
                    return nil
                }
                if seen.insert(key).inserted { keys.append(key) }
            }
            return .chartPoints(keys)
        }

        private func point(_ table: LuaTable) -> AppletValue? {
            guard let mark = table.fields["mark"]?.stringValue, !mark.isEmpty,
                  let rowValue = table.fields["row"]?.doubleValue, let row = Int(exactly: rowValue), row > 0,
                  let x = coordinate(table.fields["x"], axis: x),
                  let y = coordinate(table.fields["y"], axis: y) else { return nil }
            let is3D = chart.number("dimension") == 3
            let z = is3D ? coordinate(table.fields["z"], axis: .number) : nil
            guard !is3D || z != nil else { return nil }
            return .chartPoint(mark: mark, row: row - 1, x: x, y: y, z: z)
        }

        private func bounds(
            _ table: LuaTable,
            lower: String,
            upper: String,
            axis: AppletChart.Axis
        ) -> ClosedRange<Double>? {
            guard let first = coordinate(table.fields[lower], axis: axis),
                  let last = coordinate(table.fields[upper], axis: axis) else { return nil }
            return AppletChartSelection.interval(from: first, to: last)
        }

        private func coordinate(_ value: LuaValue?, axis: AppletChart.Axis) -> AppletChartValue? {
            value.flatMap(AppletValue.init(lua:)).flatMap {
                AppletChartAxisOptions.coordinate($0, on: axis)
            }
        }
    }

    init(_ chart: AppletNode) {
        let isCartesian = !AppletChart.isPie(chart)
        switch chart.string("selection") {
        case "point" where isCartesian: self = .point
        case "range" where isCartesian && chart.number("dimension") != 3: self = .range
        case "brush" where isCartesian: self = .brush
        case "points" where isCartesian: self = .points
        default:
            if chart.flag("selectable") {
                self = chart.number("dimension") == 3 ? .point : .axis
            } else {
                self = .none
            }
        }
    }

    static func validate(_ chart: AppletNode) throws {
        let mode = chart.string("selection")
        let hasPlotGestures = !chart.handlers.isDisjoint(with: [
            "plot_tap", "plot_drag", "plot_drag_changed", "plot_hover", "plot_zoom", "plot_zoom_changed",
        ])
        if chart.number("dimension") == 3, mode == "range" || hasPlotGestures {
            throw AppletChart.Failure(
                message: "chart '\(chart.id)': range selection and plot gestures require a 2D chart"
            )
        }
        if AppletChart.isPie(chart), mode == "brush" || mode == "points" {
            throw AppletChart.Failure(
                message: "chart '\(chart.id)': brush and points require a Cartesian chart"
            )
        }
        let x = AppletChart.Axis(chart.string("x_type"))
        let y = AppletChart.Axis(chart.string("y_type"))
        if mode == "brush", x == .category || y == .category {
            throw AppletChart.Failure(message: "chart '\(chart.id)': brush requires numeric or date x and y axes")
        }
    }

    var isEnabled: Bool { self != .none }
    var usesPointPicking: Bool { self == .point || self == .points }
    var usesDragSelection: Bool { self == .range || self == .brush }

    func key(
        for point: AppletChartPoint,
        in mark: AppletNode,
        at index: Int,
        includesZ: Bool = false
    ) -> AppletValue {
        guard usesPointPicking || self == .brush else { return point.key }
        // Lua represents dates as Unix seconds. Canonicalizing here keeps the key equal
        // when converting back to Date rounds a fraction at the reference-date boundary.
        return point.rowKey ?? .chartPoint(
            mark: mark.id,
            row: index,
            x: stable(point.x),
            y: stable(point.sourceY ?? point.y),
            z: includesZ ? point.z : nil
        )
    }

    private func stable(_ value: AppletChartValue) -> AppletChartValue {
        guard case .date(let date) = value else { return value }
        return .date(Date(timeIntervalSince1970: date.timeIntervalSince1970))
    }

    static func interval(from first: AppletChartValue, to last: AppletChartValue) -> ClosedRange<Double>? {
        guard let lower = scalar(first), let upper = scalar(last), lower != upper else { return nil }
        return min(lower, upper)...max(lower, upper)
    }

    static func range(from first: AppletChartValue, to last: AppletChartValue) -> AppletValue? {
        interval(from: first, to: last).map { .chartRange(lower: $0.lowerBound, upper: $0.upperBound) }
    }

    static func brush(x: ClosedRange<Double>, y: ClosedRange<Double>, in chart: AppletNode) -> AppletValue {
        var seen = Set<AppletValue>()
        var keys: [AppletValue] = []
        for mark in AppletChart.plots(in: chart) {
            for (index, point) in mark.points.enumerated() {
                guard intersects(x, start: point.xStart ?? point.x, end: point.xEnd ?? point.x),
                      intersects(y, start: point.yStart ?? point.y, end: point.yEnd ?? point.y) else { continue }
                let key = Self.brush.key(for: point, in: mark, at: index)
                if seen.insert(key).inserted { keys.append(key) }
            }
        }
        return .chartBrush(x: x, y: y, points: keys)
    }

    private static func intersects(
        _ bounds: ClosedRange<Double>,
        start: AppletChartValue,
        end: AppletChartValue
    ) -> Bool {
        guard let first = scalar(start), let last = scalar(end) else { return false }
        return bounds.overlaps(min(first, last)...max(first, last))
    }

    private static func scalar(_ value: AppletChartValue) -> Double? {
        let number: Double
        switch value {
        case .number(let value): number = value
        case .date(let date): number = date.timeIntervalSince1970
        case .category: return nil
        }
        return number.isFinite ? number : nil
    }

    static func rows(at key: AppletValue, in chart: AppletNode) -> [(mark: AppletNode, point: AppletChartPoint)] {
        let selection = Self(chart)
        guard selection.usesPointPicking else { return AppletChart.rows(at: key, in: chart) }
        for mark in AppletChart.plots(in: chart) {
            if let row = mark.points.enumerated().first(where: {
                selection.key(for: $0.element, in: mark, at: $0.offset, includesZ: chart.number("dimension") == 3) == key
            }) {
                return [(mark, row.element)]
            }
        }
        return []
    }

    static func rows(
        at keys: Set<AppletValue>,
        in chart: AppletNode,
        selection: AppletChartSelection
    ) -> [(mark: AppletNode, point: AppletChartPoint)] {
        AppletChart.plots(in: chart).flatMap { mark in
            mark.points.enumerated().compactMap { index, point in
                let key = selection.key(for: point, in: mark, at: index, includesZ: chart.number("dimension") == 3)
                return keys.contains(key) ? (mark, point) : nil
            }
        }
    }
}
