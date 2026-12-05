import Charts
import Spatial
import SwiftUI

@available(macOS 26, *)
struct AppletChartCameraModifier: ViewModifier {
    let node: AppletNode
    let session: AppletSession

    @State private var localPose: Chart3DPose?

    func body(content: Content) -> some View {
        let options = AppletChartCamera(node)
        let initial = AppletChartCamera.nativePose(options.initial) ?? .default
        let projected = content.chart3DCameraProjection(projection)
        if options.isInteractive {
            projected.chart3DPose(binding(id: options.poseID, initial: initial))
                .onChange(of: initial) { _, _ in localPose = nil }
        } else {
            projected.chart3DPose(pose(id: options.poseID, initial: initial))
        }
    }

    private var projection: Chart3DCameraProjection {
        switch node.string("camera_projection") {
        case "orthographic": .orthographic
        case "perspective": .perspective
        default: .automatic
        }
    }

    private func pose(id: String?, initial: Chart3DPose) -> Chart3DPose {
        if let id {
            return session.values[id].flatMap(AppletChartCamera.nativePose) ?? initial
        }
        return localPose ?? initial
    }

    private func binding(id: String?, initial: Chart3DPose) -> Binding<Chart3DPose> {
        Binding {
            pose(id: id, initial: initial)
        } set: { updated in
            if let id {
                let value = AppletValue.chartPose(
                    azimuth: updated.azimuth.degrees,
                    inclination: updated.inclination.degrees
                )
                session.setChartCameraPose(value, id: id)
            } else {
                localPose = updated
            }
        }
    }
}
