import Charts
import SwiftUI

extension AppletChartPlot {
    @ViewBuilder
    func presentationOverlay(_ proxy: ChartProxy, geometry: GeometryProxy) -> some View {
        let presentation = node.chartPresentation
        if let plotAnchor = proxy.plotFrame,
           let visibleAnchor = proxy.plotContainerFrame ?? proxy.plotFrame,
           !presentation.annotations.isEmpty || !presentation.overlays.isEmpty {
            let frame = geometry[plotAnchor]
            let visible = geometry[visibleAnchor]
            let origin = CGPoint(x: frame.minX - visible.minX, y: frame.minY - visible.minY)
            ZStack(alignment: .topLeading) {
                ForEach(presentation.overlays.indices, id: \.self) { index in
                    let overlay = presentation.overlays[index]
                    let path = overlayPath(overlay, proxy: proxy, origin: origin, size: visible.size)
                    let color = theme.appletColor(overlay.color) ?? theme.ink3
                    let fill = theme.appletColor(overlay.fill)
                    Group {
                        if overlay.kind == .point {
                            path.fill(fill ?? color).opacity(overlay.opacity)
                        } else {
                            if let fill, overlay.kind == .rectangle {
                                path.fill(fill).opacity(overlay.opacity)
                            }
                            path.stroke(color, style: StrokeStyle(
                                lineWidth: overlay.width,
                                dash: overlay.dashed ? [4, 3] : []
                            ))
                            .opacity(overlay.opacity)
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                ForEach(presentation.annotations.indices, id: \.self) { index in
                    anchoredLabel(presentation.annotations[index], proxy: proxy, origin: origin, size: visible.size)
                }
            }
            .frame(width: visible.width, height: visible.height)
            .clipped()
            .position(x: visible.midX, y: visible.midY)
        }
    }

    @ViewBuilder
    private func anchoredLabel(
        _ annotation: AppletChartPresentation.Annotation,
        proxy: ChartProxy,
        origin: CGPoint,
        size: CGSize
    ) -> some View {
        if let horizontal = proxy.position(forX: annotation.x[keyPath: x]),
           let vertical = proxy.position(forY: annotation.y[keyPath: y]) {
            let anchor = CGPoint(x: origin.x + horizontal, y: origin.y + vertical)
            if CGRect(origin: .zero, size: size).contains(anchor) {
                let placement = placement(annotation.position, spacing: annotation.spacing)
                callout(annotation)
                    .frame(width: 0, height: 0, alignment: placement.alignment)
                    .position(x: anchor.x + placement.offset.width, y: anchor.y + placement.offset.height)
            }
        }
    }

    @ViewBuilder
    private func callout(_ annotation: AppletChartPresentation.Annotation) -> some View {
        if let content = annotation.content {
            AppletNodeView(node: content, session: session).fixedSize()
        } else {
            AppletChartPresentationLabel(label: annotation.label, isCallout: true)
                .allowsHitTesting(false)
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

    private func overlayPath(
        _ overlay: AppletChartPresentation.Overlay,
        proxy: ChartProxy,
        origin: CGPoint,
        size: CGSize
    ) -> Path {
        let horizontal = overlay.x.flatMap { proxy.position(forX: $0[keyPath: x]) }.map { $0 + origin.x }
        let vertical = overlay.y.flatMap { proxy.position(forY: $0[keyPath: y]) }.map { $0 + origin.y }
        if overlay.kind == .crosshair {
            return Path { path in
                if let horizontal, horizontal.isFinite {
                    path.move(to: CGPoint(x: horizontal, y: 0))
                    path.addLine(to: CGPoint(x: horizontal, y: size.height))
                }
                if let vertical, vertical.isFinite {
                    path.move(to: CGPoint(x: 0, y: vertical))
                    path.addLine(to: CGPoint(x: size.width, y: vertical))
                }
            }
        }
        guard let horizontal, horizontal.isFinite, let vertical, vertical.isFinite else { return Path() }
        if overlay.kind == .point {
            let radius = overlay.size / 2
            return Path(ellipseIn: CGRect(x: horizontal - radius, y: vertical - radius,
                                         width: overlay.size, height: overlay.size))
        }
        guard let xEnd = overlay.xEnd.flatMap({ proxy.position(forX: $0[keyPath: x]) }),
              let yEnd = overlay.yEnd.flatMap({ proxy.position(forY: $0[keyPath: y]) }),
              xEnd.isFinite, yEnd.isFinite else { return Path() }
        let end = CGPoint(x: origin.x + xEnd, y: origin.y + yEnd)
        if overlay.kind == .rectangle {
            return Path(CGRect(x: min(horizontal, end.x), y: min(vertical, end.y),
                               width: abs(horizontal - end.x), height: abs(vertical - end.y)))
        }
        return Path { path in
            path.move(to: CGPoint(x: horizontal, y: vertical))
            path.addLine(to: end)
        }
    }
}
