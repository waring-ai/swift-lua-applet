import Charts
import SwiftUI

nonisolated struct AppletChartCoordinateQuery: Hashable, Sendable {
    let id: String
    let x: AppletChartValue?
    let y: AppletChartValue?
    let pixelX: Double?
    let pixelY: Double?
}

extension AppletChartPlot {
    /// Resolve inside the chart's layout. Only plain values cross into the Lua interpreter.
    @ViewBuilder
    func coordinateQueries(_ proxy: ChartProxy, geometry: GeometryProxy) -> some View {
        if node.handlers.contains("plot_geometry"), let anchor = proxy.plotFrame {
            let frame = geometry[anchor]
            let viewport = proxy.plotContainerFrame.map { geometry[$0] } ?? frame
            if frame.width > 0, frame.height > 0 {
                let queries = node.chartPresentation.queries
                let results = Dictionary(uniqueKeysWithValues: queries.map { ($0.id, result(for: $0, proxy: proxy)) })
                let value = AppletValue.chartGesture([
                    "width": .number(frame.width), "height": .number(frame.height),
                    "origin_x": .number(frame.minX), "origin_y": .number(frame.minY),
                    "visible_x": .number(viewport.minX - frame.minX), "visible_y": .number(viewport.minY - frame.minY),
                    "visible_width": .number(viewport.width), "visible_height": .number(viewport.height),
                    "results": .chartGesture(results),
                ])
                Color.clear
                    .allowsHitTesting(false)
                    .onChange(of: value, initial: true) { _, snapshot in
                        session.updatePlotGesture(AppletEvent(elementID: node.id, name: "plot_geometry", value: snapshot))
                    }
            }
        }
    }

    private func result(for query: AppletChartCoordinateQuery, proxy: ChartProxy) -> AppletValue {
        var fields: [String: AppletValue] = [:]
        if let coordinate = query.x {
            let value = coordinate[keyPath: x]
            if let center = proxy.position(forX: value), center.isFinite { fields["pixel_x"] = .number(center) }
            if let range = proxy.positionRange(forX: value) {
                fields["x_start"] = .number(range.lowerBound)
                fields["x_end"] = .number(range.upperBound)
            }
        }
        if let coordinate = query.y {
            let value = coordinate[keyPath: y]
            if let center = proxy.position(forY: value), center.isFinite { fields["pixel_y"] = .number(center) }
            if let range = proxy.positionRange(forY: value) {
                fields["y_start"] = .number(range.lowerBound)
                fields["y_end"] = .number(range.upperBound)
            }
        }
        if let pixel = query.pixelX, let value = axisValue(at: CGPoint(x: pixel, y: 0), vertical: false, proxy: proxy) {
            fields["x"] = eventCoordinate(value)
        }
        if let pixel = query.pixelY, let value = axisValue(at: CGPoint(x: 0, y: pixel), vertical: true, proxy: proxy) {
            fields["y"] = eventCoordinate(value)
        }
        return .chartGesture(fields)
    }
}
