import AppKit
import SwiftUI
import Testing
@testable import Applets

@MainActor
private final class ChartTestWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

@MainActor
struct AppletChartHostedInteractionTests {
    @Test(arguments: ["point", "range"])
    func windowMouseEventsSelectChartData(selection: String) async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.chart{
                id = "chart", selection = "\(selection)", legend = "hidden",
                x_axis = false, y_axis = false, x_min = 0, x_max = 100, y_min = 0, y_max = 100,
                ui.rectangle{
                  x_start = "left", x_end = "right", y_start = "bottom", y_end = "top", key = "tag",
                  data = {{left = 10, right = 90, bottom = 10, top = 90, tag = "inside"}},
                },
              }
            end
            """, to: "Selection.lua")
        let session = AppletSession(script: script, files: folder.url)
        defer { session.stop() }
        await session.reload()
        let chart = try #require(session.tree, "\(session.problem?.message ?? "")")

        let window = try await host(chart, session: session)
        defer { window.close() }

        if selection == "point" {
            try mouse(.leftMouseDown, x: 160, in: window)
            try mouse(.leftMouseUp, x: 160, in: window)
            #expect(session.values["chart"] == .string("inside"))
        } else {
            try mouse(.leftMouseDown, x: 80, in: window)
            try mouse(.leftMouseDragged, x: 112, in: window)
            try mouse(.leftMouseDragged, x: 240, in: window)
            try mouse(.leftMouseUp, x: 240, in: window)
            guard case .chartRange(let lower, let upper) = session.values["chart"] else {
                Issue.record("Expected a numeric range, received \(String(describing: session.values["chart"])).")
                return
            }
            #expect(abs(lower - 25) < 1)
            #expect(abs(upper - 75) < 1)
        }
    }

    @Test
    func brushReportsBothBoundsAndRowsThroughLua() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.chart{
                id = "chart", selection = "brush", legend = "hidden",
                x_axis = false, y_axis = false, x_min = 0, x_max = 100, y_min = 0, y_max = 100,
                on_change = function(value)
                  assert(#value.points == 3 and value.points[1] == "inside")
                  assert(value.points[2].mark == "unkeyed" and value.points[2].row == 1)
                  assert(value.points[3].mark == "unkeyed" and value.points[3].row == 2)
                  assert(ui.get("chart").x_lower == value.x_lower)
                  ui.set("chart", value)
                  print("brush round trip")
                end,
                ui.point{key = "tag", data = {
                  {x = 50, y = 50, tag = "inside"},
                  {x = 50, y = 90, tag = "outside y"},
                  {x = 90, y = 50, tag = "outside x"},
                }},
                ui.point{id = "unkeyed", data = {{x = 60, y = 60}, {x = 60, y = 60}}},
              }
            end
            """, to: "Brush.lua")
        let session = AppletSession(script: script, files: folder.url)
        defer { session.stop() }
        await session.reload()
        let chart = try #require(session.tree, "\(session.problem?.message ?? "")")
        let window = try await host(chart, session: session)
        defer { window.close() }

        try mouse(.leftMouseDown, x: 240, y: 165, in: window)
        try mouse(.leftMouseDragged, x: 208, y: 143, in: window)
        try mouse(.leftMouseDragged, x: 80, y: 55, in: window)
        try mouse(.leftMouseUp, x: 80, y: 55, in: window)
        guard case .chartBrush(let x, let y, let points) = session.values["chart"] else {
            Issue.record("Expected an XY brush, received \(String(describing: session.values["chart"])).")
            return
        }
        #expect(abs(x.lowerBound - 25) < 1)
        #expect(abs(x.upperBound - 75) < 1)
        #expect(abs(y.lowerBound - 25) < 1)
        #expect(abs(y.upperBound - 75) < 1)
        #expect(points == [
            .string("inside"),
            .chartPoint(mark: "unkeyed", row: 0, x: .number(60), y: .number(60)),
            .chartPoint(mark: "unkeyed", row: 1, x: .number(60), y: .number(60)),
        ])
        try await waitForLog("brush round trip", in: session)
    }

    @Test
    func pointClicksToggleKeysAndInvokeAuthorGestures() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.chart{
                id = "chart", selection = "points", value = {"first"}, legend = "hidden",
                x_axis = false, y_axis = false, x_min = 0, x_max = 100, y_min = 0, y_max = 100,
                on_change = function(keys)
                  assert(ui.get("chart")[#keys] == keys[#keys])
                  ui.set("chart", keys)
                  print("points " .. #keys)
                end,
                on_plot_tap = function(point)
                  assert(math.abs(point.x - 75) < 1 or math.abs(point.x - 25) < 1)
                  assert(math.abs(point.y - 50) < 1 and point.start_x == nil)
                  print("plot tap")
                end,
                on_plot_drag_changed = function(drag)
                  assert(math.abs(drag.start_x - 25) < 1 and math.abs(drag.start_y - 25) < 1)
                  assert(math.abs(drag.x - 50) < 1 and math.abs(drag.y - 50) < 1)
                  print("plot dragging")
                end,
                on_plot_drag = function(drag)
                  assert(math.abs(drag.start_x - 25) < 1 and math.abs(drag.start_y - 25) < 1)
                  assert(math.abs(drag.x - 75) < 1 and math.abs(drag.y - 75) < 1)
                  print("plot drag")
                end,
                ui.point{key = "tag", data = {{x = 25, y = 50, tag = "first"}, {x = 75, y = 50, tag = "second"}}},
              }
            end
            """, to: "Points.lua")
        let session = AppletSession(script: script, files: folder.url)
        defer { session.stop() }
        await session.reload()
        let chart = try #require(session.tree, "\(session.problem?.message ?? "")")
        let window = try await host(chart, session: session)
        defer { window.close() }

        #expect(session.values["chart"] == .chartPoints([.string("first")]))
        try mouse(.leftMouseDown, x: 240, in: window)
        try mouse(.leftMouseUp, x: 240, in: window)
        #expect(session.values["chart"] == .chartPoints([.string("first"), .string("second")]))
        try await waitForLog("points 2", in: session)
        try await waitForLog("plot tap", in: session)
        try mouse(.leftMouseDown, x: 80, in: window)
        try mouse(.leftMouseUp, x: 80, in: window)
        #expect(session.values["chart"] == .chartPoints([.string("second")]))
        try await waitForLog("points 1", in: session)

        try mouse(.leftMouseDown, x: 80, y: 55, in: window)
        try mouse(.leftMouseDragged, x: 112, y: 77, in: window)
        try mouse(.leftMouseDragged, x: 160, y: 110, in: window)
        try await waitForLog("plot dragging", in: session)
        try mouse(.leftMouseDragged, x: 240, y: 165, in: window)
        try mouse(.leftMouseUp, x: 240, y: 165, in: window)
        try await waitForLog("plot drag", in: session)
        #expect(session.logLines.filter { $0 == "plot dragging" }.count == 1)
        #expect(session.problem == nil)
        #expect(session.values["chart"] == .chartPoints([.string("second")]))
    }

    @Test
    func calloutButtonReceivesClicksAndLeavesTheRestOfThePlotInteractive() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.chart{
                id = "chart", selection = "point", legend = "hidden",
                x_axis = false, y_axis = false, x_min = 0, x_max = 100, y_min = 0, y_max = 100,
                annotations = {{ x = 50, y = 50, position = "center",
                  content = ui.button{ "Callout", id = "callout", on_tap = function() print("callout tap") end },
                }},
                ui.point{ key = "tag", data = {{x = 75, y = 50, tag = "outside callout"}} },
              }
            end
            """, to: "Callout.lua")
        let session = AppletSession(script: script, files: folder.url)
        defer { session.stop() }
        await session.reload()
        let chart = try #require(session.tree, "\(session.problem?.message ?? "")")
        let window = try await host(chart, session: session)
        defer { window.close() }

        try mouse(.leftMouseDown, x: 160, in: window)
        try mouse(.leftMouseUp, x: 160, in: window)
        try await waitForLog("callout tap", in: session)

        try mouse(.leftMouseDown, x: 240, in: window)
        try mouse(.leftMouseUp, x: 240, in: window)
        #expect(session.values["chart"] == .string("outside callout"))
    }

    @Test
    func donutGesturesReportSliceAndEmptyCenter() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.chart{id="ring", legend="hidden",
                on_plot_tap=function(p)
                  assert(p.slice == "first" and p.angle > 60 and p.angle < 120)
                  assert(p.radius > 0.6 and p.radius < 1 and p.x == nil)
                  print("slice tap")
                end,
                on_plot_drag=function(p)
                  assert(p.start_slice == "first" and p.slice == nil)
                  assert(p.radius < 0.1 and p.start_radius > 0.6)
                  print("drag into hole")
                end,
                on_plot_zoom_changed=function(p)
                  assert(p.scale == 1.5 and p.angle == 90)
                  print("zooming")
                end,
                on_plot_zoom=function(p)
                  assert(p.scale == 1.5 and p.angle == 90)
                  print("zoom")
                end,
                on_plot_hover=function(p)
                  print(p and p.slice or "left plot")
                end,
                ui.sector{inner_radius=0.5, data={{series="first",angle=1},{series="second",angle=1}}}}
            end
            """, to: "Ring.lua")
        let session = AppletSession(script: script, files: folder.url)
        defer { session.stop() }
        await session.reload()
        let chart = try #require(session.tree, "\(session.problem?.message ?? "")")
        let window = try await host(chart, session: session)
        defer { window.close() }

        try mouse(.leftMouseDown, x: 242, in: window)
        try mouse(.leftMouseUp, x: 242, in: window)
        try await waitForLog("slice tap", in: session)
        try mouse(.leftMouseDown, x: 242, in: window)
        try mouse(.leftMouseDragged, x: 212, in: window)
        try mouse(.leftMouseDragged, x: 160, in: window)
        try mouse(.leftMouseUp, x: 160, in: window)
        try await waitForLog("drag into hole", in: session)

        let fields = ["slice": AppletValue.string("first"), "angle": .number(90), "scale": .number(1.5)]
        session.updatePlotGesture(AppletEvent(elementID: chart.id, name: "plot_zoom_changed", value: .chartGesture(fields)))
        try await waitForLog("zooming", in: session)
        await session.send(AppletEvent(elementID: chart.id, name: "plot_zoom", value: .chartGesture(fields)))
        try await waitForLog("zoom", in: session)
        session.updatePlotGesture(AppletEvent(elementID: chart.id, name: "plot_hover", value: .chartGesture(fields)))
        try await waitForLog("first", in: session)
        session.updatePlotGesture(AppletEvent(elementID: chart.id, name: "plot_hover", value: .null))
        try await waitForLog("left plot", in: session)
    }

    @Test
    func geometryQueriesConvertBothWaysAndMeasureACategory() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.chart{id="query", legend="hidden", x_axis=false, y_axis=false,
                y_min=0, y_max=100,
                plot_queries={{id="probe", x="A", y=50, pixel_x=80, pixel_y=110}},
                on_plot_geometry=function(g)
                  local p = g.results.probe
                  assert(p.x == "A" and math.abs(p.y - 50) < 1)
                  assert(p.x_start < p.pixel_x and p.pixel_x < p.x_end)
                  assert(math.abs(p.pixel_y - g.height / 2) < 1)
                  assert(g.visible_width > 0 and g.visible_height > 0)
                  print("coordinates resolved")
                end,
                ui.bar{data={{x="A",y=25},{x="B",y=75}}}}
            end
            """, to: "Query.lua")
        let session = AppletSession(script: script, files: folder.url)
        defer { session.stop() }
        await session.reload()
        let chart = try #require(session.tree)
        let window = try await host(chart, session: session)
        defer { window.close() }
        try await waitForLog("coordinates resolved", in: session)
    }

    private func host(_ chart: AppletNode, session: AppletSession) async throws -> ChartTestWindow {
        let window = ChartTestWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 320, height: 220),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: AppletChartView(node: chart, session: session))
        window.contentView = hosting
        window.orderBack(nil)
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        return window
    }

    private func waitForLog(_ message: String, in session: AppletSession) async throws {
        for _ in 0..<50 {
            if session.logLines.contains(message) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(session.logLines.contains(message), "\(session.problem?.message ?? "")")
    }

    private func mouse(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat = 110, in window: NSWindow) throws {
        let event = try #require(NSEvent.mouseEvent(
            with: type, location: CGPoint(x: x, y: y), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
        ))
        window.sendEvent(event)
    }
}
