import Foundation

/// Generates recurring source coordinates with the same bound as explicit Lua tick lists.
nonisolated enum AppletChartTickStride {
    case number(Double)
    case calendar(Calendar.Component, Int)

    private static let maximumTicks = 200

    static func boundedStep(_ step: Double, span: Double) -> Double {
        let minimumStep = min(span, .greatestFiniteMagnitude) / Double(maximumTicks - 1)
        guard minimumStep > step else { return step }
        let multiplier = (minimumStep / step).rounded(.up)
        return multiplier.isFinite ? step * multiplier : minimumStep
    }

    static func boundedCount(_ count: Int, component: Calendar.Component, span: Double) -> Int {
        let seconds: Double
        switch component {
        case .second: seconds = 1
        case .minute: seconds = 60
        case .hour: seconds = 3_600
        case .day: seconds = 82_800
        case .weekOfYear: seconds = 601_200
        case .month: seconds = 2_415_600
        case .quarter: seconds = 7_686_000
        case .year: seconds = 31_532_400
        default: seconds = 1
        }
        let multiplier = (span / seconds / Double(count) / Double(maximumTicks - 1)).rounded(.up)
        return count * Int(min(max(1, multiplier), 10_000))
    }

    static func numbers(in domain: ClosedRange<Double>, step: Double) -> [AppletChartValue] {
        let step = boundedStep(step, span: domain.upperBound - domain.lowerBound)
        let start = domain.lowerBound / step
        let first = (start - start.ulp).rounded(.up)
        let end = domain.upperBound / step
        guard first.isFinite, end.isFinite else { return [] }
        var values: [AppletChartValue] = []
        for offset in 0..<maximumTicks {
            let index = first + Double(offset)
            guard index <= end + end.ulp else { break }
            let source = index * step
            guard source.isFinite else { break }
            let value = min(max(domain.lowerBound, source), domain.upperBound)
            if values.last?.number != value { values.append(.number(value)) }
        }
        return values
    }

    static func dates(
        in domain: ClosedRange<Date>,
        component: Calendar.Component,
        count: Int,
        calendar: Calendar = .current
    ) -> [AppletChartValue] {
        let span = domain.upperBound.timeIntervalSince(domain.lowerBound)
        let count = boundedCount(count, component: component, span: span)
        let advanceComponent = component == .quarter ? .month : component
        let advanceCount = component == .quarter ? 3 * count : count
        guard var date = start(of: component, containing: domain.lowerBound, calendar: calendar) else { return [] }
        var values: [AppletChartValue] = []
        for _ in 0...maximumTicks {
            guard date <= domain.upperBound, values.count < maximumTicks else { break }
            if date >= domain.lowerBound { values.append(.date(date)) }
            guard let next = calendar.date(byAdding: advanceComponent, value: advanceCount, to: date), next > date else {
                break
            }
            date = next
        }
        return values
    }

    private static func start(of component: Calendar.Component, containing date: Date, calendar: Calendar) -> Date? {
        guard component == .quarter else { return calendar.dateInterval(of: component, for: date)?.start }
        let month = calendar.component(.month, from: date)
        guard let start = calendar.dateInterval(of: .month, for: date)?.start else { return nil }
        return calendar.date(byAdding: .month, value: -((month - 1) % 3), to: start)
    }
}
