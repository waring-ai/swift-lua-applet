/// An immutable sampled function. The render callback may evaluate it at arbitrary pixels,
/// independently of the applet's Lua state.
nonisolated struct AppletChartSamples {
    private struct GridPosition: Hashable {
        let x: Double
        let z: Double
    }

    private let columns: [Double]
    private let rows: [Double]
    private let heights: [Double]
    private let horizontal: [Double]?
    private let upperBounds: [Double]

    var xDomain: ClosedRange<Double> { columns[0]...columns[columns.count - 1] }
    var parameterDomain: ClosedRange<Double>? { horizontal == nil ? nil : xDomain }
    var zDomain: ClosedRange<Double>? { rows.isEmpty ? nil : rows[0]...rows[rows.count - 1] }
    var hasBounds: Bool { !upperBounds.isEmpty }

    init?(mark: AppletNode, surface: Bool = false) {
        guard mark.points.allSatisfy({ $0.x.number.isFinite && $0.y.number.isFinite }) else { return nil }
        if surface {
            let columns = Set(mark.points.map(\.x.number)).sorted()
            let rows = Set(mark.points.compactMap { $0.z?.number }).sorted()
            guard Self.hasFiniteSpan(columns), Self.hasFiniteSpan(rows),
                  columns.count * rows.count == mark.points.count else {
                return nil
            }

            var grid: [GridPosition: Double] = [:]
            for point in mark.points {
                guard let z = point.z?.number else { return nil }
                let position = GridPosition(x: point.x.number, z: z)
                guard grid.updateValue(point.y.number, forKey: position) == nil else { return nil }
            }

            self.columns = columns
            self.rows = rows
            horizontal = nil
            upperBounds = []
            heights = columns.flatMap { x in rows.compactMap { grid[GridPosition(x: x, z: $0)] } }
        } else {
            let coordinates = mark.points.map(\.x.number)
            let parameters = Self.parameters(for: mark)
            let columns = parameters ?? coordinates
            guard Self.hasFiniteSpan(columns),
                  zip(columns, columns.dropFirst()).allSatisfy({ $0 < $1 }) else { return nil }
            self.columns = columns
            rows = []
            horizontal = parameters == nil ? nil : coordinates
            let upper = mark.points.compactMap { $0.yEnd?.number }
            if upper.isEmpty {
                heights = mark.points.map(\.y.number)
            } else {
                let lower = mark.points.compactMap { $0.yStart?.number }
                guard lower.count == columns.count, upper.count == columns.count,
                      zip(lower, upper).allSatisfy({ $0.isFinite && $1.isFinite && $0 <= $1 }) else { return nil }
                heights = lower
            }
            upperBounds = upper
        }
    }

    func point(at parameter: Double) -> (x: Double, y: Double) {
        let column = location(parameter, in: columns)
        let x = horizontal.map { mix($0[column.index], $0[column.index + 1], column.fraction) } ?? parameter
        let y = mix(heights[column.index], heights[column.index + 1], column.fraction)
        return (x, y)
    }

    func bounds(at x: Double) -> (yStart: Double, yEnd: Double) {
        let column = location(x, in: columns)
        let lower = mix(heights[column.index], heights[column.index + 1], column.fraction)
        guard hasBounds else { return (0, lower) }
        let upper = mix(upperBounds[column.index], upperBounds[column.index + 1], column.fraction)
        return (lower, upper)
    }

    private static func parameters(for mark: AppletNode) -> [Double]? {
        guard mark.flag("function_plot"), let start = mark.number("t_min"), let end = mark.number("t_max"),
              mark.points.count > 1 else { return nil }
        let last = mark.points.count - 1
        return (0...last).map { index in
            index == last ? end : start + (end - start) * (Double(index) / Double(last))
        }
    }

    func height(at x: Double, z: Double = 0) -> Double {
        let column = location(x, in: columns)
        guard !rows.isEmpty else {
            return mix(heights[column.index], heights[column.index + 1], column.fraction)
        }

        let row = location(z, in: rows)
        let left = column.index * rows.count + row.index
        let right = left + rows.count
        let leftHeight = mix(heights[left], heights[left + 1], row.fraction)
        let rightHeight = mix(heights[right], heights[right + 1], row.fraction)
        return mix(leftHeight, rightHeight, column.fraction)
    }

    func surfaceCoordinates(
        x visibleX: ClosedRange<Double>,
        z visibleZ: ClosedRange<Double>
    ) -> (x: [Double], z: [Double])? {
        guard let x = clippedKnots(columns, to: visibleX),
              let z = clippedKnots(rows, to: visibleZ) else { return nil }
        return (x, z)
    }

    private func clippedKnots(_ knots: [Double], to visible: ClosedRange<Double>) -> [Double]? {
        guard let first = knots.first, let last = knots.last else { return nil }
        let lower = max(first, visible.lowerBound)
        let upper = min(last, visible.upperBound)
        guard lower < upper else { return nil }
        return [lower] + knots.filter { $0 > lower && $0 < upper } + [upper]
    }

    private static func hasFiniteSpan(_ coordinates: [Double]) -> Bool {
        guard let first = coordinates.first, let last = coordinates.last else { return false }
        let span = last - first
        return span.isFinite && span > 0
    }

    private func location(_ value: Double, in coordinates: [Double]) -> (index: Int, fraction: Double) {
        var low = 0
        var high = coordinates.count - 1
        if value <= coordinates[low] || value.isNaN { return (low, 0) }
        if value >= coordinates[high] { return (high - 1, 1) }

        while high - low > 1 {
            let middle = (low + high) / 2
            if value < coordinates[middle] {
                high = middle
            } else {
                low = middle
            }
        }
        let start = coordinates[low]
        let end = coordinates[high]
        return (low, (value - start) / (end - start))
    }

    private func mix(_ start: Double, _ end: Double, _ fraction: Double) -> Double {
        (1 - fraction) * start + fraction * end
    }
}
