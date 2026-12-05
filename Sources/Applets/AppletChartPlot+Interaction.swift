import Charts
import SwiftUI

extension AppletChartPlot {
    // MARK: - Reading the pointer

    var selection: AppletChartSelection { AppletChartSelection(node) }
    private var rangeUsesY: Bool { node.string("selection_axis") == "y" }

    @ViewBuilder
    func interaction(_ proxy: ChartProxy, geometry: GeometryProxy) -> some View {
        rangeHighlight(proxy, geometry: geometry)
        Rectangle().fill(.clear).contentShape(Rectangle())
            .onContinuousHover { phase in
                updateHover(phase, proxy: proxy, geometry: geometry)
            }
            .when(node.handlers.contains("plot_zoom") || node.handlers.contains("plot_zoom_changed")) { view in
                view.simultaneousGesture(
                    MagnifyGesture()
                        .updating($isMagnifying) { _, active, _ in active = true }
                        .onChanged { sendZoom("plot_zoom_changed", $0, proxy: proxy, geometry: geometry) }
                        .onEnded { pinch in
                            if node.handlers.contains("plot_zoom") {
                                session.finishPlotUpdates(id: node.id, handler: "plot_zoom_changed")
                                sendZoom("plot_zoom", pinch, proxy: proxy, geometry: geometry)
                            } else {
                                sendZoom("plot_zoom_changed", pinch, proxy: proxy, geometry: geometry)
                            }
                            pinchAnchor = nil
                        }
                )
                .onChange(of: isMagnifying) { _, active in
                    if !active { pinchAnchor = nil }
                }
            }
            .when(selection.isEnabled || node.handlers.contains("plot_tap")) { view in
                view.onTapGesture { location in
                    tapPlot(at: location, proxy: proxy, geometry: geometry)
                }
            }
            .when(selection.usesDragSelection || hasPlotDragHandler) { view in
                view.simultaneousGesture(
                    DragGesture()
                        .updating($previewRange) { drag, preview, _ in
                            guard selection.usesDragSelection,
                                  let positions = dragPositions(drag, proxy: proxy, geometry: geometry) else { return }
                            preview = dragSelection(positions, proxy: proxy, preview: true)
                        }
                        .onChanged { drag in
                            guard node.handlers.contains("plot_drag_changed"),
                                  let positions = dragPositions(drag, proxy: proxy, geometry: geometry) else { return }
                            dispatchPlotGesture(
                                "plot_drag_changed", end: positions.end, start: positions.start, proxy: proxy
                            )
                        }
                        .onEnded { drag in
                            if node.handlers.contains("plot_drag_changed") { session.finishPlotUpdates(id: node.id, handler: "plot_drag_changed") }
                            guard let positions = dragPositions(drag, proxy: proxy, geometry: geometry) else { return }
                            if let value = dragSelection(positions, proxy: proxy, preview: false) { pick(value) }
                            dispatchPlotGesture("plot_drag", end: positions.end, start: positions.start, proxy: proxy)
                        }
                )
            }
        pointHighlights(proxy, geometry: geometry)
        if node.props["tooltip"] != .bool(false), previewRange == nil, let hovered {
            placedTooltip(hovered, proxy: proxy, geometry: geometry)
        }
    }

    private func sendZoom(
        _ name: String, _ pinch: MagnifyGesture.Value, proxy: ChartProxy, geometry: GeometryProxy
    ) {
        guard pinch.magnification.isFinite, pinch.magnification > 0 else { return }
        if pinchAnchor == nil, let local = localPosition(pinch.startLocation, proxy: proxy, geometry: geometry) {
            pinchAnchor = gestureFields(at: local, proxy: proxy)
        }
        guard node.handlers.contains(name), var fields = pinchAnchor else { return }
        fields["scale"] = .number(pinch.magnification)
        let event = AppletEvent(elementID: node.id, name: name, value: .chartGesture(fields))
        if name == "plot_zoom_changed" {
            session.updatePlotGesture(event)
        } else {
            Task { await session.send(event) }
        }
    }

    private var hasPlotDragHandler: Bool {
        node.handlers.contains("plot_drag") || node.handlers.contains("plot_drag_changed")
    }

    private func tapPlot(at location: CGPoint, proxy: ChartProxy, geometry: GeometryProxy) {
        guard viewport(proxy, in: geometry)?.contains(location) == true, let anchor = proxy.plotFrame else {
            return
        }
        switch selection {
        case .axis, .point:
            if let key = key(at: location, proxy: proxy, geometry: geometry) { pick(key) }
        case .range, .brush:
            if picked != nil { pick(.null) }
        case .points:
            if let key = key(at: location, proxy: proxy, geometry: geometry) {
                var keys = pickedPoints
                if let index = keys.firstIndex(of: key) {
                    keys.remove(at: index)
                } else {
                    keys.append(key)
                }
                pick(.chartPoints(keys))
            } else if !pickedPoints.isEmpty {
                pick(.chartPoints([]))
            }
        case .none:
            break
        }
        let frame = geometry[anchor]
        let end = CGPoint(x: location.x - frame.minX, y: location.y - frame.minY)
        dispatchPlotGesture("plot_tap", end: end, start: nil, proxy: proxy)
    }

    private func updateHover(_ phase: HoverPhase, proxy: ChartProxy, geometry: GeometryProxy) {
        var fields: [String: AppletValue]?
        switch phase {
        case .active(let location):
            hovered = key(at: location, proxy: proxy, geometry: geometry)
            if node.handlers.contains("plot_hover"),
               let local = localPosition(location, proxy: proxy, geometry: geometry) {
                fields = gestureFields(at: local, proxy: proxy)
            }
        case .ended:
            hovered = nil
        }
        guard node.handlers.contains("plot_hover") else { return }
        let value = fields.map(AppletValue.chartGesture)
        guard value != lastHoverEvent else { return }
        lastHoverEvent = value
        let event = AppletEvent(elementID: node.id, name: "plot_hover", value: value ?? .null)
        session.updatePlotGesture(event)
    }

    private func localPosition(_ location: CGPoint, proxy: ChartProxy, geometry: GeometryProxy) -> CGPoint? {
        guard viewport(proxy, in: geometry)?.contains(location) == true, let anchor = proxy.plotFrame else {
            return nil
        }
        let frame = geometry[anchor]
        return CGPoint(x: location.x - frame.minX, y: location.y - frame.minY)
    }

    private func dispatchPlotGesture(
        _ name: String, end: CGPoint, start: CGPoint?, proxy: ChartProxy
    ) {
        guard node.handlers.contains(name), var fields = gestureFields(at: end, proxy: proxy) else { return }
        if let start {
            guard let startFields = gestureFields(at: start, proxy: proxy) else { return }
            for (key, value) in startFields { fields["start_" + key] = value }
        }
        let event = AppletEvent(elementID: node.id, name: name, value: .chartGesture(fields))
        if name == "plot_drag_changed" {
            session.updatePlotGesture(event)
        } else {
            Task { await session.send(event) }
        }
    }

    private func gestureFields(at location: CGPoint, proxy: ChartProxy) -> [String: AppletValue]? {
        if isPie {
            return AppletChart.sectorGesture(at: location, in: proxy.plotSize, of: node)
        }
        guard let x = axisValue(at: location, vertical: false, proxy: proxy),
              let y = axisValue(at: location, vertical: true, proxy: proxy) else { return nil }
        return ["x": eventCoordinate(x), "y": eventCoordinate(y)]
    }

    func eventCoordinate(_ coordinate: AppletChartValue) -> AppletValue {
        switch coordinate {
        case .category(let label): .string(label)
        case .date(let date): .number(date.timeIntervalSince1970)
        case .number(let value): .number(value)
        }
    }

    private var pickedPoints: [AppletValue] {
        guard case .chartPoints(let keys) = picked else { return [] }
        return keys
    }

    @ViewBuilder
    private func pointHighlights(_ proxy: ChartProxy, geometry: GeometryProxy) -> some View {
        if selection == .points, !pickedPoints.isEmpty,
           let visible = viewport(proxy, in: geometry), let anchor = proxy.plotFrame {
            let frame = geometry[anchor]
            let rows = AppletChartSelection.rows(at: Set(pickedPoints), in: node, selection: selection)
            Path { path in
                for (_, point) in rows {
                    guard let (horizontal, vertical) = position(of: point, proxy: proxy) else { continue }
                    let center = CGPoint(
                        x: frame.minX + (horizontal.lowerBound + horizontal.upperBound) / 2,
                        y: frame.minY + (vertical.lowerBound + vertical.upperBound) / 2
                    )
                    guard visible.contains(center) else { continue }
                    path.addEllipse(in: CGRect(x: center.x - 6, y: center.y - 6, width: 12, height: 12))
                }
            }
            .stroke(theme.ink, lineWidth: 1.5)
            .mask { Path(visible) }
            .allowsHitTesting(false)
        }
    }

    private func viewport(_ proxy: ChartProxy, in geometry: GeometryProxy) -> CGRect? {
        (proxy.plotContainerFrame ?? proxy.plotFrame).map { geometry[$0] }
    }

    private func key(at location: CGPoint, proxy: ChartProxy, geometry: GeometryProxy) -> AppletValue? {
        guard viewport(proxy, in: geometry)?.contains(location) == true, let anchor = proxy.plotFrame else {
            return nil
        }
        let frame = geometry[anchor]
        let local = CGPoint(x: location.x - frame.minX, y: location.y - frame.minY)
        if isPie { return AppletChart.slice(at: local, in: frame.size, of: node) }
        if selection.usesPointPicking { return nearestPoint(to: local, proxy: proxy) }
        return axisValue(at: local, vertical: picksY, proxy: proxy).flatMap {
            AppletChart.key(nearest: $0, in: node)
        }
    }

    private func nearestPoint(to location: CGPoint, proxy: ChartProxy) -> AppletValue? {
        var nearest: AppletValue?
        var bestDistance: CGFloat = 18
        for mark in AppletChart.plots(in: node) {
            for (index, point) in mark.points.enumerated() {
                guard let (horizontal, vertical) = position(of: point, proxy: proxy) else { continue }
                let nearestX = min(max(location.x, horizontal.lowerBound), horizontal.upperBound)
                let nearestY = min(max(location.y, vertical.lowerBound), vertical.upperBound)
                let distance = hypot(nearestX - location.x, nearestY - location.y)
                guard distance < bestDistance else { continue }
                bestDistance = distance
                nearest = selection.key(for: point, in: mark, at: index)
            }
        }
        return nearest
    }

    private func position(
        of point: AppletChartPoint,
        proxy: ChartProxy
    ) -> (ClosedRange<CGFloat>, ClosedRange<CGFloat>)? {
        guard let xStart = proxy.position(forX: (point.xStart ?? point.x)[keyPath: x]),
              let xEnd = proxy.position(forX: (point.xEnd ?? point.x)[keyPath: x]),
              let yStart = proxy.position(forY: (point.yStart ?? point.y)[keyPath: y]),
              let yEnd = proxy.position(forY: (point.yEnd ?? point.y)[keyPath: y]) else { return nil }
        return (min(xStart, xEnd)...max(xStart, xEnd), min(yStart, yEnd)...max(yStart, yEnd))
    }

    func axisValue(at location: CGPoint, vertical: Bool, proxy: ChartProxy) -> AppletChartValue? {
        switch (vertical ? yAxis : xAxis, vertical) {
        case (.category, false): proxy.value(atX: location.x, as: String.self).map(AppletChartValue.category)
        case (.category, true): proxy.value(atY: location.y, as: String.self).map(AppletChartValue.category)
        case (.number, false): proxy.value(atX: location.x, as: Double.self).map(AppletChartValue.number)
        case (.number, true): proxy.value(atY: location.y, as: Double.self).map(AppletChartValue.number)
        case (.date, false): proxy.value(atX: location.x, as: Date.self).map(AppletChartValue.date)
        case (.date, true): proxy.value(atY: location.y, as: Date.self).map(AppletChartValue.date)
        }
    }

    private func dragPositions(
        _ drag: DragGesture.Value,
        proxy: ChartProxy,
        geometry: GeometryProxy
    ) -> (start: CGPoint, end: CGPoint)? {
        guard let viewport = viewport(proxy, in: geometry), viewport.contains(drag.startLocation),
              let anchor = proxy.plotFrame else { return nil }
        let frame = geometry[anchor]
        let start = CGPoint(x: drag.startLocation.x - frame.minX, y: drag.startLocation.y - frame.minY)
        let end = CGPoint(
            x: min(max(drag.location.x, viewport.minX), viewport.maxX) - frame.minX,
            y: min(max(drag.location.y, viewport.minY), viewport.maxY) - frame.minY
        )
        return (start, end)
    }

    private func dragSelection(
        _ positions: (start: CGPoint, end: CGPoint),
        proxy: ChartProxy,
        preview: Bool
    ) -> AppletValue? {
        switch selection {
        case .range:
            guard let start = axisValue(at: positions.start, vertical: rangeUsesY, proxy: proxy),
                  let end = axisValue(at: positions.end, vertical: rangeUsesY, proxy: proxy) else { return nil }
            return AppletChartSelection.range(from: start, to: end)
        case .brush:
            guard let x = dragBounds(positions, vertical: false, proxy: proxy),
                  let y = dragBounds(positions, vertical: true, proxy: proxy) else { return nil }
            return preview ? .chartBrush(x: x, y: y, points: []) : AppletChartSelection.brush(x: x, y: y, in: node)
        default:
            return nil
        }
    }

    private func dragBounds(
        _ positions: (start: CGPoint, end: CGPoint),
        vertical: Bool,
        proxy: ChartProxy
    ) -> ClosedRange<Double>? {
        guard let start = axisValue(at: positions.start, vertical: vertical, proxy: proxy),
              let end = axisValue(at: positions.end, vertical: vertical, proxy: proxy) else { return nil }
        return AppletChartSelection.interval(from: start, to: end)
    }

    @ViewBuilder
    private func rangeHighlight(_ proxy: ChartProxy, geometry: GeometryProxy) -> some View {
        if let rect = rangeRect(proxy, geometry: geometry), !rect.isNull {
            Path(rect).fill(palette[0].opacity(0.16)).allowsHitTesting(false)
        }
    }

    private func rangeRect(_ proxy: ChartProxy, geometry: GeometryProxy) -> CGRect? {
        guard let visible = viewport(proxy, in: geometry), let anchor = proxy.plotFrame else { return nil }
        let frame = geometry[anchor]
        let horizontal: ClosedRange<CGFloat>
        let vertical: ClosedRange<CGFloat>
        switch previewRange ?? picked {
        case .chartBrush(let x, let y, _) where selection == .brush:
            guard let x = pixels(x, vertical: false, proxy: proxy),
                  let y = pixels(y, vertical: true, proxy: proxy) else { return nil }
            horizontal = x
            vertical = y
        case .chartRange(let lower, let upper) where selection == .range:
            guard let span = pixels(lower...upper, vertical: rangeUsesY, proxy: proxy) else { return nil }
            horizontal = rangeUsesY ? (visible.minX - frame.minX)...(visible.maxX - frame.minX) : span
            vertical = rangeUsesY ? span : (visible.minY - frame.minY)...(visible.maxY - frame.minY)
        default:
            return nil
        }
        return CGRect(
            x: frame.minX + horizontal.lowerBound,
            y: frame.minY + vertical.lowerBound,
            width: horizontal.upperBound - horizontal.lowerBound,
            height: vertical.upperBound - vertical.lowerBound
        ).intersection(visible)
    }

    private func pixels(
        _ bounds: ClosedRange<Double>,
        vertical: Bool,
        proxy: ChartProxy
    ) -> ClosedRange<CGFloat>? {
        let axis = vertical ? yAxis : xAxis
        func position(_ value: Double) -> CGFloat? {
            let coordinate: AppletChartValue = axis == .date
                ? .date(Date(timeIntervalSince1970: value))
                : .number(value)
            return vertical
                ? proxy.position(forY: coordinate[keyPath: y])
                : proxy.position(forX: coordinate[keyPath: x])
        }
        guard let first = position(bounds.lowerBound), let last = position(bounds.upperBound) else { return nil }
        return min(first, last)...max(first, last)
    }

    /// The values under the pointer, beside what they belong to: right of it, or left when
    /// that would run out of room. A pie keeps them in its corner.
    private func placedTooltip(_ key: AppletValue, proxy: ChartProxy, geometry: GeometryProxy) -> some View {
        let frame = proxy.plotFrame.map { geometry[$0] } ?? .zero
        let anchor = isPie ? nil : AppletChartSelection.rows(at: key, in: node).first?.point
        var span: ClosedRange<CGFloat> = 0...0
        var top = frame.minY + 6
        if let anchor, selection.usesPointPicking, let (horizontal, vertical) = position(of: anchor, proxy: proxy) {
            top = frame.minY + (vertical.lowerBound + vertical.upperBound) / 2
            span = horizontal
        } else if let anchor, picksY {
            // Horizontal bars: at the far end of the row, clear of the names on the left.
            let value = anchor.y[keyPath: y]
            top = frame.minY + (proxy.positionRange(forY: value)?.lowerBound ?? proxy.position(forY: value) ?? 0)
            span = frame.width...frame.width
        } else if let anchor {
            let value = anchor.x[keyPath: x]
            span = proxy.positionRange(forX: value) ?? proxy.position(forX: value).map { $0...$0 } ?? span
        }
        let flips = frame.minX + span.upperBound > geometry.size.width * 0.55
        // It takes no room of its own: laid out over the chart it would come between the pointer
        // and the hover area, which would then see the pointer leave.
        return tooltip(key)
            .frame(width: 0, height: 0, alignment: flips ? .topTrailing : .topLeading)
            .offset(
                x: frame.minX + (flips ? span.lowerBound - 8 : span.upperBound + 8),
                y: max(0, min(top, geometry.size.height - 40))
            )
            .allowsHitTesting(false)
    }

    private func tooltip(_ key: AppletValue) -> some View {
        // An area and the line along its edge plot the same value: say it once.
        var seen = Set<String>()
        let rows = AppletChartSelection.rows(at: key, in: node).filter { row in
            let series = AppletChart.series(of: row.point, in: row.mark) ?? ""
            return seen.insert(series + "\u{1F}" + (row.point.tooltip ?? valueText(row.point))).inserted
        }
        return VStack(alignment: .leading, spacing: 3) {
            Text(key.text).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(theme.ink)
            ForEach(Array(rows.prefix(10).enumerated()), id: \.offset) { _, row in
                HStack(spacing: 5) {
                    Circle().fill(color(of: row.point, in: row.mark)).frame(width: 6, height: 6)
                    if !isPie, let name = AppletChart.series(of: row.point, in: row.mark) {
                        Text(name).foregroundStyle(theme.ink2)
                    }
                    Spacer(minLength: 6)
                    Text(row.point.tooltip ?? valueText(row.point)).foregroundStyle(theme.ink).monospacedDigit()
                }
            }
            if rows.count > 10 {
                Text("and \(rows.count - 10) more").foregroundStyle(theme.ink3)
            }
        }
        .font(.system(size: 10.5))
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(theme.line, lineWidth: 0.5))
        .fixedSize()
    }
}
