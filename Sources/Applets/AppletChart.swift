import CoreGraphics
import Foundation

/// The rules that turn the rows a script plotted into a chart: what type each axis has, how
/// dates are read, and which row a click lands on. No view code, so it runs on the applet's
/// own thread and a bad chart fails the render with a message the agent can act on.
nonisolated enum AppletChart {
    enum Axis: String, Sendable {
        case category, number, date

        init(_ name: String?) {
            self = name.flatMap(Axis.init(rawValue:)) ?? .category
        }
    }

    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    static let maxSeries = 24

    // MARK: - Resolving a chart

    /// Settles the chart's axis types and converts every point to them. Afterwards the chart's
    /// `x_type` and `y_type` say what the view should plot.
    static func resolve(_ chart: inout AppletNode) throws {
        if chart.children.contains(where: { $0.kind == .sector }) {
            guard chart.children.count == 1 else {
                throw Failure(message: "chart '\(chart.id)': ui.sector must be the only mark in its chart")
            }
            try resolveSector(&chart.children[0])
            chart.props["x_type"] = .string(Axis.category.rawValue)
            chart.props["y_type"] = .string(Axis.number.rawValue)
            return
        }
        let x = try axis("x", of: chart)
        let y = try axis("y", of: chart)
        let picksY = y == .category && x != .category
        for index in chart.children.indices {
            var mark = chart.children[index]
            if mark.kind == .rule {
                try checkRule(mark, x: x, y: y)
                continue
            }
            for position in mark.points.indices {
                let raw = mark.points[position]
                mark.points[position] = AppletChartPoint(
                    x: try convert(raw.x, to: x, axis: "x", of: mark),
                    y: try convert(raw.y, to: y, axis: "y", of: mark),
                    series: raw.series,
                    key: key(picksY ? raw.y : raw.x)
                )
            }
            chart.children[index] = mark
        }
        chart.props["x_type"] = .string(x.rawValue)
        chart.props["y_type"] = .string(y.rawValue)
        let names = seriesNames(in: chart)
        guard names.count <= maxSeries else {
            throw Failure(message: "chart '\(chart.id)' has \(names.count) series; a chart can tell at most \(maxSeries) apart, so group the rest in SQL")
        }
    }

    private static func resolveSector(_ mark: inout AppletNode) throws {
        for position in mark.points.indices {
            let raw = mark.points[position]
            let angle = try convert(raw.y, to: .number, axis: "angle", of: mark)
            guard angle.number >= 0 else {
                throw Failure(message: "ui.sector '\(mark.id)': angle values must not be negative, but found \(angle.label)")
            }
            let name = raw.x.label
            mark.points[position] = AppletChartPoint(x: .category(name), y: angle, series: name, key: .string(name))
        }
        guard Set(mark.points.compactMap(\.series)).count <= maxSeries else {
            throw Failure(message: "ui.sector '\(mark.id)' has more than \(maxSeries) slices; group the small ones in SQL")
        }
    }

    private static func axis(_ name: String, of chart: AppletNode) throws -> Axis {
        if let given = chart.props[name + "_type"] {
            guard let axis = given.string.flatMap(Axis.init(rawValue:)) else {
                throw Failure(message: "chart '\(chart.id)': \(name)_type must be \"category\", \"number\" or \"date\"")
            }
            return axis
        }
        var values: [AppletChartValue] = []
        for mark in chart.children {
            if mark.kind == .rule {
                if let value = mark.props[name] { values.append(plotted(value)) }
            } else {
                values += mark.points.map { name == "x" ? $0.x : $0.y }
            }
        }
        let numeric = !values.isEmpty && values.allSatisfy { if case .number = $0 { true } else { false } }
        return numeric ? .number : .category
    }

    private static func checkRule(_ rule: AppletNode, x: Axis, y: Axis) throws {
        switch (rule.props["x"], rule.props["y"]) {
        case (let value?, nil): _ = try convert(plotted(value), to: x, axis: "x", of: rule)
        case (nil, let value?): _ = try convert(plotted(value), to: y, axis: "y", of: rule)
        default: throw Failure(message: "ui.rule '\(rule.id)' needs either x or y: the value to draw the line at")
        }
    }

    /// Where a rule sits on its axis, or nil when it does not belong on this one.
    static func ruleValue(_ rule: AppletNode, _ name: String, on axis: Axis) -> AppletChartValue? {
        guard let value = rule.props[name] else { return nil }
        return try? convert(plotted(value), to: axis, axis: name, of: rule)
    }

    private static func convert(_ value: AppletChartValue, to axis: Axis, axis name: String, of mark: AppletNode) throws -> AppletChartValue {
        switch (axis, value) {
        case (.category, _): return .category(value.label)
        case (.number, .number): return value
        case (.number, .category(let text)):
            if let number = Double(text.trimmingCharacters(in: .whitespaces)), number.isFinite { return .number(number) }
            throw Failure(message: "ui.\(mark.kind.rawValue) '\(mark.id)': \(name) value \"\(text)\" is not a number")
        case (.date, .number(let seconds)): return .date(Date(timeIntervalSince1970: seconds))
        case (.date, .category(let text)):
            if let date = date(text) { return .date(date) }
            throw Failure(message: "ui.\(mark.kind.rawValue) '\(mark.id)': \(name) value \"\(text)\" is not a date; use YYYY-MM-DD, YYYY-MM-DD HH:MM:SS or Unix seconds")
        case (_, .date): return value
        }
    }

    private static func plotted(_ value: AppletValue) -> AppletChartValue {
        if case .number(let number) = value { return .number(number) }
        return .category(value.text)
    }

    private static func key(_ value: AppletChartValue) -> AppletValue {
        if case .number(let number) = value { return .number(number) }
        return .string(value.label)
    }

    /// Reads the dates SQLite writes: `2026-03`, `2026-03-09`, `2026-03-09 14:30[:05]`, with `T`
    /// for the space and an optional `Z` or `+hh:mm`. Text without a zone is local time, so a
    /// day stays the day the data names.
    static func date(_ text: String) -> Date? {
        let pattern = #/(\d{4})(?:-(\d{1,2})(?:-(\d{1,2})(?:[T ](\d{1,2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?)?)?)?\s*(Z|[+-]\d{2}:?\d{2})?/#
        guard let match = text.trimmingCharacters(in: .whitespaces).wholeMatch(of: pattern) else { return nil }
        var parts = DateComponents()
        parts.year = Int(match.1)
        parts.month = match.2.flatMap { Int($0) } ?? 1
        parts.day = match.3.flatMap { Int($0) } ?? 1
        parts.hour = match.4.flatMap { Int($0) } ?? 0
        parts.minute = match.5.flatMap { Int($0) } ?? 0
        parts.second = match.6.flatMap { Int($0) } ?? 0
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = match.7.flatMap(zone) ?? .current
        guard parts.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: parts)
    }

    private static func zone(_ text: Substring) -> TimeZone? {
        guard text != "Z" else { return TimeZone(secondsFromGMT: 0) }
        let digits = text.dropFirst().filter(\.isNumber)
        guard digits.count == 4, let hours = Int(digits.prefix(2)), let minutes = Int(digits.suffix(2)) else { return nil }
        return TimeZone(secondsFromGMT: (text.hasPrefix("-") ? -1 : 1) * (hours * 3600 + minutes * 60))
    }

    // MARK: - Reading a resolved chart

    static func isPie(_ chart: AppletNode) -> Bool {
        chart.children.contains { $0.kind == .sector }
    }

    /// Whether picking works along the y axis: a chart of horizontal bars keeps its
    /// categories there.
    static func picksY(_ chart: AppletNode) -> Bool {
        Axis(chart.string("y_type")) == .category && Axis(chart.string("x_type")) != .category
    }

    /// The marks that draw rows, leaving out rules and anything hidden.
    static func plots(in chart: AppletNode) -> [AppletNode] {
        chart.children.filter { $0.kind != .rule && !$0.flag("hidden") }
    }

    /// The series a mark's row belongs to: its series column, or the mark's own name.
    static func series(of point: AppletChartPoint, in mark: AppletNode) -> String? {
        point.series ?? mark.string("label")
    }

    /// Every series in the chart, in the order the data first names them. Colours follow this
    /// order, so a series keeps its colour while the rows around it change.
    static func seriesNames(in chart: AppletNode) -> [String] {
        var seen = Set<String>()
        var names: [String] = []
        for mark in plots(in: chart) {
            for point in mark.points {
                guard let name = series(of: point, in: mark), seen.insert(name).inserted else { continue }
                names.append(name)
            }
        }
        return names
    }

    /// Everything that can be picked in the chart, in the order drawn.
    static func keys(in chart: AppletNode) -> [AppletValue] {
        var seen = Set<AppletValue>()
        return plots(in: chart).flatMap(\.points).map(\.key).filter { seen.insert($0).inserted }
    }

    /// The rows drawn at `key`, each with the mark that draws it.
    static func rows(at key: AppletValue, in chart: AppletNode) -> [(mark: AppletNode, point: AppletChartPoint)] {
        plots(in: chart).flatMap { mark in mark.points.filter { $0.key == key }.map { (mark, $0) } }
    }

    /// What a pointer at `value` on the picking axis lands on: the same category, or the
    /// nearest number or date that has a row.
    static func key(nearest value: AppletChartValue, in chart: AppletNode) -> AppletValue? {
        let vertical = picksY(chart)
        var best: (distance: Double, key: AppletValue)?
        for point in plots(in: chart).flatMap(\.points) {
            guard let distance = distance(vertical ? point.y : point.x, value), distance < best?.distance ?? .infinity else { continue }
            best = (distance, point.key)
        }
        return best?.key
    }

    private static func distance(_ one: AppletChartValue, _ other: AppletChartValue) -> Double? {
        switch (one, other) {
        case (.category(let one), .category(let other)): one == other ? 0 : nil
        case (.number(let one), .number(let other)): abs(one - other)
        case (.date(let one), .date(let other)): abs(one.timeIntervalSince(other))
        default: nil
        }
    }

    /// The slice under a point in a pie drawn in `size`. Slices run clockwise from twelve
    /// o'clock in the order of their rows, as Swift Charts draws them.
    static func slice(at point: CGPoint, in size: CGSize, of chart: AppletNode) -> AppletValue? {
        guard let mark = plots(in: chart).first(where: { $0.kind == .sector }) else { return nil }
        let offset = CGVector(dx: point.x - size.width / 2, dy: point.y - size.height / 2)
        let reach = hypot(offset.dx, offset.dy)
        let total = mark.points.reduce(0) { $0 + $1.y.number }
        guard reach > 0, reach <= min(size.width, size.height) / 2, total > 0 else { return nil }
        var turn = atan2(offset.dx, -offset.dy) / (2 * .pi)
        if turn < 0 { turn += 1 }
        var running = 0.0
        for point in mark.points {
            running += point.y.number
            if turn * total < running { return point.key }
        }
        return mark.points.last?.key
    }
}
