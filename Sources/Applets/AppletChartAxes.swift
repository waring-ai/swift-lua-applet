import Charts
import SwiftUI

/// Swift Charts' axis and scrolling modifiers, shared across every combination of data types.
struct AppletChartAxes: ViewModifier {
    let node: AppletNode
    let session: AppletSession
    @Environment(\.appletTheme) private var theme

    private var x: AppletChartAxisOptions { AppletChartAxisOptions(chart: node, name: "x") }
    private var y: AppletChartAxisOptions { AppletChartAxisOptions(chart: node, name: "y") }
    private var y2: AppletChartAxisOptions { AppletChartAxisOptions(chart: node, name: "y2") }

    func body(content: Content) -> some View {
        if AppletChart.isPie(node) {
            labels(content)
        } else {
            scrolling(
                labels(
                    yScale(xScale(content))
                        .chartXAxis(x.isVisible ? .automatic : .hidden)
                        .chartYAxis(y.isVisible || (secondary != nil && y2.isVisible) ? .automatic : .hidden)
                        .when(x.isVisible && x.hasCustomMarks) { $0.chartXAxis { marks(x) } }
                        .when(secondary == nil && y.isVisible && y.hasCustomMarks) { $0.chartYAxis { marks(y) } }
                        .when(secondary != nil) { plot in
                            plot.chartYAxis {
                                if y.isVisible { marks(y) }
                                if let secondary, y2.isVisible {
                                    secondaryMarks(secondary)
                                }
                            }
                        }
                )
            )
        }
    }

    private var secondary: AppletChartSecondaryAxis? { AppletChartSecondaryAxis(chart: node) }

    @AxisContentBuilder
    private func secondaryMarks(_ scale: AppletChartSecondaryAxis) -> some AxisContent {
        if let ticks = y2.resolvedTicks(in: scale.secondary) {
            let coordinates = ticks.map(\.number)
            let projected = coordinates.map(scale.project)
            AxisMarks(position: .trailing, values: projected.filter(\.isFinite)) { value in
                if let number = value.as(Double.self), let index = projected.firstIndex(of: number) {
                    tick(.number(coordinates[index]), options: y2)
                }
            }
        } else {
            AxisMarks(position: .trailing) { value in
                if let number = value.as(Double.self) {
                    let source = scale.source(at: number)
                    if source.isFinite { tick(.number(source), options: y2) }
                }
            }
        }
        if let grid = y2.grid {
            AxisMarks(position: .trailing, values: grid.map { scale.project($0.number) }.filter(\.isFinite)) { _ in
                AxisGridLine()
            }
        }
    }

    private func position(_ options: AppletChartAxisOptions) -> AxisMarkPosition {
        options.name == "y" && secondary != nil ? .leading : .automatic
    }

    private func labels<Plot: View>(_ plot: Plot) -> some View {
        plot
            .when(node.string("x_label") != nil) { $0.chartXAxisLabel(node.string("x_label") ?? "") }
            .when(node.string("y_label") != nil) { $0.chartYAxisLabel(node.string("y_label") ?? "", position: secondary == nil ? .automatic : .leading) }
    }

    @ViewBuilder
    private func xScale<Plot: View>(_ plot: Plot) -> some View {
        if let domain = x.dates {
            plot.chartXScale(domain: domain)
        } else if let domain = x.numbers {
            plot.chartXScale(domain: domain, type: x.numericScale.native)
        } else if x.type == .number && (x.excludesZero || x.numericScale != .linear) {
            plot.chartXScale(domain: .automatic(includesZero: !x.excludesZero && !x.isLogarithmic), type: x.numericScale.native)
        } else {
            plot
        }
    }

    @ViewBuilder
    private func yScale<Plot: View>(_ plot: Plot) -> some View {
        if let domain = y.dates {
            plot.chartYScale(domain: domain)
        } else if let domain = y.numbers {
            plot.chartYScale(domain: domain, type: y.numericScale.native)
        } else if y.type == .number && (y.excludesZero || y.numericScale != .linear) {
            plot.chartYScale(domain: .automatic(includesZero: !y.excludesZero && !y.isLogarithmic), type: y.numericScale.native)
        } else {
            plot
        }
    }

    @AxisContentBuilder
    private func marks(_ options: AppletChartAxisOptions) -> some AxisContent {
        if let ticks = options.ticks {
            explicitMarks(ticks, options: options, gridOnly: false)
        } else {
            AxisMarks(position: position(options), values: options.nativeTickValues) { value in
                tick(value, options: options)
            }
        }
        if let grid = options.grid {
            explicitMarks(grid, options: options, gridOnly: true)
        }
    }

    @AxisContentBuilder
    private func explicitMarks(
        _ values: [AppletChartValue],
        options: AppletChartAxisOptions,
        gridOnly: Bool
    ) -> some AxisContent {
        switch options.type {
        case .category:
            AxisMarks(position: position(options), values: values.map(\.label)) { mark($0, options: options, gridOnly: gridOnly) }
        case .number:
            AxisMarks(position: position(options), values: values.map(\.number)) { mark($0, options: options, gridOnly: gridOnly) }
        case .date:
            AxisMarks(position: position(options), values: values.map(\.date)) { mark($0, options: options, gridOnly: gridOnly) }
        }
    }

    @AxisMarkBuilder
    private func mark(_ value: AxisValue, options: AppletChartAxisOptions, gridOnly: Bool) -> some AxisMark {
        if gridOnly {
            AxisGridLine()
        } else {
            tick(value, options: options)
        }
    }

    @AxisMarkBuilder
    private func tick(_ value: AxisValue, options: AppletChartAxisOptions) -> some AxisMark {
        tick(coordinate(value, on: options.type), options: options)
    }

    @AxisMarkBuilder
    private func tick(_ coordinate: AppletChartValue?, options: AppletChartAxisOptions) -> some AxisMark {
        let tick = coordinate.flatMap { node.chartPresentation.ticks[options.name]?[$0] }
        let color = theme.appletColor(tick?.color)
        if tick?.showsGrid ?? (options.showsGrid && options.grid == nil) {
            if let color {
                AxisGridLine().foregroundStyle(color)
            } else {
                AxisGridLine()
            }
        }
        if tick?.showsTick != false {
            if let color {
                AxisTick().foregroundStyle(color)
            } else {
                AxisTick()
            }
        }
        if let label = tick?.label, !label.isEmpty {
            AxisValueLabel(collisionResolution: options.labelCollision, orientation: options.labelOrientation) { AppletChartPresentationLabel(label: label, color: color) }
        } else if let coordinate, let color {
            AxisValueLabel(collisionResolution: options.labelCollision, orientation: options.labelOrientation) { Text(options.label(coordinate)).foregroundStyle(color) }
        } else if let coordinate, options.format != nil || options.name == "y2" {
            AxisValueLabel(collisionResolution: options.labelCollision, orientation: options.labelOrientation) { Text(options.label(coordinate)) }
        } else {
            AxisValueLabel(collisionResolution: options.labelCollision, orientation: options.labelOrientation)
        }
    }

    private func coordinate(_ value: AxisValue, on axis: AppletChart.Axis) -> AppletChartValue? {
        switch axis {
        case .category: value.as(String.self).map(AppletChartValue.category)
        case .number: value.as(Double.self).map(AppletChartValue.number)
        case .date: value.as(Date.self).map(AppletChartValue.date)
        }
    }

    private var scrollAxes: Axis.Set {
        var axes: Axis.Set = []
        if x.scrolls { axes.insert(.horizontal) }
        if y.scrolls { axes.insert(.vertical) }
        return axes
    }

    private var snap: ValueAlignedChartScrollTargetBehavior? {
        let xNumber = scrollAxes.contains(.horizontal) ? x.numericSnap : nil
        let yNumber = scrollAxes.contains(.vertical) ? y.numericSnap : nil
        let xDate = scrollAxes.contains(.horizontal) ? x.dateSnap : nil
        let yDate = scrollAxes.contains(.vertical) ? y.dateSnap : nil
        switch (xNumber, yNumber, xDate, yDate) {
        case let (_, _, x?, y?): return .init(xMatching: x, yMatching: y)
        case let (x?, _, _, y?): return .init(xUnit: x, yMatching: y)
        case let (_, y?, x?, _): return .init(xMatching: x, yUnit: y)
        case let (x?, y?, _, _): return .init(xUnit: x, yUnit: y)
        case let (_, _, date?, _), let (_, _, _, date?): return .init(matching: date)
        case let (unit?, _, _, _), let (_, unit?, _, _): return .init(unit: unit)
        default: return nil
        }
    }

    @ViewBuilder
    private func scrolling<Plot: View>(_ plot: Plot) -> some View {
        if scrollAxes.isEmpty {
            plot
        } else {
            let scroll = plot.chartScrollableAxes(scrollAxes)
            let xWindow = scrollAxes.contains(.horizontal) ? x.window : nil
            let yWindow = scrollAxes.contains(.vertical) ? y.window : nil
            let window = scroll
                .when(xWindow != nil) { $0.chartXVisibleDomain(length: xWindow ?? 1) }
                .when(yWindow != nil) { $0.chartYVisibleDomain(length: yWindow ?? 1) }
            let positionedX = startX(window)
            let positioned = startY(positionedX)
            if let snap {
                positioned.chartScrollTargetBehavior(snap)
            } else {
                positioned
            }
        }
    }

    @ViewBuilder
    private func startX<Plot: View>(_ plot: Plot) -> some View {
        if let position = x.scrollID {
            switch x.type {
            case .category: plot.chartScrollPosition(x: binding(x, position, \.label, AppletChartValue.category))
            case .number: plot.chartScrollPosition(x: binding(x, position, \.number, AppletChartValue.number))
            case .date: plot.chartScrollPosition(x: binding(x, position, \.date, AppletChartValue.date))
            }
        } else {
            switch x.scrolls ? x.scrollStart : nil {
            case .category(let start): plot.chartScrollPosition(initialX: start)
            case .number(let start): plot.chartScrollPosition(initialX: start)
            case .date(let start): plot.chartScrollPosition(initialX: start)
            case nil: plot
            }
        }
    }

    @ViewBuilder
    private func startY<Plot: View>(_ plot: Plot) -> some View {
        if let position = y.scrollID {
            switch y.type {
            case .category: plot.chartScrollPosition(y: binding(y, position, \.label, AppletChartValue.category))
            case .number: plot.chartScrollPosition(y: binding(y, position, \.number, AppletChartValue.number))
            case .date: plot.chartScrollPosition(y: binding(y, position, \.date, AppletChartValue.date))
            }
        } else {
            switch y.scrolls ? y.scrollStart : nil {
            case .category(let start): plot.chartScrollPosition(initialY: start)
            case .number(let start): plot.chartScrollPosition(initialY: start)
            case .date(let start): plot.chartScrollPosition(initialY: start)
            case nil: plot
            }
        }
    }

    private func binding<Value: Plottable>(
        _ axis: AppletChartAxisOptions,
        _ id: String,
        _ keyPath: KeyPath<AppletChartValue, Value>,
        _ coordinate: @escaping (Value) -> AppletChartValue
    ) -> Binding<Value> {
        return Binding(
            get: {
                if let value = session.values[id],
                   let position = AppletChartAxisOptions.coordinate(value, on: axis.type),
                   axis.type != .number || axis.numericScale.transform(position.number).isFinite {
                    return position[keyPath: keyPath]
                }
                let fallback = AppletChartAxisOptions.coordinate(axis.scrollDefault, on: axis.type) ?? .number(0)
                return fallback[keyPath: keyPath]
            },
            set: { session.setChartScrollPosition(AppletChartAxisOptions.controlValue(coordinate($0)), id: id) }
        )
    }
}
