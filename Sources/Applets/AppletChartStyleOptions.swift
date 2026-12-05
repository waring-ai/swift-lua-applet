import LuaSandbox

nonisolated struct AppletChartStyleOptions: Hashable, Sendable {
    struct Stroke: Hashable, Sendable {
        let width: Double?
        let dash: [Double]?
    }

    var dash: [Double]?
    var sizeRange: ClosedRange<Double>?
    var symbolSizes: [String: Double] = [:]
    var symbols: [String: String] = [:]
    var strokes: [String: Stroke] = [:]

    init() {}

    init(table: LuaTable) {
        dash = table.fields["dash"]?.tableValue?.array.compactMap(\.doubleValue)
        let range = table.fields["size_range"]?.tableValue?.array.compactMap(\.doubleValue) ?? []
        if range.count == 2, range[0].isFinite, range[1].isFinite, range[0] <= range[1] {
            sizeRange = range[0]...range[1]
        }
        symbolSizes = table.fields["symbol_sizes"]?.tableValue?.fields.compactMapValues(\.doubleValue) ?? [:]
        symbols = table.fields["symbols"]?.tableValue?.fields.compactMapValues(\.stringValue) ?? [:]
        strokes = table.fields["strokes"]?.tableValue?.fields.compactMapValues { value in
            guard let fields = value.tableValue?.fields else { return nil }
            return Stroke(
                width: fields["width"]?.doubleValue,
                dash: fields["dash"]?.tableValue?.array.compactMap(\.doubleValue)
            )
        } ?? [:]
    }
}
