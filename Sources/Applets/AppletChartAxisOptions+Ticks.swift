import Charts
import Foundation

extension AppletChartAxisOptions {
    nonisolated var tickStride: AppletChartTickStride? {
        let raw = chart.props[name + "_ticks"]
        if type == .number, let step = raw?.number, step.isFinite, step > 0 {
            return .number(step)
        }
        if type == .date, let unit = raw?.string, let component = Self.tickComponents[unit],
           let count = tickCount {
            return .calendar(component, count)
        }
        return nil
    }

    var projectedLabelRotation: Double {
        switch chart.string(name + "_label_orientation") {
        case "vertical": -90
        case "verticalReversed": 90
        default: 0
        }
    }

    var labelOrientation: AxisValueLabelOrientation {
        switch chart.string(name + "_label_orientation") {
        case "horizontal": .horizontal
        case "vertical": .vertical
        case "verticalReversed": .verticalReversed
        default: .automatic
        }
    }

    var labelCollision: AxisValueLabelCollisionResolution {
        switch chart.string(name + "_label_collision") {
        case "greedy": .greedy
        case "truncate": .truncate
        case "disabled": .disabled
        default: .automatic
        }
    }

    var nativeTickValues: AxisMarkValues { nativeTickValues() }

    func nativeTickValues(in numericDomain: ClosedRange<Double>? = nil) -> AxisMarkValues {
        switch tickStride {
        case .number(let step):
            let domain = numericTickDomain(numericDomain)
            let span = domain.map { $0.upperBound - $0.lowerBound } ?? 0
            let visible = scrolls ? min(window ?? span, span) : span
            return .stride(by: AppletChartTickStride.boundedStep(step, span: visible))
        case .calendar(let component, let count):
            let span = dateTickDomain.map { $0.upperBound.timeIntervalSince($0.lowerBound) } ?? 0
            let visible = scrolls ? min(window ?? span, span) : span
            let stride = AppletChartTickStride.boundedCount(count, component: component, span: visible)
            return .stride(by: component, count: stride)
        case nil:
            return .automatic
        }
    }

    func resolvedTicks(in numericDomain: ClosedRange<Double>? = nil) -> [AppletChartValue]? {
        if let ticks { return ticks }
        switch tickStride {
        case .number(let step):
            return numericTickDomain(numericDomain).map { AppletChartTickStride.numbers(in: $0, step: step) } ?? []
        case .calendar(let component, let count):
            guard let domain = dateTickDomain else { return [] }
            return AppletChartTickStride.dates(in: domain, component: component, count: count)
        case nil:
            return nil
        }
    }

    nonisolated func validateTickLabels() throws {
        if chart.props[name + "_ticks"] != nil, tickStride == nil {
            switch type {
            case .number: throw failure("\(name)_ticks stride must be finite and positive on a number axis")
            case .date: throw failure("\(name)_ticks must name a calendar unit with a valid tick count on a date axis")
            case .category: throw failure("\(name)_ticks must be a list on a category axis")
            }
        }
        if chart.props[name + "_tick_count"] != nil {
            guard case .calendar = tickStride else {
                throw failure("\(name)_tick_count must be a positive integer for a calendar tick stride")
            }
        }
        try validateMode("label_orientation", ["automatic", "horizontal", "vertical", "verticalReversed"])
        try validateMode("label_collision", ["automatic", "greedy", "truncate", "disabled"])
    }

    private nonisolated func validateMode(_ suffix: String, _ modes: [String]) throws {
        guard let raw = chart.props[name + "_" + suffix] else { return }
        guard let mode = raw.string, modes.contains(mode) else {
            throw failure("\(name)_\(suffix) must be one of \(modes.joined(separator: ", "))")
        }
    }

    private nonisolated var tickCount: Int? {
        guard let raw = chart.props[name + "_tick_count"] else { return 1 }
        guard let number = raw.number, let count = Int(exactly: number), (1...10_000).contains(count) else { return nil }
        return count
    }

    private func numericTickDomain(_ domain: ClosedRange<Double>?) -> ClosedRange<Double>? {
        if let domain { return domain }
        let marks = chart.children.filter { !$0.flag("hidden") }
        return try? inferredNumericDomain(from: marks, includesBaseline: true)
    }

    private var dateTickDomain: ClosedRange<Date>? {
        let coordinates = chart.children.filter { !$0.flag("hidden") }.flatMap { self.coordinates(in: $0) }.map(\.date)
        let low = value("min")?.date ?? coordinates.min()
        let high = value("max")?.date ?? coordinates.max()
        guard let low, let high, low <= high else { return nil }
        return low...high
    }

    private nonisolated static let tickComponents: [String: Calendar.Component] = [
        "second": .second, "minute": .minute, "hour": .hour, "day": .day,
        "week": .weekOfYear, "month": .month, "quarter": .quarter, "year": .year,
    ]
}
