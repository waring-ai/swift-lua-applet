import CoreGraphics
import Foundation

/// The value of one control, as both the view and the script see it.
nonisolated enum AppletValue: Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case chartPose(azimuth: Double, inclination: Double)
    case chartRange(lower: Double, upper: Double)
    case chartBrush(x: ClosedRange<Double>, y: ClosedRange<Double>, points: [AppletValue])
    case chartPoints([AppletValue])
    case chartGesture([String: AppletValue])
    case chartPoint(mark: String, row: Int, x: AppletChartValue, y: AppletChartValue, z: AppletChartValue? = nil)
    /// Several plain values, such as the keys of the rows picked in a table that takes several.
    case list([AppletValue])

    var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var bool: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var number: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    /// How the value reads in an outline or a log: whole numbers without a fraction.
    var text: String {
        switch self {
        case .null: "nil"
        case .bool(let value): value ? "true" : "false"
        case .number(let value): AppletValue.format(value)
        case .string(let value): value
        case .chartPose(let azimuth, let inclination): "\(Self.format(azimuth))°, \(Self.format(inclination))°"
        case .chartRange(let lower, let upper): "\(Self.format(lower))–\(Self.format(upper))"
        case .chartBrush(let x, let y, _):
            "\(Self.format(x.lowerBound))–\(Self.format(x.upperBound)), \(Self.format(y.lowerBound))–\(Self.format(y.upperBound))"
        case .chartPoints(let points): points.map(\.text).joined(separator: ", ")
        case .chartGesture(let fields): fields.keys.sorted().compactMap { fields[$0]?.text }.joined(separator: ", ")
        case .chartPoint(_, _, let x, let y, let z): [x.label, y.label, z?.label].compactMap { $0 }.joined(separator: ", ")
        case .list(let items): items.map(\.text).joined(separator: ", ")
        }
    }

    static func format(_ number: Double) -> String {
        guard number.isFinite, number == number.rounded(), abs(number) < 1e15 else { return "\(number)" }
        return String(Int64(number))
    }
}

/// One element of an applet's rendered interface. The script builds the tree; the view draws
/// it with real SwiftUI controls and never interprets Lua itself.
nonisolated struct AppletNode: Identifiable, Hashable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case vstack, hstack, zstack, scroll, grid, flow, section, spacer, divider, hsplit, vsplit
        case tabs, sidebar, tab, disclosure, table, column
        case text, image, progress, badge, canvas, canvas2d
        case lines
        case button, textfield, texteditor, toggle, picker, slider, stepper, menu, popover
        case datepicker, colorpicker, controlgroup
        case chart, bar, line, area, point, rule, sector, rectangle, surface
        case gauge, shape, form, labeled, groupbox

        /// Kinds whose current value lives in the session and can be read with `ui.get`. Tabs
        /// and a sidebar hold the tab that is showing, a disclosure and a popover whether they are
        /// open, and a chart or table what the person picked in it, when the script made it selectable.
        var holdsValue: Bool {
            switch self {
            case .textfield, .texteditor, .toggle, .picker, .slider, .stepper, .chart: true
            case .tabs, .sidebar, .disclosure, .popover, .table: true
            case .datepicker, .colorpicker: true
            default: false
            }
        }

        /// Kinds that draw the applet again whenever their value changes, handler or not, so
        /// that `render()` can build only what is showing.
        var rendersOnChange: Bool {
            switch self {
            case .chart, .tabs, .sidebar, .disclosure, .popover, .table: true
            default: false
            }
        }

        /// Kinds that only mean something inside a chart.
        var isMark: Bool {
            switch self {
            case .bar, .line, .area, .point, .rule, .sector, .rectangle, .surface: true
            default: false
            }
        }

        var isContainer: Bool {
            switch self {
            case .vstack, .hstack, .zstack, .scroll, .grid, .flow, .section, .chart, .hsplit, .vsplit: true
            case .tabs, .sidebar, .tab, .disclosure, .popover, .table: true
            case .form, .labeled, .groupbox: true
            default: false
            }
        }
    }

    struct Option: Hashable, Sendable {
        var value: AppletValue
        var label: String
    }

    /// The script's id, or a path such as `_0.2.1` when it gave none. Unique within a tree.
    var id: String
    var kind: Kind
    var props: [String: AppletValue] = [:]
    /// A picker's choices.
    var options: [Option] = []
    var children: [AppletNode] = []
    var canvasImage: CGImage?
    var drawing: AppletCanvas2D?
    /// What a chart mark plots, already in its chart's axis types.
    var points: [AppletChartPoint] = []
    /// A chart's own series colours, in order, when the script chose them.
    var palette: [String] = []
    /// A chart's colour for a series the script named outright, or a table column's colour for a
    /// cell value.
    var tints: [String: String] = [:]
    /// Explicit axis ticks and grid lines in the chart's resolved axis types.
    var chartAxisValues: [String: [AppletChartValue]] = [:]
    var chartPresentation = AppletChartPresentation()
    var chartStyle = AppletChartStyleOptions()
    /// A table's rows. Its columns are its children.
    var rows: [AppletTableRow] = []
    /// What a `lines` element shows, one string a line.
    var textLines: [String] = []
    /// The events the script handles here: `tap`, `change`, `submit`.
    var handlers: Set<String> = []
    /// The items of the menu a secondary click on the element opens, as in a `menu`.
    var contextMenu: [AppletNode] = []

    func string(_ key: String) -> String? { props[key]?.string }
    func number(_ key: String) -> Double? { props[key]?.number }
    func flag(_ key: String) -> Bool { props[key]?.bool ?? false }

    /// A whole number the script gave, or nil when it gave none or something no count can be.
    func integer(_ key: String) -> Int? {
        number(key).flatMap { $0.isFinite ? Int(max(-1e9, min(1e9, $0))) : nil }
    }

    /// The element and everything below it, parents first.
    var flattened: [AppletNode] {
        [self] + children.flatMap(\.flattened) + chartPresentation.embeddedNodes.flatMap(\.flattened)
            + contextMenu.flatMap(\.flattened)
    }

    /// The tabs of a `tabs` or `sidebar` element that the person can see.
    var tabs: [AppletNode] { children.filter { $0.kind == .tab && !$0.flag("hidden") } }

    /// What a tab is called in its container's value: its `value` setting, or else its title.
    var tabKey: AppletValue { props["value"] ?? .string(string("label") ?? id) }
}

/// One row of a table: a cell for each of the table's columns, in their order.
nonisolated struct AppletTableRow: Identifiable, Hashable, Sendable {
    /// The row's position in the data, from zero.
    var id: Int
    /// What picking the row reports to the script: its value in the table's `key` field, or
    /// its position from one when the table names none.
    var key: AppletValue
    /// `.null` where the data had no value.
    var cells: [AppletValue]
    /// The second line under each cell, for the columns that name a `subtitle` field; `.null` elsewhere.
    var subtitles: [AppletValue] = []
    /// The rows under this one, when the table names a `children` field and this row has some.
    var children: [AppletTableRow]?
}

/// One value on a chart axis.
nonisolated enum AppletChartValue: Hashable, Sendable {
    case category(String)
    case number(Double)
    case date(Date)

    var label: String {
        switch self {
        case .category(let value): value
        case .number(let value): AppletValue.format(value)
        case .date(let value): value.formatted(.iso8601.year().month().day())
        }
    }

    var number: Double {
        if case .number(let value) = self { return value }
        return 0
    }

    var date: Date {
        if case .date(let value) = self { return value }
        return .distantPast
    }
}

/// One row a chart mark plots.
nonisolated struct AppletChartPoint: Hashable, Sendable {
    var x: AppletChartValue
    var y: AppletChartValue
    /// The series the row belongs to, when the mark splits its rows by a column.
    var series: String?
    /// What picking this row reports to the script: its value on the chart's category axis
    /// exactly as the script gave it, or a pie slice's name.
    var key: AppletValue = .null
    /// Original y coordinate when rendered against the secondary axis.
    var sourceY: AppletChartValue?
    var z: AppletChartValue?
    var xStart: AppletChartValue?
    var xEnd: AppletChartValue?
    var yStart: AppletChartValue?
    var yEnd: AppletChartValue?
    var zStart: AppletChartValue?
    var zEnd: AppletChartValue?
    var color: AppletChartValue?
    var size: Double?
    var shape: String?
    var innerRadius: Double?
    var outerRadius: Double?
    var tooltip: String?
    var rowKey: AppletValue?
    var ruleAxis: String?
    var accessibilityLabel: String?
    var accessibilityValue: String?
}

/// Something a control did that the script may want to hear about.
nonisolated struct AppletEvent: Hashable, Sendable {
    var elementID: String
    /// The handler name registered by the Lua prelude.
    var name: String
    var value: AppletValue = .null
}

/// Why an applet is not showing what its script meant it to.
public nonisolated struct AppletProblem: Error, Hashable, Sendable {
    public enum Kind: String, Sendable {
        /// The script does not compile or failed while loading. Nothing is shown.
        case load
        /// `render()` failed. The last good interface stays up.
        case render
        /// A handler failed. The interface was rendered again afterwards.
        case handler
        /// The script was stopped for running too long or using too much memory.
        case stopped
    }

    public var kind: Kind
    public var message: String
}

nonisolated struct AppletLogLine: Hashable, Sendable {
    var date: Date
    var text: String
}
