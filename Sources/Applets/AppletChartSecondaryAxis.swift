import Foundation

/// Swift Charts has one vertical plot coordinate space. Project secondary coordinates into the
/// primary domain through a shared fraction of the two transformed domains.
nonisolated struct AppletChartSecondaryAxis {
    let primary: ClosedRange<Double>
    let secondary: ClosedRange<Double>
    private let primaryScale: AppletChartNumericScale
    private let secondaryScale: AppletChartNumericScale
    private let primaryRange: ClosedRange<Double>
    private let secondaryRange: ClosedRange<Double>

    private var primarySpan: Double { primaryRange.upperBound - primaryRange.lowerBound }
    private var secondarySpan: Double { secondaryRange.upperBound - secondaryRange.lowerBound }

    init?(chart: AppletNode) {
        guard chart.string("y2_type") == "number" else { return nil }
        let y = AppletChartAxisOptions(chart: chart, name: "y")
        let y2 = AppletChartAxisOptions(chart: chart, name: "y2")
        guard let primary = y.numbers, let secondary = y2.numbers,
              let primaryRange = y.numericScale.transformed(primary),
              let secondaryRange = y2.numericScale.transformed(secondary) else {
            return nil
        }
        self.primary = primary
        self.secondary = secondary
        primaryScale = y.numericScale
        secondaryScale = y2.numericScale
        self.primaryRange = primaryRange
        self.secondaryRange = secondaryRange
    }

    func project(_ value: Double) -> Double {
        if value == secondary.lowerBound { return primary.lowerBound }
        if value == secondary.upperBound { return primary.upperBound }
        let fraction = (secondaryScale.transform(value) - secondaryRange.lowerBound) / secondarySpan
        return primaryScale.inverse(primaryRange.lowerBound + fraction * primarySpan)
    }

    func source(at value: Double) -> Double {
        if value == primary.lowerBound { return secondary.lowerBound }
        if value == primary.upperBound { return secondary.upperBound }
        let fraction = (primaryScale.transform(value) - primaryRange.lowerBound) / primarySpan
        return secondaryScale.inverse(secondaryRange.lowerBound + fraction * secondarySpan)
    }

    static func isRequested(in chart: AppletNode) -> Bool {
        chart.props.keys.contains { $0.hasPrefix("y2_") }
            || chart.children.contains { $0.string("y_axis") == "secondary" }
    }

    static func resolve(_ chart: inout AppletNode) throws {
        guard isRequested(in: chart) else { return }
        guard !AppletChart.isPie(chart), chart.number("dimension") != 3, chart.string("y_type") == "number" else {
            throw failure(chart, "a secondary y axis requires a 2D numeric y axis")
        }

        let visibleIndices = chart.children.indices.filter { !chart.children[$0].flag("hidden") }
        let primaryIndices = visibleIndices.filter { chart.children[$0].string("y_axis") != "secondary" }
        let secondaryIndices = visibleIndices.filter { chart.children[$0].string("y_axis") == "secondary" }
        chart.props["y2_type"] = .string("number")
        for (name, indices) in [("y", primaryIndices), ("y2", secondaryIndices)] {
            let options = AppletChartAxisOptions(chart: chart, name: name)
            let marks = indices.map { chart.children[$0] }
            let domain = try options.inferredNumericDomain(
                from: marks,
                includesBaseline: marks.contains(where: needsBaseline)
            )
            chart.props[name + "_min"] = .number(domain.lowerBound)
            chart.props[name + "_max"] = .number(domain.upperBound)
        }

        guard let axis = Self(chart: chart) else {
            throw failure(chart, "secondary y domains must increase after scaling")
        }
        let chartID = chart.id
        for index in secondaryIndices {
            try axis.project(&chart.children[index], chartID: chartID)
        }
    }

    private static func needsBaseline(_ mark: AppletNode) -> Bool {
        (mark.kind == .bar || mark.kind == .area)
            && mark.points.contains { $0.yStart == nil && $0.xStart == nil }
    }

    private func project(_ mark: inout AppletNode, chartID: String) throws {
        func projected(_ value: AppletChartValue) throws -> AppletChartValue {
            let result = project(value.number)
            guard result.isFinite else {
                throw AppletChart.Failure(
                    message: "chart '\(chartID)': secondary y coordinate exceeds the primary scale's numeric range"
                )
            }
            return .number(result)
        }

        if mark.kind == .rule && !mark.flag("rule_data") {
            for key in ["y", "y_start", "y_end"] {
                if let original = AppletChart.ruleValue(mark, key, on: .number) {
                    mark.props[key] = .number(try projected(original).number)
                }
            }
        }

        let isFilled = mark.kind == .bar || mark.kind == .area
        for row in mark.points.indices {
            var point = mark.points[row]
            if point.ruleAxis != "x" {
                point.sourceY = point.y
                point.y = try projected(point.y)
            }
            if isFilled, point.yStart == nil, point.xStart == nil {
                point.yStart = .number(min(max(0, secondary.lowerBound), secondary.upperBound))
                point.yEnd = point.sourceY
            }
            point.yStart = try point.yStart.map(projected)
            point.yEnd = try point.yEnd.map(projected)
            mark.points[row] = point
        }
    }

    private static func failure(_ chart: AppletNode, _ message: String) -> AppletChart.Failure {
        AppletChart.Failure(message: "chart '\(chart.id)': \(message)")
    }
}
