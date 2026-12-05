import AppKit
import SwiftUI
import Testing
@testable import Applets

@MainActor
private final class Chart3DSelectionTestWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

@MainActor
struct AppletChart3DSelectionTests {
    @Test(arguments: [0.0, 60.0])
    @available(macOS 26, *)
    func hostedPickingMatchesRenderedPoint(azimuth: Double) async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.chart{
                id="chart", dimension=3, height=240, selection="point",
                camera_azimuth=\(azimuth), camera_inclination=25, camera_projection="orthographic",
                x_min=0, x_max=10, y_min=0, y_max=10, z_min=0, z_max=10,
                x_axis=false, y_axis=false, z_axis=false,
                annotations={{x=8,y=5,z=6,label="Point",position="top"}},
                on_change=function(point)
                  assert(point.mark=="dots" and point.row==2 and point.z==6)
                  ui.set("chart", point)
                  print("picked 3D")
                end,
                ui.point{id="dots",data={{x=2,y=3,z=2},{x=8,y=5,z=6}}},
              }
            end
            """, to: "Point3D.lua")
        let session = AppletSession(script: script, files: folder.url)
        defer { session.stop() }
        await session.reload()
        let chart = try #require(session.tree, "\(session.problem?.message ?? "")")
        let window = try await host(chart, session: session)
        defer { window.close() }

        let projection = AppletChart3DProjection(
            domains: [0...10, 0...10, 0...10],
            scales: [.linear, .linear, .linear],
            size: CGSize(width: 320, height: 240),
            azimuth: azimuth,
            inclination: 25,
            isPerspective: false
        )
        let normalized = try #require(projection.normalized(SIMD3(8, 5, 6)))
        let location = projection.project(normalized).point
        try mouse(.leftMouseDown, screenPoint: location, in: window)
        try mouse(.leftMouseUp, screenPoint: location, in: window)
        #expect(session.values["chart"] == .chartPoint(
            mark: "dots", row: 1, x: .number(8), y: .number(5), z: .number(6)
        ))
        try await waitForLog("picked 3D", session: session)
    }

    @Test
    @available(macOS 26, *)
    func hostedRegionBrushRoundTripsKeysAndDepth() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.chart{
                id="chart", dimension=3, height=240, selection="brush", value={"initial"},
                camera_pose="front", camera_projection="orthographic",
                x_min=0, x_max=10, y_min=0, y_max=10, z_min=0, z_max=10,
                x_axis=false, y_axis=false, z_axis=false,
                z_ticks={0,{value=5,label="Middle",grid=false}}, z_grid={2}, z_format="decimal",
                on_change=function(points)
                  assert(#points==3 and points[1]=="center")
                  assert(points[2].row==1 and points[2].z==2)
                  assert(points[3].row==2 and points[3].z==8)
                  ui.set("chart", points)
                  print("brushed 3D")
                end,
                ui.point{key="tag",data={{x=5,y=5,z=5,tag="center"},{x=10,y=10,z=10,tag="outside"}}},
                ui.point{id="stack",data={{x=5,y=5,z=2},{x=5,y=5,z=8}}},
              }
            end
            """, to: "Brush3D.lua")
        let session = AppletSession(script: script, files: folder.url)
        defer { session.stop() }
        await session.reload()
        let chart = try #require(session.tree, "\(session.problem?.message ?? "")")
        let axis = AppletChartAxisOptions(chart: chart, name: "z")
        #expect(axis.ticks == [.number(0), .number(5)])
        #expect(axis.grid == [.number(2)])
        #expect(axis.format == "decimal")
        #expect(chart.chartPresentation.ticks["z"]?[.number(5)]?.label.text == "Middle")

        let window = try await host(chart, session: session)
        defer { window.close() }
        #expect(session.values["chart"] == .chartPoints([.string("initial")]))
        try mouse(.leftMouseDown, screenPoint: CGPoint(x: 125, y: 95), in: window)
        try mouse(.leftMouseDragged, screenPoint: CGPoint(x: 148, y: 108), in: window)
        try mouse(.leftMouseDragged, screenPoint: CGPoint(x: 183, y: 142), in: window)
        try mouse(.leftMouseUp, screenPoint: CGPoint(x: 183, y: 142), in: window)
        #expect(session.values["chart"] == .chartPoints([
            .string("center"),
            .chartPoint(mark: "stack", row: 0, x: .number(5), y: .number(5), z: .number(2)),
            .chartPoint(mark: "stack", row: 1, x: .number(5), y: .number(5), z: .number(8)),
        ]))
        try await waitForLog("brushed 3D", session: session)
    }

    @Test
    @available(macOS 26, *)
    func overlappingPointsPickTheFrontmostRowButBrushBoth() throws {
        let front = AppletChart3DProjectedMark(
            path: Path(), depth: 0.3, color: .blue, point: CGPoint(x: 30, y: 30), hitRadius: 9, key: .string("front")
        )
        let rear = AppletChart3DProjectedMark(
            path: Path(), depth: -0.3, color: .red, point: CGPoint(x: 30, y: 30), hitRadius: 9, key: .string("rear")
        )
        let marks = [front, rear]
        let hit = AppletChart3DProjectedMark.hit(
            at: CGPoint(x: 30, y: 30),
            marks: marks,
            projection: pickingProjection()
        )
        #expect(hit?.key == .string("front"))
        #expect(AppletChart3DProjectedMark.keys(in: CGRect(x: 10, y: 10, width: 40, height: 40), marks: marks) == [
            .string("front"), .string("rear"),
        ])
    }

    @Test(arguments: [false, true])
    @available(macOS 26, *)
    func surfacePickRecoversSourceCoordinates(isPerspective: Bool) throws {
        var mark = AppletNode(id: "surface", kind: .surface)
        mark.points = [0.0, 10.0].flatMap { x in
            [0.0, 10.0].map { z in AppletChartPoint(x: .number(x), y: .number(2 + x / 2), z: .number(z)) }
        }
        let projection = pickingProjection(inclination: 30, isPerspective: isPerspective)
        let geometry = AppletChart3DProjectedGeometry(
            data: AppletChart3DData(node: AppletNode(id: "chart", kind: .chart)),
            theme: AppletTheme(),
            projection: projection
        )
        let marks = geometry.surface(mark, base: .blue, opacity: 1, isPickable: true)
        let expected = SIMD3(3.0, 3.5, 4.0)
        let unit = try #require(projection.normalized(expected))
        let hit = try #require(AppletChart3DProjectedMark.hit(
            at: projection.project(unit).point,
            marks: marks,
            projection: projection
        ))
        guard case let .chartPoint(markID, row, x, y, z?) = hit.key else {
            Issue.record("Expected a surface location")
            return
        }
        #expect(markID == "surface")
        #expect(row == 0)
        #expect(abs(x.number - expected.x) < 1e-8)
        #expect(abs(y.number - expected.y) < 1e-8)
        #expect(abs(z.number - expected.z) < 1e-8)
    }

    @Test
    @available(macOS 26, *)
    func hostedPickingRoundTripsRulePlaneAndSurface() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.chart{
                id="chart", dimension=3, height=240, selection="point",
                camera_pose="front", camera_projection="orthographic",
                x_min=0, x_max=10, y_min=0, y_max=10, z_min=0, z_max=10,
                x_axis=false, y_axis=false, z_axis=false,
                on_change=function(point)
                  assert(point.row==1)
                  if point.mark=="surface" then
                    assert(math.abs(point.x-5)<0.1 and math.abs(point.y-3)<0.1 and math.abs(point.z-4)<0.1)
                  else
                    assert(point.z==5)
                  end
                  ui.set("chart", point)
                  print("picked "..point.mark)
                end,
                ui.rule{id="rule",x_start=1,x_end=4,y=5,z=5},
                ui.rectangle{id="plane",x_start="left",x_end="right",y_start="bottom",y_end="top",
                  data={{left=6,right=9,bottom=3,top=7,z=5}}},
                ui.surface{id="surface",key="tag",
                  data={{x=4.5,y=2,z=2,tag="a"},{x=4.5,y=5,z=8,tag="b"},
                    {x=5.5,y=2,z=2,tag="c"},{x=5.5,y=5,z=8,tag="d"}}},
              }
            end
            """, to: "Intervals3D.lua")
        let session = AppletSession(script: script, files: folder.url)
        defer { session.stop() }
        await session.reload()
        let chart = try #require(session.tree, "\(session.problem?.message ?? "")")
        let window = try await host(chart, session: session)
        defer { window.close() }

        let projection = pickingProjection()
        for (mark, x, rowX, rowY) in [("rule", 2.5, 1.0, 5.0), ("plane", 7.5, 6.0, 3.0)] {
            let unit = try #require(projection.normalized(SIMD3(x, 5, 5)))
            let location = projection.project(unit).point
            try mouse(.leftMouseDown, screenPoint: location, in: window)
            try mouse(.leftMouseUp, screenPoint: location, in: window)
            #expect(session.values["chart"] == .chartPoint(
                mark: mark, row: 0, x: .number(rowX), y: .number(rowY), z: .number(5)
            ))
            try await waitForLog("picked " + mark, session: session)
        }

        let surfacePoint = try #require(projection.normalized(SIMD3(5, 3, 4)))
        let location = projection.project(surfacePoint).point
        try mouse(.leftMouseDown, screenPoint: location, in: window)
        try mouse(.leftMouseUp, screenPoint: location, in: window)
        guard case let .chartPoint(mark, _, x, y, z?) = session.values["chart"] else {
            Issue.record("Expected a selected surface location, received \(String(describing: session.values["chart"])).")
            return
        }
        #expect(mark == "surface")
        #expect(abs(x.number - 5) < 0.1 && abs(y.number - 3) < 0.1 && abs(z.number - 4) < 0.1)
        try await waitForLog("picked surface", session: session)
    }

    @available(macOS 26, *)
    private func pickingProjection(inclination: Double = 0, isPerspective: Bool = false) -> AppletChart3DProjection {
        AppletChart3DProjection(
            domains: [0...10, 0...10, 0...10],
            scales: [.linear, .linear, .linear],
            size: CGSize(width: 320, height: 240),
            azimuth: 0,
            inclination: inclination,
            isPerspective: isPerspective
        )
    }

    @Test
    @available(macOS 26, *)
    func projectedSurfacePreservesNarrowSamplePeaksAndClippedEdges() throws {
        var mark = AppletNode(id: "surface", kind: .surface)
        mark.points = [0.0, 0.041, 0.042, 0.043, 1.0].flatMap { x in
            [0.0, 0.7, 1.0].map { z in
                AppletChartPoint(x: .number(x), y: .number(x == 0.042 && z == 0.7 ? 10 : 0), z: .number(z))
            }
        }
        let domains = [0.04...0.9, 0...10, 0.1...0.9]
        let samples = try #require(AppletChartSamples(mark: mark, surface: true))
        let knots = try #require(samples.surfaceCoordinates(x: domains[0], z: domains[2]))
        #expect(knots.x == [0.04, 0.041, 0.042, 0.043, 0.9])
        #expect(knots.z == [0.1, 0.7, 0.9])

        let projection = AppletChart3DProjection(
            domains: domains,
            scales: [.linear, .linear, .linear],
            size: CGSize(width: 320, height: 240),
            azimuth: 0,
            inclination: 0,
            isPerspective: false
        )
        let geometry = AppletChart3DProjectedGeometry(
            data: AppletChart3DData(node: AppletNode(id: "chart", kind: .chart)),
            theme: AppletTheme(),
            projection: projection
        )
        let triangles = geometry.surface(mark, base: .blue, opacity: 1)
        let peak = try #require(projection.normalized(SIMD3(0.042, 10, 0.7)))
        let top = try #require(triangles.map { $0.path.boundingRect.minY }.min())
        #expect(triangles.count == 16)
        #expect(abs(top - projection.project(peak).point.y) < 0.001)
    }

    @available(macOS 26, *)
    private func host(_ chart: AppletNode, session: AppletSession) async throws -> NSWindow {
        let window = Chart3DSelectionTestWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 320, height: 240),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let chartView = AppletChartView(node: chart, session: session).frame(width: 320, height: 240)
        let hosting = NSHostingView(rootView: chartView)
        window.contentView = hosting
        window.orderBack(nil)
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        return window
    }

    private func mouse(_ type: NSEvent.EventType, screenPoint: CGPoint, in window: NSWindow) throws {
        let event = try #require(NSEvent.mouseEvent(
            with: type,
            location: CGPoint(x: screenPoint.x, y: 240 - screenPoint.y),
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

    private func waitForLog(_ log: String, session: AppletSession) async throws {
        for _ in 0..<150 {
            if session.logLines.contains(log) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(session.problem == nil)
        #expect(session.logLines.contains(log))
    }
}
