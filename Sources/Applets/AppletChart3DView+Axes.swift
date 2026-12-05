import Charts
import SwiftUI

@available(macOS 26, *)
extension AppletChart3DView {
    func axis(_ name: String) -> AppletChartAxisOptions {
        AppletChartAxisOptions(chart: node, name: name)
    }

    @AxisContentBuilder
    func axisMarks(_ options: AppletChartAxisOptions) -> some AxisContent {
        if let ticks = options.ticks {
            AxisMarks(values: ticks.map(\.number)) { value in
                tick(value, options: options)
            }
        } else {
            let domain = AppletChart3DData(node: node).domain(options.name)
            AxisMarks(values: options.nativeTickValues(in: domain)) { value in
                tick(value, options: options)
            }
        }
        if let grid = options.grid {
            AxisMarks(values: grid.map(\.number)) { _ in
                AxisGridLine()
            }
        }
    }

    @AxisMarkBuilder
    private func tick(_ value: AxisValue, options: AppletChartAxisOptions) -> some AxisMark {
        let coordinate = value.as(Double.self).map(AppletChartValue.number)
        let tick = coordinate.flatMap { node.chartPresentation.ticks[options.name]?[$0] }
        let color = theme.appletColor(tick?.color)
        if tick?.showsGrid ?? (options.showsGrid && options.grid == nil) {
            AxisGridLine().foregroundStyle(color ?? theme.line)
        }
        if tick?.showsTick != false {
            AxisTick().foregroundStyle(color ?? theme.ink3)
        }
        if let label = tick?.label, !label.isEmpty {
            AxisValueLabel(collisionResolution: options.labelCollision, orientation: options.labelOrientation) { AppletChartPresentationLabel(label: label, color: color) }
        } else if let coordinate, options.format != nil || color != nil {
            AxisValueLabel(collisionResolution: options.labelCollision, orientation: options.labelOrientation) { Text(options.label(coordinate)).foregroundStyle(color ?? theme.ink2) }
        } else {
            AxisValueLabel(collisionResolution: options.labelCollision, orientation: options.labelOrientation)
        }
    }
}
