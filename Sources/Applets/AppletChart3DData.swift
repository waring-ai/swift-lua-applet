import Foundation
import SwiftUI

nonisolated struct AppletChart3DData {
    let node: AppletNode

    @MainActor
    func palette(theme: AppletTheme) -> [Color] {
        let custom = node.palette.compactMap { theme.appletColor($0) }
        return custom.isEmpty ? AppletChartPalette.colors(dark: theme.isDark) : custom
    }

    @MainActor
    func seriesColors(theme: AppletTheme, palette: [Color]) -> [String: Color] {
        Dictionary(uniqueKeysWithValues: AppletChart.seriesNames(in: node).enumerated().map { index, name in
            (name, theme.appletColor(node.tints[name]) ?? palette[index % palette.count])
        })
    }

    var visibleMarks: [AppletNode] { node.children.filter { !$0.flag("hidden") } }

    func title(_ axis: String) -> String { node.string(axis + "_label") ?? axis }

    func rulePoint(_ mark: AppletNode) -> AppletChartPoint {
        func value(_ name: String) -> AppletChartValue? {
            AppletChart.ruleValue(mark, name, on: .number)
        }

        return AppletChartPoint(
            x: value("x") ?? value("x_start") ?? .number(0),
            y: value("y") ?? value("y_start") ?? .number(0),
            z: value("z") ?? value("z_start"),
            xStart: value("x_start"),
            xEnd: value("x_end"),
            yStart: value("y_start"),
            yEnd: value("y_end"),
            zStart: value("z_start"),
            zEnd: value("z_end")
        )
    }

    func domain(_ axis: String) -> ClosedRange<Double> {
        let options = AppletChartAxisOptions(chart: node, name: axis)
        let scale = options.numericScale
        if scale != .linear {
            return (try? options.inferredNumericDomain(from: visibleMarks)) ?? scale.fallbackDomain
        }
        if let low = node.number(axis + "_min"), let high = node.number(axis + "_max"),
           high > low, (high - low).isFinite { return low...high }

        let points = visibleMarks.flatMap { mark in
            mark.kind == .rule && mark.points.isEmpty ? [rulePoint(mark)] : mark.points
        }
        let values = points.flatMap { point in
            let coordinates: [AppletChartValue?] = switch axis {
            case "x": [point.x, point.xStart, point.xEnd]
            case "y": [point.y, point.yStart, point.yEnd]
            default: [point.z, point.zStart, point.zEnd]
            }
            return coordinates.compactMap { $0?.number }
        }
        guard let low = values.min(), let high = values.max() else { return 0...1 }
        guard low < high else { return min(0, low)...max(1, high) }
        guard (high - low).isFinite else { return 0...1 }
        return low...high
    }

    func points(in mark: AppletNode) -> [AppletChartPoint] {
        mark.kind == .rule && mark.points.isEmpty ? [rulePoint(mark)] : mark.points
    }
}
