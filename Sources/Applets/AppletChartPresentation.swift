import LuaSandbox

/// Presentation data resolved against the same axes as the chart's plotted rows.
nonisolated struct AppletChartPresentation: Hashable, Sendable {
    struct Label: Hashable, Sendable {
        var text: String?
        var symbol: String?
        var color: String?
        var background: String?
        var size: Double?
        var weight: String?

        init(text: String? = nil, content: LuaValue? = nil) {
            let fields = content?.tableValue?.fields ?? [:]
            self.text = fields["text"]?.stringValue ?? content?.stringValue ?? text
            symbol = fields["symbol"]?.stringValue
            color = fields["color"]?.stringValue
            background = fields["background"]?.stringValue
            size = Self.finite(fields["size"])
            weight = fields["weight"]?.stringValue
        }

        var isEmpty: Bool { text == nil && symbol == nil }

        static func finite(_ value: LuaValue?) -> Double? {
            guard let number = value?.doubleValue, number.isFinite else { return nil }
            return number
        }
    }

    struct Tick: Hashable, Sendable {
        let label: Label
        let color: String?
        let showsTick: Bool
        let showsGrid: Bool?
    }

    struct Annotation: Hashable, Sendable {
        enum Position: String, Sendable {
            case top, bottom, leading, trailing, center
        }

        let x: AppletChartValue
        let y: AppletChartValue
        let z: AppletChartValue?
        let label: Label
        let content: AppletNode?
        let position: Position
        let spacing: Double
    }

    struct Overlay: Hashable, Sendable {
        enum Kind: String, Sendable {
            case crosshair, line, rectangle, point
        }

        let kind: Kind
        let x: AppletChartValue?
        let y: AppletChartValue?
        let xEnd: AppletChartValue?
        let yEnd: AppletChartValue?
        let color: String?
        let fill: String?
        let width: Double
        let dashed: Bool
        let opacity: Double
        let size: Double
    }

    struct LegendEntry: Hashable, Sendable {
        let label: String?
        let content: AppletNode?
        let series: String?
        let color: String?
        let symbol: String?
    }

    var ticks: [String: [AppletChartValue: Tick]] = [:]
    var queries: [AppletChartCoordinateQuery] = []
    var annotations: [Annotation] = []
    var overlays: [Overlay] = []
    var legendEntries: [LegendEntry]?

    var embeddedNodes: [AppletNode] {
        annotations.compactMap(\.content) + (legendEntries ?? []).compactMap(\.content)
    }

    static func decodeAxis(_ name: String, from table: LuaTable, chart: inout AppletNode) throws {
        guard let values = table.fields[name]?.tableValue?.array else { return }
        let axisName = String(name.prefix(while: { $0 != "_" }))
        let axis = AppletChartAxisOptions(chart: chart, name: axisName)
        var ticks: [AppletChartValue: Tick] = [:]
        chart.chartAxisValues[name] = try values.map { entry in
            let fields = entry.tableValue?.fields
            guard let coordinate = coordinate(fields?["value"] ?? entry, axis: axis) else {
                throw failure(chart, "\(name) must contain \(axis.type.rawValue) values")
            }
            if let fields {
                ticks[coordinate] = Tick(
                    label: Label(text: fields["label"]?.stringValue, content: fields["content"]),
                    color: fields["color"]?.stringValue,
                    showsTick: fields["tick"] != .bool(false),
                    showsGrid: fields["grid"]?.boolValue
                )
            }
            return coordinate
        }
        if name.hasSuffix("_ticks"), !ticks.isEmpty {
            chart.chartPresentation.ticks[axisName] = ticks
        }
    }

    mutating func decode(
        _ table: LuaTable,
        chart: AppletNode,
        decodeNode: (LuaValue) throws -> AppletNode
    ) throws {
        let xAxis = AppletChartAxisOptions(chart: chart, name: "x")
        let yAxis = AppletChartAxisOptions(chart: chart, name: "y")
        let is3D = chart.number("dimension") == 3
        let isCartesian = !AppletChart.isPie(chart)
        let zAxis = AppletChartAxisOptions(chart: chart, name: "z")
        let queryRows = table.fields["plot_queries"]?.tableValue?.array ?? []
        guard (isCartesian && !is3D) || (queryRows.isEmpty && !chart.handlers.contains("plot_geometry")) else {
            throw Self.failure(chart, "plot geometry requires a 2D Cartesian chart")
        }
        var queryIDs = Set<String>()
        queries = try queryRows.map { entry in
            let fields = entry.tableValue?.fields ?? [:]
            guard let id = fields["id"]?.stringValue, !id.isEmpty, queryIDs.insert(id).inserted else {
                throw Self.failure(chart, "each plot query needs a unique nonempty id")
            }
            let x = Self.position(fields["x"], axis: xAxis)
            let y = Self.position(fields["y"], axis: yAxis)
            let pixelX = Label.finite(fields["pixel_x"])
            let pixelY = Label.finite(fields["pixel_y"])
            guard x != nil || y != nil || pixelX != nil || pixelY != nil,
                  fields["x"] == nil || x != nil, fields["y"] == nil || y != nil,
                  fields["pixel_x"] == nil || pixelX != nil, fields["pixel_y"] == nil || pixelY != nil else {
                throw Self.failure(chart, "plot query '\(id)' needs valid coordinates")
            }
            return AppletChartCoordinateQuery(id: id, x: x, y: y, pixelX: pixelX, pixelY: pixelY)
        }
        let annotationRows = table.fields["annotations"]?.tableValue?.array ?? []
        let overlayRows = table.fields["overlays"]?.tableValue?.array ?? []
        guard annotationRows.isEmpty || isCartesian else {
            throw Self.failure(chart, "annotations require a Cartesian chart")
        }
        guard overlayRows.isEmpty || (isCartesian && !is3D) else {
            throw Self.failure(chart, "overlays require a 2D Cartesian chart")
        }
        annotations = try annotationRows.enumerated().map { index, entry in
            let fields = entry.tableValue?.fields ?? [:]
            let context = "annotations entry \(index + 1)"
            guard let x = Self.position(fields["x"], axis: xAxis),
                  let y = Self.position(fields["y"], axis: yAxis) else {
                throw Self.failure(chart, "\(context) needs valid x and y coordinates")
            }
            let z = is3D ? Self.position(fields["z"], axis: zAxis) : nil
            guard !is3D || z != nil else {
                throw Self.failure(chart, "\(context) needs a valid z coordinate")
            }
            let label = Label(text: fields["label"]?.stringValue, content: fields["content"])
            let content = try fields["content_node"].map(decodeNode)
            guard !label.isEmpty || content != nil else {
                throw Self.failure(chart, "\(context) needs label or content")
            }
            guard let position = Annotation.Position(rawValue: fields["position"]?.stringValue ?? "top") else {
                throw Self.failure(chart, "\(context) has an invalid position")
            }
            return Annotation(
                x: x,
                y: y,
                z: z,
                label: label,
                content: content,
                position: position,
                spacing: Self.size(fields["spacing"], default: 5)
            )
        }
        overlays = try overlayRows.enumerated().map { index, entry in
            try Self.overlay(entry.tableValue?.fields ?? [:], index: index, chart: chart, xAxis: xAxis, yAxis: yAxis)
        }
        if let rows = table.fields["legend_entries"]?.tableValue?.array {
            legendEntries = try rows.enumerated().map { index, entry in
                let fields = entry.tableValue?.fields ?? [:]
                let series = fields["series"]?.stringValue
                let content = try fields["content_node"].map(decodeNode)
                let label = fields["label"]?.stringValue ?? series
                guard label?.isEmpty == false || content != nil else {
                    throw Self.failure(chart, "legend_entries entry \(index + 1) needs label, series or ui.* content")
                }
                return LegendEntry(
                    label: label,
                    content: content,
                    series: series,
                    color: fields["color"]?.stringValue,
                    symbol: fields["symbol"]?.stringValue
                )
            }
        }
    }

    private static func overlay(
        _ fields: [String: LuaValue],
        index: Int,
        chart: AppletNode,
        xAxis: AppletChartAxisOptions,
        yAxis: AppletChartAxisOptions
    ) throws -> Overlay {
        let context = "overlays entry \(index + 1)"
        guard let kind = Overlay.Kind(rawValue: fields["kind"]?.stringValue ?? "crosshair") else {
            throw failure(chart, "\(context) has an invalid kind")
        }
        let x = position(fields["x"], axis: xAxis)
        let y = position(fields["y"], axis: yAxis)
        let xEnd = position(fields["x_end"], axis: xAxis)
        let yEnd = position(fields["y_end"], axis: yAxis)
        let validStart = kind == .crosshair ? x != nil || y != nil : x != nil && y != nil
        let validEnd = kind == .line || kind == .rectangle ? xEnd != nil && yEnd != nil : true
        guard validStart, validEnd,
              fields["x"] == nil || x != nil, fields["y"] == nil || y != nil,
              fields["x_end"] == nil || xEnd != nil, fields["y_end"] == nil || yEnd != nil else {
            throw failure(chart, "\(context) needs valid chart coordinates")
        }
        return Overlay(
            kind: kind, x: x, y: y, xEnd: xEnd, yEnd: yEnd,
            color: fields["color"]?.stringValue, fill: fields["fill"]?.stringValue,
            width: size(fields["width"], default: 1), dashed: fields["dash"] == .bool(true),
            opacity: min(1, max(0, Label.finite(fields["opacity"]) ?? 1)),
            size: size(fields["size"], default: 6)
        )
    }

    private static func coordinate(_ value: LuaValue?, axis: AppletChartAxisOptions) -> AppletChartValue? {
        guard let raw = value?.doubleValue.map(AppletValue.number) ?? value?.stringValue.map(AppletValue.string) else {
            return nil
        }
        return AppletChartAxisOptions.coordinate(raw, on: axis.type)
    }

    private static func position(_ value: LuaValue?, axis: AppletChartAxisOptions) -> AppletChartValue? {
        guard let position = coordinate(value, axis: axis),
              axis.type != .number || axis.numericScale.transform(position.number).isFinite else {
            return nil
        }
        return position
    }

    private static func size(_ value: LuaValue?, default fallback: Double) -> Double {
        min(200, max(0, Label.finite(value) ?? fallback))
    }

    private static func failure(_ chart: AppletNode, _ detail: String) -> AppletChart.Failure {
        AppletChart.Failure(message: "chart '\(chart.id)': \(detail)")
    }
}
