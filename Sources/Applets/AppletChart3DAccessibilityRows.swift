import SwiftUI

struct AppletChart3DAccessibilityRows: View {
    let data: AppletChart3DData

    var body: some View {
        ForEach(data.visibleMarks) { mark in
            ForEach(Array(data.points(in: mark).enumerated()), id: \.offset) { _, point in
                let label = mark.accessibilityLabel(for: point)
                    ?? AppletChart.series(of: point, in: mark)
                    ?? mark.kind.rawValue.capitalized
                let value = mark.accessibilityValue(for: point) ?? coordinates(point)
                Text(label)
                    .accessibilityValue(value)
            }
        }
    }

    private func coordinates(_ point: AppletChartPoint) -> String {
        [
            coordinate("x", point.x, start: point.xStart, end: point.xEnd),
            coordinate("y", point.y, start: point.yStart, end: point.yEnd),
            coordinate("z", point.z, start: point.zStart, end: point.zEnd),
        ].joined(separator: ", ")
    }

    private func coordinate(
        _ axis: String,
        _ value: AppletChartValue?,
        start: AppletChartValue?,
        end: AppletChartValue?
    ) -> String {
        let options = AppletChartAxisOptions(chart: data.node, name: axis)
        let coordinate = value ?? .number(0)
        let label = data.title(axis)
        if let start, let end {
            return "\(label) \(options.label(start))–\(options.label(end))"
        }
        return "\(label) \(options.label(coordinate))"
    }
}
