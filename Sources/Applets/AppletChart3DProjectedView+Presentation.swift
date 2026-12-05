import SwiftUI

@available(macOS 26, *)
extension AppletChart3DProjectedView {
    private struct Tick: Identifiable {
        let coordinate: AppletChartValue
        let unit: Double
        let design: AppletChartPresentation.Tick?
        var id: AppletChartValue { coordinate }
    }

    func drawAxes(_ context: GraphicsContext, projection: AppletChart3DProjection) {
        for (index, name) in ["x", "y", "z"].enumerated() {
            let options = AppletChartAxisOptions(chart: node, name: name)
            guard options.isVisible else { continue }
            let domain = projection.domains[index]
            let corner = axisCorner(index, projection: projection)
            var end = corner
            end[index] = 0.5
            stroke([corner, end], context, projection: projection, color: theme.ink3)
            for tick in ticks(options, axis: index, projection: projection) {
                let tint = theme.appletColor(tick.design?.color)
                var anchor = corner
                anchor[index] = tick.unit
                if tick.design?.showsGrid ?? (options.showsGrid && options.grid == nil) {
                    gridLine(anchor, axis: index, context, projection: projection, color: tint ?? theme.line)
                }
                if tick.design?.showsTick != false {
                    let start = projection.project(anchor).point
                    let end = offset(start, from: projection.project(.zero).point, distance: 4)
                    context.stroke(AppletChart3DProjectedMark.path([start, end]), with: .color(tint ?? theme.ink3))
                }
            }
            for coordinate in options.grid ?? [] {
                guard domain.contains(coordinate.number) else { continue }
                var anchor = corner
                anchor[index] = projection.normalize(coordinate.number, on: index)
                gridLine(anchor, axis: index, context, projection: projection, color: theme.line)
            }
        }
    }

    @ViewBuilder
    func axisLabels(_ projection: AppletChart3DProjection) -> some View {
        ForEach(Array(["x", "y", "z"].enumerated()), id: \.offset) { index, name in
            let options = AppletChartAxisOptions(chart: node, name: name)
            if options.isVisible {
                let corner = axisCorner(index, projection: projection)
                let center = projection.project(.zero).point
                projectedLabels(options, axis: index, corner: corner, projection: projection)
                let point = axisPoint(0.0, corner: corner, axis: index, projection: projection)
                Text(node.string(name + "_label") ?? name)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.ink2)
                    .position(offset(point, from: center, distance: 28))
            }
        }
        .allowsHitTesting(false)
    }

    private func projectedLabels(
        _ options: AppletChartAxisOptions,
        axis: Int,
        corner: SIMD3<Double>,
        projection: AppletChart3DProjection
    ) -> some View {
        let grid = ticks(options, axis: axis, projection: projection)
        let center = projection.project(.zero).point
        let positions = grid.map { tick in
            offset(axisPoint(tick.unit, corner: corner, axis: axis, projection: projection), from: center, distance: 13)
        }
        let collision = node.string(options.name + "_label_collision")
        return AppletChartProjectedLabels(
            positions: positions,
            size: projection.size,
            isVertical: options.projectedLabelRotation != 0,
            avoidsCollisions: collision == "automatic" || collision == "greedy",
            truncates: collision == "truncate"
        ) {
            ForEach(grid) { tick in
                let label = tick.design?.label ?? .init()
                AppletChartPresentationLabel(
                    label: label.isEmpty ? .init(text: options.label(tick.coordinate), content: nil) : label,
                    color: theme.appletColor(tick.design?.color),
                    truncates: collision == "truncate"
                )
                .rotationEffect(.degrees(options.projectedLabelRotation))
            }
        }
    }

    private func axisPoint(
        _ position: Double,
        corner: SIMD3<Double>,
        axis: Int,
        projection: AppletChart3DProjection
    ) -> CGPoint {
        var anchor = corner
        anchor[axis] = position
        return projection.project(anchor).point
    }

    private func axisCorner(_ axis: Int, projection: AppletChart3DProjection) -> SIMD3<Double> {
        let eye = projection.project(SIMD3(0, 0, 0.5)).depth >= 0 ? 0.5 : -0.5
        let side = projection.project(SIMD3(0.5, 0, 0)).depth >= 0 ? 0.5 : -0.5
        return switch axis {
        case 0: SIMD3(-0.5, -0.5, eye)
        case 1: SIMD3(-side, -0.5, -eye)
        default: SIMD3(side, -0.5, -0.5)
        }
    }

    private func ticks(
        _ options: AppletChartAxisOptions,
        axis: Int,
        projection: AppletChart3DProjection
    ) -> [Tick] {
        let domain = projection.domains[axis]
        let values = options.resolvedTicks(in: domain) ?? (0...4).map { index in
            .number(projection.source(at: Double(index) / 4 - 0.5, on: axis))
        }
        var seen = Set<AppletChartValue>()
        return values.compactMap { coordinate in
            guard domain.contains(coordinate.number), seen.insert(coordinate).inserted else { return nil }
            return Tick(
                coordinate: coordinate,
                unit: projection.normalize(coordinate.number, on: axis),
                design: node.chartPresentation.ticks[options.name]?[coordinate]
            )
        }
    }

    private func gridLine(
        _ anchor: SIMD3<Double>,
        axis: Int,
        _ context: GraphicsContext,
        projection: AppletChart3DProjection,
        color: Color
    ) {
        for direction in 0..<3 where direction != axis {
            var end = anchor
            end[direction] = -anchor[direction]
            stroke([anchor, end], context, projection: projection, color: color)
        }
    }

    private func stroke(
        _ points: [SIMD3<Double>],
        _ context: GraphicsContext,
        projection: AppletChart3DProjection,
        color: Color
    ) {
        let path = AppletChart3DProjectedMark.path(points.map { projection.project($0).point })
        context.stroke(path, with: .color(color), lineWidth: 0.75)
    }

    private func offset(_ point: CGPoint, from center: CGPoint, distance: CGFloat) -> CGPoint {
        let x = point.x - center.x
        let y = point.y - center.y
        let length = max(1, hypot(x, y))
        return CGPoint(x: point.x + x / length * distance, y: point.y + y / length * distance)
    }

    @ViewBuilder
    func callouts(_ projection: AppletChart3DProjection) -> some View {
        ForEach(Array(node.chartPresentation.annotations.enumerated()), id: \.offset) { _, note in
            if let z = note.z,
               let unit = projection.normalized(SIMD3(note.x.number, note.y.number, z.number)) {
                let anchor = projection.project(unit).point
                let placement = placement(note.position, spacing: note.spacing)
                Group {
                    if let content = note.content {
                        AppletNodeView(node: content, session: session).fixedSize()
                    } else {
                        AppletChartPresentationLabel(label: note.label, isCallout: true)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: 0, height: 0, alignment: placement.alignment)
                .position(x: anchor.x + placement.offset.width, y: anchor.y + placement.offset.height)
            }
        }
    }

    private func placement(
        _ position: AppletChartPresentation.Annotation.Position,
        spacing: Double
    ) -> (alignment: Alignment, offset: CGSize) {
        switch position {
        case .top: (.bottom, CGSize(width: 0, height: -spacing))
        case .bottom: (.top, CGSize(width: 0, height: spacing))
        case .leading: (.trailing, CGSize(width: -spacing, height: 0))
        case .trailing: (.leading, CGSize(width: spacing, height: 0))
        case .center: (.center, .zero)
        }
    }
}
