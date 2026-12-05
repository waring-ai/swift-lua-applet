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

    // MARK: - Resolving a chart

    /// Settles the chart's axis types and converts every point to them. Afterwards the chart's
    /// `x_type` and `y_type` say what the view should plot.
    static func resolve(_ chart: inout AppletNode) throws {
        let is3D = chart.number("dimension") == 3
        if is3D {
            try AppletChartCamera.validate(chart)
            guard chart.children.allSatisfy({ [.point, .rule, .rectangle, .surface].contains($0.kind) }) else {
                throw Failure(message: "chart '\(chart.id)': dimension = 3 supports ui.point, ui.rule, ui.rectangle and ui.surface")
            }
            for name in ["x", "y", "z"] {
                if let given = chart.string(name + "_type"), given != Axis.number.rawValue {
                    throw Failure(message: "chart '\(chart.id)': dimension = 3 requires numeric axes")
                }
                chart.props[name + "_type"] = .string(Axis.number.rawValue)
            }
        } else if chart.children.contains(where: { $0.kind == .surface }) {
            throw Failure(message: "chart '\(chart.id)': ui.surface requires dimension = 3")
        } else if isPie(chart) {
            guard chart.children.allSatisfy({ $0.kind == .sector }) else {
                throw Failure(message: "chart '\(chart.id)': ui.sector cannot share a chart with Cartesian marks")
            }
            for index in chart.children.indices {
                try resolveSector(&chart.children[index])
            }
            chart.props["x_type"] = .string(Axis.category.rawValue)
            chart.props["y_type"] = .string(Axis.number.rawValue)
            try AppletChartSecondaryAxis.resolve(&chart)
            return
        }
        let x = try axis("x", of: chart)
        let y = try axis("y", of: chart)
        let picksY = y == .category && x != .category
        for index in chart.children.indices {
            let mark = chart.children[index]
            if mark.flag("function_plot"), (x != .number || y != .number) {
                throw Failure(message: "ui.\(mark.kind.rawValue) '\(mark.id)': function plots require numeric axes")
            }
            if mark.kind == .rule, !mark.flag("rule_data") {
                try checkRule(mark, x: x, y: y, is3D: is3D)
            } else {
                chart.children[index].points = try mark.points.map {
                    try resolvePoint($0, of: mark, x: x, y: y, picksY: picksY, is3D: is3D)
                }
                if mark.kind == .surface, AppletChartSamples(mark: chart.children[index], surface: true) == nil {
                    throw Failure(message: "ui.surface '\(mark.id)' needs a complete grid with distinct x and z values")
                }
            }
        }
        chart.props["x_type"] = .string(x.rawValue)
        chart.props["y_type"] = .string(y.rawValue)
        try AppletChartSecondaryAxis.resolve(&chart)
    }

    private static func resolvePoint(
        _ raw: AppletChartPoint,
        of mark: AppletNode,
        x: Axis,
        y: Axis,
        picksY: Bool,
        is3D: Bool
    ) throws -> AppletChartPoint {
        var point = raw
        if raw.ruleAxis != "y" { point.x = try convert(raw.x, to: x, axis: "x", of: mark) }
        if raw.ruleAxis != "x" { point.y = try convert(raw.y, to: y, axis: "y", of: mark) }
        point.xStart = try raw.xStart.map { try convert($0, to: x, axis: "x_start", of: mark) }
        point.xEnd = try raw.xEnd.map { try convert($0, to: x, axis: "x_end", of: mark) }
        point.yStart = try raw.yStart.map { try convert($0, to: y, axis: "y_start", of: mark) }
        point.yEnd = try raw.yEnd.map { try convert($0, to: y, axis: "y_end", of: mark) }
        if is3D {
            guard let z = raw.z else {
                throw Failure(message: "ui.\(mark.kind.rawValue) '\(mark.id)': dimension = 3 requires a z column")
            }
            point.z = try convert(z, to: .number, axis: "z", of: mark)
            point.zStart = try raw.zStart.map { try convert($0, to: .number, axis: "z_start", of: mark) }
            point.zEnd = try raw.zEnd.map { try convert($0, to: .number, axis: "z_end", of: mark) }
            try check3DRanges(mark, bounds: [
                (point.xStart, point.xEnd), (point.yStart, point.yEnd), (point.zStart, point.zEnd),
            ])
        } else {
            let count = [point.xStart, point.yStart].compactMap { $0 }.count
            if count > 1, [.bar, .area, .rule].contains(mark.kind) {
                throw Failure(message: "ui.\(mark.kind.rawValue) '\(mark.id)' accepts an interval on only one axis")
            }
            if mark.kind == .rule, count == 0, point.ruleAxis == nil {
                throw Failure(message: "ui.rule '\(mark.id)' needs one position column, or a position and an interval")
            }
        }
        point.key = key(picksY ? raw.y : raw.x)
        return point
    }

    private static func resolveSector(_ mark: inout AppletNode) throws {
        for position in mark.points.indices {
            var point = mark.points[position]
            point.y = try convert(point.y, to: .number, axis: "angle", of: mark)
            guard point.y.number >= 0 else {
                throw Failure(message: "ui.sector '\(mark.id)': angle values must not be negative, but found \(point.y.label)")
            }
            let name = point.x.label
            point.x = .category(name)
            point.series = name
            point.key = .string(name)
            mark.points[position] = point
        }
        guard mark.points.reduce(0, { $0 + $1.y.number }).isFinite else {
            throw Failure(message: "ui.sector '\(mark.id)': the sum of all angles must be finite")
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
            if mark.kind == .rule, !mark.flag("rule_data") {
                for channel in [name, name + "_start", name + "_end"] {
                    if let value = mark.props[channel] { values.append(plotted(value)) }
                }
            } else {
                for point in mark.points {
                    if name == "x", point.ruleAxis != "y" {
                        values += [point.x, point.xStart, point.xEnd].compactMap { $0 }
                    } else if name == "y", point.ruleAxis != "x" {
                        values += [point.y, point.yStart, point.yEnd].compactMap { $0 }
                    }
                }
            }
        }
        if name == "y", values.isEmpty, AppletChartSecondaryAxis.isRequested(in: chart) { return .number }
        let numeric = !values.isEmpty && values.allSatisfy { if case .number = $0 { true } else { false } }
        return numeric ? .number : .category
    }

    private static func checkRule(_ rule: AppletNode, x: Axis, y: Axis, is3D: Bool) throws {
        let xValue = rule.props["x"]
        let yValue = rule.props["y"]
        if is3D {
            let bounds = try ["x", "y", "z"].map { name in
                let bounds = try ruleBounds(rule, on: name, as: .number)
                if bounds.0 == nil {
                    guard let value = rule.props[name] else {
                        throw Failure(message: "ui.rule '\(rule.id)' needs a numeric position or interval on the \(name) axis")
                    }
                    _ = try convert(plotted(value), to: .number, axis: name, of: rule)
                }
                return bounds
            }
            try check3DRanges(rule, bounds: bounds)
            return
        }
        switch (xValue, yValue) {
        case (let value?, nil):
            _ = try convert(plotted(value), to: x, axis: "x", of: rule)
            _ = try ruleBounds(rule, on: "y", as: y)
        case (nil, let value?):
            _ = try convert(plotted(value), to: y, axis: "y", of: rule)
            _ = try ruleBounds(rule, on: "x", as: x)
        default:
            throw Failure(message: "ui.rule '\(rule.id)' needs either x or y: the value to draw the line at")
        }
    }

    private static func check3DRanges(
        _ mark: AppletNode,
        bounds: [(AppletChartValue?, AppletChartValue?)]
    ) throws {
        let expected = mark.kind == .rectangle ? 2 : mark.kind == .rule ? 1 : 0
        let actual = bounds.filter { $0.0 != nil || $0.1 != nil }
        guard actual.count == expected, actual.allSatisfy({
            guard let start = $0.0, let end = $0.1 else { return false }
            return start.number < end.number
        }) else {
            throw Failure(message: "ui.\(mark.kind.rawValue) '\(mark.id)' requires \(expected) increasing axis intervals in a 3D chart")
        }
    }

    private static func ruleBounds(
        _ rule: AppletNode,
        on name: String,
        as axis: Axis
    ) throws -> (AppletChartValue?, AppletChartValue?) {
        let start = name + "_start"
        let end = name + "_end"
        switch (rule.props[start], rule.props[end]) {
        case (nil, nil): return (nil, nil)
        case (let lower?, let upper?):
            return (
                try convert(plotted(lower), to: axis, axis: start, of: rule),
                try convert(plotted(upper), to: axis, axis: end, of: rule)
            )
        default:
            throw Failure(message: "ui.rule '\(rule.id)' needs both \(start) and \(end) to draw an interval")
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
        case (.number, .number(let number)):
            if number.isFinite { return value }
            throw Failure(message: "ui.\(mark.kind.rawValue) '\(mark.id)': \(name) value must be finite")
        case (.number, .category(let text)):
            if let number = Double(text.trimmingCharacters(in: .whitespaces)), number.isFinite { return .number(number) }
            throw Failure(message: "ui.\(mark.kind.rawValue) '\(mark.id)': \(name) value \"\(text)\" is not a number")
        case (.date, .number(let seconds)):
            if seconds.isFinite { return .date(Date(timeIntervalSince1970: seconds)) }
            throw Failure(message: "ui.\(mark.kind.rawValue) '\(mark.id)': \(name) timestamp must be finite")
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

    /// One ring has its own distribution of angles. Normalize each into a full turn before
    /// drawing so repeated sectors share the same angle scale.
    static func sectorAngles(in mark: AppletNode) -> [Range<Double>] {
        let total = mark.points.reduce(0) { $0 + $1.y.number }
        guard total > 0 else { return mark.points.map { _ in 0..<0 } }
        var running = 0.0
        return mark.points.map { point in
            let start = running / total
            running += point.y.number
            return start..<(running / total)
        }
    }

    static func sectorRadii(_ point: AppletChartPoint, in mark: AppletNode) -> (inner: Double, outer: Double) {
        let outer = min(max(point.outerRadius ?? finiteSetting("outer_radius", in: mark) ?? 1, 0), 1)
        let inner = min(max(point.innerRadius ?? finiteSetting("inner_radius", in: mark) ?? 0, 0), 0.95)
        return (min(inner, outer), outer)
    }

    static func sectorGap(_ mark: AppletNode) -> Double {
        // Match Swift Charts' saturation point so the visible and interactive gaps agree.
        min(max(finiteSetting("gap", in: mark) ?? 1, 0), 16.0 / 3)
    }

    static func finiteSetting(_ name: String, in mark: AppletNode) -> Double? {
        mark.number(name).flatMap { $0.isFinite ? $0 : nil }
    }

    /// Polar gestures include the empty center and gaps so a drag can cross between rings.
    static func sectorGesture(at point: CGPoint, in size: CGSize, of chart: AppletNode) -> [String: AppletValue]? {
        let radius = min(size.width, size.height) / 2
        guard radius.isFinite, radius > 0 else { return nil }
        let dx = point.x - size.width / 2
        let dy = point.y - size.height / 2
        let distance = hypot(dx, dy)
        let degrees = distance == 0 ? 0 : atan2(dx, -dy) * 180 / .pi
        var fields: [String: AppletValue] = [
            "angle": .number(degrees < 0 ? degrees + 360 : degrees),
            "radius": .number(distance / radius),
        ]
        fields["slice"] = slice(at: point, in: size, of: chart)
        return fields
    }

    /// Slices run clockwise from twelve o'clock. Swift Charts measures each inset in points
    /// perpendicular to the radial edge, so a gap subtends more of the angle near the center.
    static func slice(at point: CGPoint, in size: CGSize, of chart: AppletNode) -> AppletValue? {
        let offset = CGVector(dx: point.x - size.width / 2, dy: point.y - size.height / 2)
        let reach = hypot(offset.dx, offset.dy)
        let radius = min(size.width, size.height) / 2
        guard radius > 0, reach <= radius else { return nil }
        var turn = reach == 0 ? 0 : atan2(offset.dx, -offset.dy) / (2 * .pi)
        if turn < 0 { turn += 1 }
        for mark in plots(in: chart).reversed() where mark.kind == .sector {
            for (point, angles) in zip(mark.points, sectorAngles(in: mark)) where angles.contains(turn) {
                let radii = sectorRadii(point, in: mark)
                guard radii.outer > radii.inner, reach >= radius * radii.inner, reach <= radius * radii.outer else {
                    continue
                }
                let distance = min(turn - angles.lowerBound, angles.upperBound - turn) * 2 * .pi
                if (angles.lowerBound == 0 && angles.upperBound == 1) || sin(min(distance, .pi / 2)) * reach >= sectorGap(mark) {
                    return point.key
                }
            }
        }
        return nil
    }
}
