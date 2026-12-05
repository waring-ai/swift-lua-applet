import Charts
import Foundation
import LuaSandbox

/// Converts scalar observations to interval rows that a Lua bar or rectangle mark can plot directly.
nonisolated enum AppletChartBins {
    static func register(on lua: LuaState) {
        // Each returned bin consumes one table and three scalars from the bridge budget.
        let maximumCount = (max(1, lua.limits.maxValues) - 1) / 4
        lua.register("number_bins", in: "__host") { try [histogram($0, dates: false, maximumCount: maximumCount)] }
        lua.register("date_bins", in: "__host") { try [histogram($0, dates: true, maximumCount: maximumCount)] }
    }

    private static func histogram(_ arguments: [LuaValue], dates: Bool, maximumCount: Int) throws -> LuaValue {
        guard let input = arguments.first?.tableValue, input.fields.isEmpty else {
            throw failure("expected a list of observations")
        }
        let options: LuaTable
        if let argument = arguments.dropFirst().first {
            guard let table = argument.tableValue else { throw failure("expected an options table") }
            options = table
        } else {
            options = LuaTable()
        }
        let values = try input.array.map { try scalar($0, dates: dates) }
        let edges: [Double]
        if let supplied = options.fields["thresholds"] {
            guard let list = supplied.tableValue, list.fields.isEmpty, list.array.count >= 2,
                  list.array.count - 1 <= maximumCount else {
                throw failure("thresholds needs at least two boundaries and must fit the Lua value budget")
            }
            edges = try list.array.map { try scalar($0, dates: dates) }
            guard zip(edges, edges.dropFirst()).allSatisfy({ $0 < $1 }) else {
                throw failure("thresholds must increase strictly")
            }
        } else if let low = values.min(), let high = values.max() {
            if dates {
                edges = try calendarEdges(
                    low: low, high: high, unit: options.fields["unit"]?.stringValue ?? "day", maximumCount: maximumCount
                )
            } else {
                edges = try numberEdges(
                    low: low, high: high, count: options.fields["count"] ?? .integer(10), maximumCount: maximumCount
                )
            }
        } else {
            return .table(LuaTable())
        }
        guard let low = edges.first, let high = edges.last, high.isFinite else {
            throw failure("bin boundaries must be finite")
        }
        // Both Charts bin types include the last upper bound and assign interior boundaries to the next bin.
        let index: (Double) -> Int
        if dates {
            let thresholds = edges.map(Date.init(timeIntervalSince1970:))
            guard zip(thresholds, thresholds.dropFirst()).allSatisfy({ $0 < $1 }) else {
                throw failure("date thresholds must describe distinct instants")
            }
            let bins = DateBins(thresholds: thresholds)
            index = { bins.index(for: Date(timeIntervalSince1970: $0)) }
        } else {
            let bins = NumberBins(thresholds: edges)
            index = { bins.index(for: $0) }
        }
        var counts = Array(repeating: 0, count: edges.count - 1)
        for value in values where (low...high).contains(value) {
            let position = value == high ? counts.count - 1 : index(value)
            if counts.indices.contains(position) { counts[position] += 1 }
        }
        return .table(LuaTable(array: counts.indices.map { position in
            .table(LuaTable(fields: [
                "lower": .number(edges[position]),
                "upper": .number(edges[position + 1]),
                "count": .integer(Int64(counts[position])),
            ]))
        }))
    }

    private static func numberEdges(low: Double, high: Double, count: LuaValue, maximumCount: Int) throws -> [Double] {
        guard let count = count.doubleValue, count.rounded() == count, count >= 1, count <= Double(maximumCount) else {
            throw failure("count must be a positive whole number that fits the Lua value budget")
        }
        if low == high { return high.nextUp.isFinite ? [low, high.nextUp] : [low.nextDown, high] }

        let span = high - low
        guard span.isFinite else { throw failure("numeric observations span too large a range") }
        var edges = [low]
        for index in 1..<Int(count) {
            let edge = low + span * (Double(index) / count)
            if edge > edges[edges.count - 1], edge < high { edges.append(edge) }
        }
        edges.append(high)
        return edges
    }

    private static func scalar(_ value: LuaValue, dates: Bool) throws -> Double {
        if dates, let text = value.stringValue, let date = AppletChart.date(text) {
            return date.timeIntervalSince1970
        }
        guard let number = value.doubleValue, number.isFinite else {
            throw failure(dates ? "expected dates or finite Unix seconds" : "expected finite numbers")
        }
        return number
    }

    private static func calendarEdges(low: Double, high: Double, unit: String, maximumCount: Int) throws -> [Double] {
        let calendar = Calendar.current
        let components: [String: Calendar.Component] = [
            "minute": .minute, "hour": .hour, "day": .day, "week": .weekOfYear, "month": .month, "year": .year,
        ]
        guard let component = components[unit] else { throw failure("unknown calendar unit '\(unit)'") }
        let first = Date(timeIntervalSince1970: low)
        guard let start = calendar.dateInterval(of: component, for: first)?.start,
              let limit = calendar.date(byAdding: component, value: maximumCount, to: start),
              Date(timeIntervalSince1970: high) < limit else {
            throw failure("date range needs a larger calendar unit or explicit thresholds")
        }
        var cursor = first
        var edges: [Double] = []
        repeat {
            guard max(0, edges.count - 1) < maximumCount,
                  let interval = calendar.dateInterval(of: component, for: cursor),
                  interval.end > cursor else {
                throw failure("date range needs a larger calendar unit or explicit thresholds")
            }
            if edges.isEmpty { edges.append(interval.start.timeIntervalSince1970) }
            cursor = interval.end
            edges.append(cursor.timeIntervalSince1970)
        } while cursor.timeIntervalSince1970 <= high
        return edges
    }

    private static func failure(_ message: String) -> LuaError {
        LuaError(kind: .host, message: "chart bins: " + message)
    }
}
