import Foundation

/// A resolved chart axis and the settings shared by scale, marks, scrolling and formatting.
nonisolated struct AppletChartAxisOptions {
    let chart: AppletNode
    let name: String

    var type: AppletChart.Axis { AppletChart.Axis(chart.string(name + "_type")) }
    var isVisible: Bool { chart.props[name + "_axis"] != .bool(false) }
    var numericScale: AppletChartNumericScale {
        AppletChartNumericScale(
            chart.string(name + "_scale"),
            exponent: chart.number(name + "_exponent"),
            slope: chart.number(name + "_slope") ?? 1
        )
    }

    var isLogarithmic: Bool { type == .number && numericScale == .logarithmic }
    var excludesZero: Bool { chart.props[name + "_zero"] == .bool(false) }
    var format: String? { chart.string(name + "_format") }
    var ticks: [AppletChartValue]? { chart.chartAxisValues[name + "_ticks"] }
    var grid: [AppletChartValue]? { chart.chartAxisValues[name + "_grid"] }
    var showsGrid: Bool {
        chart.props[name + "_grid"] != .bool(false) && (name != "y2" || chart.props["y2_grid"] == .bool(true))
    }
    var hasCustomMarks: Bool {
        ticks != nil || tickStride != nil || grid != nil || chart.props[name + "_grid"] != nil || format != nil
            || chart.props[name + "_label_orientation"] != nil || chart.props[name + "_label_collision"] != nil
    }

    var numbers: ClosedRange<Double>? {
        guard type == .number,
              case .number(let minimum) = value("min"), case .number(let maximum) = value("max"),
              minimum < maximum, numericScale.transformed(minimum...maximum) != nil else { return nil }
        return minimum...maximum
    }

    var dates: ClosedRange<Date>? {
        guard type == .date,
              case .date(let minimum) = value("min"), case .date(let maximum) = value("max"),
              minimum < maximum else { return nil }
        return minimum...maximum
    }

    var window: Double? {
        guard let length = chart.number(name + "_window"), length.isFinite, length > 0 else { return nil }
        return length
    }

    var scrollStart: AppletChartValue? { value("scroll") }

    var scrolls: Bool {
        guard let direction = chart.string("scroll"), !AppletChart.isPie(chart), chart.number("dimension") != 3 else {
            return false
        }
        return direction == name || direction == "both"
    }

    var scrollID: String? { scrolls ? chart.string(name + "_scroll_id") : nil }

    var scrollDefault: AppletValue {
        if let scrollStart { return Self.controlValue(scrollStart) }
        if let domain = numbers { return .number(domain.lowerBound) }
        if let domain = dates { return .number(domain.lowerBound.timeIntervalSince1970) }
        let points = AppletChart.plots(in: chart).flatMap(\.points).map { name == "x" ? $0.x : $0.y }
        switch type {
        case .category: return .string(points.first?.label ?? "")
        case .number: return .number(points.map(\.number).min() ?? (isLogarithmic ? 1 : 0))
        case .date: return .number(points.map(\.date).min()?.timeIntervalSince1970 ?? 0)
        }
    }

    static func controlValue(_ value: AppletChartValue) -> AppletValue {
        switch value {
        case .category(let label): .string(label)
        case .number(let number): .number(number)
        case .date(let date): .number(date.timeIntervalSince1970)
        }
    }

    static func axes(of chart: AppletNode) -> [Self] {
        guard chart.kind == .chart else { return [] }
        return [Self(chart: chart, name: "x"), Self(chart: chart, name: "y")]
    }

    var numericSnap: Double? {
        guard type != .date,
              let interval = chart.number(name + "_snap"), interval.isFinite, interval > 0 else { return nil }
        return interval
    }

    var dateSnap: DateComponents? {
        guard type == .date else { return nil }
        switch chart.string(name + "_snap") {
        case "minute": return DateComponents(second: 0)
        case "hour": return DateComponents(minute: 0, second: 0)
        case "day": return DateComponents(hour: 0, minute: 0, second: 0)
        case "week": return DateComponents(hour: 0, minute: 0, second: 0, weekday: Calendar.current.firstWeekday)
        case "month": return DateComponents(day: 1, hour: 0, minute: 0, second: 0)
        case "year": return DateComponents(month: 1, day: 1, hour: 0, minute: 0, second: 0)
        default: return nil
        }
    }

    func value(_ suffix: String) -> AppletChartValue? {
        chart.props[name + "_" + suffix].flatMap { Self.coordinate($0, on: type) }
    }

    static func coordinate(_ value: AppletValue, on axis: AppletChart.Axis) -> AppletChartValue? {
        guard value.string != nil || value.number?.isFinite == true else { return nil }
        switch axis {
        case .category: return .category(value.text)
        case .number:
            guard let number = value.number ?? Double(value.text), number.isFinite else { return nil }
            return .number(number)
        case .date:
            if let seconds = value.number { return .date(Date(timeIntervalSince1970: seconds)) }
            return value.string.flatMap(AppletChart.date).map(AppletChartValue.date)
        }
    }

    func label(_ value: AppletChartValue) -> String {
        switch value {
        case .category(let label):
            return label
        case .number(let number):
            switch format {
            case "integer": return number.formatted(.number.precision(.fractionLength(0)))
            case "decimal": return number.formatted(.number.precision(.fractionLength(2)))
            case "percent": return number.formatted(.percent.precision(.fractionLength(0...2)))
            case "scientific": return number.formatted(.number.notation(.scientific))
            case let format? where format.hasPrefix("currency:"):
                return number.formatted(.currency(code: String(format.dropFirst("currency:".count))))
            default: return number.formatted()
            }
        case .date(let date):
            switch format {
            case nil, "date": return date.formatted(date: .abbreviated, time: .omitted)
            case "time": return date.formatted(date: .omitted, time: .shortened)
            case "datetime": return date.formatted(date: .abbreviated, time: .shortened)
            case let format?:
                let formatter = DateFormatter()
                formatter.dateFormat = format
                return formatter.string(from: date)
            }
        }
    }

    static func validate(_ chart: AppletNode) throws {
        guard !AppletChart.isPie(chart) else { return }
        let is3D = chart.number("dimension") == 3
        let axes = is3D ? ["x", "y", "z"] : (chart.props["y2_type"] == nil ? ["x", "y"] : ["x", "y", "y2"])
        let visible = chart.children.filter { !$0.flag("hidden") }
        for name in axes {
            let axis = Self(chart: chart, name: name)
            if let id = axis.scrollID, id.isEmpty || id.utf8.count > 64 || id.hasPrefix("_") {
                throw AppletChart.Failure(message: "chart '\(chart.id)': \(name)_scroll_id needs a public element id")
            }
            try axis.validateScale()
            try axis.validateTickLabels()
            guard axis.numericScale != .linear else { continue }
            if is3D {
                _ = try axis.inferredNumericDomain(from: visible)
            } else {
                let markValues = name == "y2" ? [] : visible.flatMap { axis.coordinates(in: $0) }
                try axis.validateValues(markValues)
            }
        }
    }

    func validateScale() throws {
        if chart.string(name + "_scale") == "power" {
            guard let exponent = chart.number(name + "_exponent"), exponent.isFinite, exponent > 0,
                  (1 / exponent).isFinite else {
                throw failure("\(name)_exponent must be finite and positive for a power scale")
            }
        }
        if let configuredSlope = chart.props[name + "_slope"] {
            guard case .symmetricLog = numericScale, let slope = configuredSlope.number, slope.isFinite, slope > 0 else {
                throw failure("\(name)_slope must be finite and positive for a symmetric log scale")
            }
        }
        guard numericScale != .linear else { return }
        guard type == .number else {
            throw failure("\(name)_scale = '\(chart.string(name + "_scale") ?? "")' requires a number axis")
        }
    }

    func validateValues(_ coordinates: [AppletChartValue]) throws {
        var values = (ticks ?? []) + (grid ?? []) + coordinates
        for suffix in ["min", "max", "scroll"] {
            if let value = value(suffix) { values.append(value) }
        }
        guard values.allSatisfy({ numericScale.transform($0.number).isFinite }) else {
            let requirement: String
            switch numericScale {
            case .logarithmic: requirement = "positive"
            case .symmetricLog, .linear: requirement = "finite after scaling"
            case .squareRoot, .power: requirement = "nonnegative and finite after scaling"
            }
            let prefix = isLogarithmic ? "logarithmic " : ""
            throw failure("\(prefix)\(name) values must be \(requirement)")
        }
        if case .number(let low) = value("min"), case .number(let high) = value("max"),
           low >= high || numericScale.transformed(low...high) == nil {
            throw failure("\(name) domain must increase after scaling")
        }
    }

    func inferredNumericDomain(
        from marks: [AppletNode],
        includesBaseline: Bool = false
    ) throws -> ClosedRange<Double> {
        try validateScale()
        let scale = numericScale
        var coordinates = marks.flatMap { self.coordinates(in: $0) }
        try validateValues(coordinates)
        if includesBaseline, !excludesZero, !isLogarithmic { coordinates.append(.number(0)) }

        func bound(_ suffix: String) throws -> Double? {
            guard let raw = chart.props[name + "_" + suffix] else { return nil }
            guard let coordinate = Self.coordinate(raw, on: .number),
                  scale.transform(coordinate.number).isFinite else {
                throw failure("\(name)_\(suffix) must be valid on the selected scale")
            }
            return coordinate.number
        }

        let low = try bound("min")
        let high = try bound("max")
        let numbers = coordinates.map(\.number)
        var minimum = low ?? numbers.min() ?? scale.fallbackDomain.lowerBound
        var maximum = high ?? numbers.max() ?? scale.fallbackDomain.upperBound

        if minimum >= maximum {
            if low == nil {
                minimum = isLogarithmic ? maximum / 10
                    : max(scale.minimum, maximum - max(1, abs(maximum) * 0.05))
            }
            if high == nil {
                let anchor = low ?? maximum
                maximum = isLogarithmic ? anchor * 10 : anchor + max(1, abs(anchor) * 0.05)
            }
        }
        guard minimum < maximum, scale.transformed(minimum...maximum) != nil else {
            throw failure("\(name) domain must have finite increasing bounds on the selected scale")
        }
        return minimum...maximum
    }

    func coordinates(in mark: AppletNode) -> [AppletChartValue] {
        let coordinateName = name == "y2" ? "y" : name
        if mark.kind == .rule && !mark.flag("rule_data") {
            return [coordinateName, coordinateName + "_start", coordinateName + "_end"].compactMap {
                AppletChart.ruleValue(mark, $0, on: type)
            }
        }
        return mark.points.flatMap { point in
            switch coordinateName {
            case "x":
                return point.ruleAxis == "y" ? [point.xStart, point.xEnd].compactMap { $0 }
                    : [point.x, point.xStart, point.xEnd].compactMap { $0 }
            case "y":
                return point.ruleAxis == "x" ? [point.yStart, point.yEnd].compactMap { $0 }
                    : [point.y, point.yStart, point.yEnd].compactMap { $0 }
            default:
                return [point.z, point.zStart, point.zEnd].compactMap { $0 }
            }
        }
    }

    func failure(_ message: String) -> AppletChart.Failure {
        AppletChart.Failure(message: "chart '\(chart.id)': \(message)")
    }
}
