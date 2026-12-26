import Charts
import SwiftUI

@available(macOS 26, *)
struct AppletChart3DProjectedView: View {
    private struct CameraAngles: Equatable {
        var azimuth: Double
        var inclination: Double
    }

    let node: AppletNode
    let session: AppletSession
    @Environment(\.appletTheme) var theme
    @GestureState private var brush: CGRect?
    @GestureState private var orbit: CameraAngles?
    @State private var localAngles: CameraAngles?
    @State private var hovered: AppletChart3DProjectedMark.Hit?
    @State private var isOrbiting: Bool?

    private var data: AppletChart3DData { AppletChart3DData(node: node) }
    private var camera: AppletChartCamera { AppletChartCamera(node) }
    private var selection: AppletChartSelection { AppletChartSelection(node) }

    var body: some View {
        GeometryReader { proxy in
            let scene = geometry(size: proxy.size)
            let marks = scene.marks(selection: selection)
            ZStack(alignment: .topLeading) {
                hitCanvas(marks, projection: scene.projection)
                axisLabels(scene.projection)
                callouts(scene.projection)
                tooltip
            }
            .clipped()
        }
        .onChange(of: camera.initial) { _, _ in localAngles = nil }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(node.string("label") ?? "3D chart")
    }

    private func hitCanvas(
        _ marks: [AppletChart3DProjectedMark],
        projection: AppletChart3DProjection
    ) -> some View {
        let picked = pickedKeys
        let emphasized = brush.map { Set(AppletChart3DProjectedMark.keys(in: $0, marks: marks)) } ?? picked
        return Canvas { context, _ in
            drawAxes(context, projection: projection)
            if let brush {
                context.fill(Path(brush), with: .color(theme.ink2.opacity(0.10)))
                context.stroke(Path(brush), with: .color(theme.ink2), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            for mark in marks.sorted(by: { $0.depth < $1.depth }) {
                if let lineWidth = mark.lineWidth {
                    context.stroke(mark.path, with: .color(mark.color), lineWidth: lineWidth)
                } else {
                    context.fill(mark.path, with: .color(mark.color))
                }
                if let key = mark.key, emphasized.contains(key) || key == hovered?.key {
                    let highlight = mark.point.map {
                        AppletChart3DProjectedMark.disc($0, radius: mark.hitRadius + 2.5)
                    } ?? mark.path
                    context.stroke(highlight, with: .color(theme.ink), lineWidth: 1.5)
                }
            }
            for point in surfaceHighlights(emphasized, marks: marks, projection: projection) {
                let highlight = AppletChart3DProjectedMark.disc(point, radius: 5)
                context.stroke(highlight, with: .color(theme.ink), lineWidth: 1.5)
            }
        }
        .contentShape(Rectangle())
        .accessibilityChildren { AppletChart3DAccessibilityRows(data: data) }
        .when(selection.isEnabled) { view in
            view.onTapGesture { location in
                pick(AppletChart3DProjectedMark.hit(at: location, marks: marks, projection: projection)?.key)
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    hovered = AppletChart3DProjectedMark.hit(at: location, marks: marks, projection: projection)
                case .ended: hovered = nil
                }
            }
        }
        .when(selection == .brush || camera.isInteractive) { view in
            view.gesture(drag(marks: marks, size: projection.size))
        }
    }

    private func surfaceHighlights(
        _ selected: Set<AppletValue>,
        marks: [AppletChart3DProjectedMark],
        projection: AppletChart3DProjection
    ) -> [CGPoint] {
        var keys = selected
        if let hovered { keys.insert(hovered.key) }
        guard !keys.isEmpty else { return [] }
        let surfaces = Set(marks.compactMap(\.surfaceID))
        return keys.compactMap { key in
            guard case let .chartPoint(mark, _, x, y, z?) = key, surfaces.contains(mark),
                  let unit = projection.normalized(SIMD3(x.number, y.number, z.number)) else { return nil }
            return projection.project(unit).point
        }
    }

    private func geometry(size: CGSize) -> AppletChart3DProjectedGeometry {
        let angles = orbit ?? cameraAngles
        let axes = ["x", "y", "z"]
        let projection = AppletChart3DProjection(
            domains: axes.map(data.domain),
            scales: axes.map { AppletChartAxisOptions(chart: node, name: $0).numericScale },
            size: size,
            azimuth: angles.azimuth,
            inclination: angles.inclination,
            isPerspective: node.string("camera_projection") != "orthographic"
        )
        return AppletChart3DProjectedGeometry(data: data, theme: theme, projection: projection)
    }

    private var cameraAngles: CameraAngles {
        let defaultPose = Chart3DPose.default
        let stored = camera.poseID.flatMap { session.values[$0] }
        let value = stored ?? camera.initial
        if camera.poseID == nil, let localAngles { return localAngles }
        guard case let .chartPose(azimuth, inclination) = value else {
            return CameraAngles(azimuth: defaultPose.azimuth.degrees, inclination: defaultPose.inclination.degrees)
        }
        return CameraAngles(azimuth: azimuth, inclination: inclination)
    }

    private func pick(_ key: AppletValue?) {
        switch selection {
        case .point:
            session.setValue(key ?? .null, for: node)
        case .brush:
            session.setValue(.chartPoints([]), for: node)
        case .points:
            guard let key else {
                session.setValue(.chartPoints([]), for: node)
                return
            }
            guard case .chartPoints(var keys) = session.value(for: node) else {
                session.setValue(.chartPoints([key]), for: node)
                return
            }
            if let index = keys.firstIndex(of: key) {
                keys.remove(at: index)
            } else {
                keys.append(key)
            }
            session.setValue(.chartPoints(keys), for: node)
        default:
            break
        }
    }

    private var pickedKeys: Set<AppletValue> {
        guard selection.isEnabled else { return [] }
        switch session.value(for: node) {
        case .chartPoints(let keys): return Set(keys)
        case .null: return []
        case let key: return [key]
        }
    }

    private func drag(marks: [AppletChart3DProjectedMark], size: CGSize) -> some Gesture {
        DragGesture()
            .updating($brush) { drag, preview, _ in
                if selection == .brush, !shouldOrbit { preview = region(drag, size: size) }
            }
            .updating($orbit) { drag, preview, _ in
                if shouldOrbit { preview = rotated(by: drag.translation) }
            }
            .onChanged { _ in
                if isOrbiting == nil { isOrbiting = shouldOrbit }
            }
            .onEnded { drag in
                defer { isOrbiting = nil }
                if shouldOrbit {
                    let angles = rotated(by: drag.translation)
                    if let id = camera.poseID {
                        session.setChartCameraPose(
                            .chartPose(azimuth: angles.azimuth, inclination: angles.inclination),
                            id: id
                        )
                    } else {
                        localAngles = angles
                    }
                } else if selection == .brush {
                    let keys = AppletChart3DProjectedMark.keys(in: region(drag, size: size), marks: marks)
                    session.setValue(.chartPoints(keys), for: node)
                }
            }
    }

    private var shouldOrbit: Bool {
        isOrbiting ?? (camera.isInteractive && (selection != .brush || isOptionKeyDown))
    }

    /// Option turns a brush drag into an orbit. A touch has no such key, so there the brush keeps the drag.
    private var isOptionKeyDown: Bool {
        #if os(macOS)
        NSEvent.modifierFlags.contains(.option)
        #else
        false
        #endif
    }

    private func rotated(by translation: CGSize) -> CameraAngles {
        let current = cameraAngles
        return CameraAngles(
            azimuth: (current.azimuth - translation.width * 0.6).truncatingRemainder(dividingBy: 360),
            inclination: min(89.9, max(-89.9, current.inclination + translation.height * 0.6))
        )
    }

    private func region(_ drag: DragGesture.Value, size: CGSize) -> CGRect {
        let start = drag.startLocation
        let x = min(max(drag.location.x, 0), size.width)
        let y = min(max(drag.location.y, 0), size.height)
        return CGRect(x: min(x, start.x), y: min(y, start.y), width: abs(x - start.x), height: abs(y - start.y))
    }

    @ViewBuilder
    private var tooltip: some View {
        if selection.isEnabled, node.props["tooltip"] != .bool(false), brush == nil, orbit == nil, let hovered {
            AppletChartPresentationLabel(label: .init(text: hovered.tooltip), isCallout: true)
                .frame(width: 0, height: 0, alignment: .topLeading)
                .position(x: hovered.point.x + 8, y: hovered.point.y + 8)
                .allowsHitTesting(false)
        }
    }
}
