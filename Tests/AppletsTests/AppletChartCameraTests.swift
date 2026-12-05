import AppKit
import SwiftUI
import Testing
@testable import Applets

@MainActor
struct AppletChartCameraTests {
    @Test
    func cameraPoseRoundTripsAndNativeChangesWaitForTheNextRender() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              local pose = ui.get("pose")
              return ui.vstack{
                ui.chart{id = "chart", dimension = 3, camera_pose_id = "pose",
                  camera_projection = "orthographic", camera_azimuth = 20, camera_inclination = 30,
                  ui.point{ shape_by = "geometry", symbol_rotation_y = 45,
                    data = {{x = 0, y = 0, z = 0, geometry = "cone"}} },
                },
                ui.text{ id = "pose_text", pose and string.format("%d/%d", pose.azimuth, pose.inclination) or "initial" },
                ui.button{ id = "reset", "Reset", on_tap = function()
                  ui.set("pose", {azimuth = 45, inclination = 15})
                end },
              }
            end
            """, to: "Camera.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        defer { session.stop() }

        let chart = try #require(session.node("chart"), "\(session.problem?.message ?? "")")
        #expect(AppletChartCamera(chart).isInteractive)
        #expect(chart.string("camera_projection") == "orthographic")
        #expect(chart.children.first?.points.first?.shape == "cone")
        #expect(session.values["pose"] == .chartPose(azimuth: 20, inclination: 30))

        session.setChartCameraPose(.chartPose(azimuth: 90, inclination: 60), id: "pose")
        #expect(session.node("pose_text")?.string("label") == "initial")
        await session.send(nil)
        #expect(session.node("pose_text")?.string("label") == "90/60")

        await session.send(AppletEvent(elementID: "reset", name: "tap"))
        #expect(session.problem == nil)
        #expect(session.values["pose"] == .chartPose(azimuth: 45, inclination: 15))
        #expect(session.node("pose_text")?.string("label") == "45/15")
    }

    @Test
    func cameraBindingIDMustBeUnique() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.vstack{
                ui.text{ id = "pose", "Pose" },
                ui.chart{ dimension = 3, camera_pose_id = "pose" },
              }
            end
            """, to: "DuplicateCameraID.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        defer { session.stop() }

        #expect(session.problem?.kind == .render)
        #expect(session.problem?.message.contains("camera pose id 'pose' is already in use") == true)
    }
}

@MainActor
private final class ChartCameraTestWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

extension AppletChartCameraTests {
    @Test
    @available(macOS 26, *)
    func hostedChartDragRotatesTheNativeCamera() async throws {
        guard AppletChart3DView.hasMetalDevice else { return }
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.chart{ dimension = 3, camera_pose_id = "pose", height = 300,
                camera_projection = "perspective",
                ui.surface{ x_min = -2, x_max = 2, z_min = -2, z_max = 2,
                  fn = function(x, z) return x * z end, samples = 8, surface_style = "height",
                  surface_low_color = "#253E78", surface_high_color = "#F5AE42", roughness = 0.6,
                },
                ui.point{ shape = "cone", symbol_rotation_y = 45,
                  data = {{x = 0, y = 1, z = 0}} },
              }
            end
            """, to: "NativeCamera.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        defer { session.stop() }
        let chart = try #require(session.tree, "\(session.problem?.message ?? "")")
        let initialPose = try #require(session.values["pose"])

        let window = ChartCameraTestWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 300),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: AppletChartView(node: chart, session: session).frame(height: 300))
        window.contentView = hosting
        window.orderBack(nil)
        defer { window.close() }
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(150))

        try mouse(.leftMouseDown, x: 180, y: 145, window: window)
        try mouse(.leftMouseDragged, x: 215, y: 150, window: window)
        try mouse(.leftMouseDragged, x: 270, y: 175, window: window)
        try mouse(.leftMouseUp, x: 270, y: 175, window: window)
        for _ in 0..<20 {
            if session.values["pose"] != initialPose { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(session.values["pose"] != initialPose)
    }

    private func mouse(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat, window: NSWindow) throws {
        let event = try #require(NSEvent.mouseEvent(
            with: type,
            location: CGPoint(x: x, y: y),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: type == .leftMouseUp ? 0 : 1
        ))
        window.sendEvent(event)
    }
}
