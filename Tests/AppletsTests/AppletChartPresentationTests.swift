import AppKit
import SwiftUI
import Testing
@testable import Applets

@MainActor
struct AppletChartPresentationTests {
    @Test func resolvesPresentationAgainstChartAxes() async throws {
        let session = try await load("""
            function render()
              return ui.chart{
                x_type = "date",
                x_ticks = {
                  "2026-03-01",
                  { value = "2026-03-02", content = { text = "Launch", symbol = "star.fill", size = 14 },
                    color = "#ff0000", tick = false, grid = true },
                },
                annotations = {{ x = "2026-03-02", y = 10, label = "Peak", position = "leading" }},
                overlays = {{ kind = "crosshair", x = "2026-03-02", y = 10, dash = true }},
                legend_entries = {{ series = "Revenue", label = "Actual revenue", symbol = "line.diagonal" }},
                ui.line{ "Revenue", data = {{x = "2026-03-01", y = 1}, {x = "2026-03-02", y = 10}} },
              }
            end
            """)
        defer { session.stop() }
        let chart = try #require(session.tree, "\(session.problem?.message ?? "")")
        let launch = try #require(AppletChart.date("2026-03-02"))
        let tick = try #require(chart.chartPresentation.ticks["x"]?[.date(launch)])
        #expect(chart.chartAxisValues["x_ticks"]?.count == 2)
        #expect(tick.label.text == "Launch")
        #expect(tick.label.symbol == "star.fill")
        #expect(tick.label.size == 14)
        #expect(tick.color == "#ff0000")
        #expect(!tick.showsTick)
        #expect(tick.showsGrid == true)
        let annotation = try #require(chart.chartPresentation.annotations.first)
        #expect(annotation.x == .date(launch))
        #expect(annotation.y == .number(10))
        #expect(annotation.position == .leading)
        #expect(annotation.label.text == "Peak")
        let overlay = try #require(chart.chartPresentation.overlays.first)
        #expect(overlay.dashed)
        #expect(overlay.x == .date(launch))
        #expect(overlay.y == .number(10))
        let legend = try #require(chart.chartPresentation.legendEntries?.first)
        #expect(legend.series == "Revenue")
        #expect(legend.label == "Actual revenue")
        #expect(legend.symbol == "line.diagonal")
    }

    @Test func rejectsInvalidOverlayCoordinates() async throws {
        let session = try await load("""
            function render()
              return ui.chart{
                y_scale = "log",
                overlays = {{ kind = "crosshair", x = 1, y = 0 }},
                ui.point{ data = {{x = 1, y = 1}, {x = 3, y = 9}} },
              }
            end
            """)
        defer { session.stop() }
        #expect(session.problem?.message.contains("overlays entry 1 needs valid chart coordinates") == true)
    }

    @Test func rendersCrosshairsCalloutsCustomTicksAndLegend() async throws {
        let session = try await load("""
            function render()
              return ui.chart{
                x_min = 0, x_max = 10, y_min = 0, y_max = 10, y_axis = false,
                x_ticks = {{ value = 5, content = { text = "FIVE", background = "#00ffff" } }},
                overlays = {{ x = 5, y = 5, color = "#ff0000", width = 3 }},
                annotations = {{ x = 5, y = 5, position = "top",
                  content = { text = "Middle", background = "#00ff00" } }},
                legend_entries = {{ label = "Threshold", color = "#0000ff" }},
                ui.line{ color = "#777777", data = {{x = 1, y = 1}, {x = 9, y = 9}} },
              }
            end
            """)
        defer { session.stop() }
        let chart = try #require(session.tree, "\(session.problem?.message ?? "")")
        let renderer = ImageRenderer(
            content: AppletChartView(node: chart, session: session)
                .frame(width: 320, height: 220)
                .background(Color.white)
        )
        let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        var red = 0
        var green = 0
        var blue = 0
        var cyan = 0
        for row in 0..<bitmap.pixelsHigh {
            for column in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB) else { continue }
                if color.redComponent > 0.8, color.greenComponent < 0.2, color.blueComponent < 0.2 { red += 1 }
                if color.greenComponent > 0.8, color.redComponent < 0.2, color.blueComponent < 0.2 { green += 1 }
                if color.blueComponent > 0.8, color.redComponent < 0.2, color.greenComponent < 0.2 { blue += 1 }
                if color.blueComponent > 0.8, color.greenComponent > 0.8, color.redComponent < 0.2 { cyan += 1 }
            }
        }
        #expect(red > 500)
        #expect(green > 100)
        #expect(blue > 10)
        #expect(cyan > 100)
    }

    @Test func rendersAndRegistersEmbeddedPresentationContent() async throws {
        let session = try await load("""
            function render()
              return ui.chart{
                x_min = 0, x_max = 10, y_min = 0, y_max = 10, legend = "trailing",
                annotations = {{ x = 5, y = 5, content = ui.hstack{
                  ui.text{ "Peak", background = "#00ff00" },
                  ui.button{ "Reset", id = "reset", on_tap = function() ui.set("details", true) end },
                }}},
                legend_entries = {{ content = ui.vstack{
                  ui.text{ "Series", background = "#0000ff" },
                  ui.toggle{ "Details", id = "details", value = false },
                }}},
                ui.point{ data = {{x = 5, y = 5}} },
              }
            end
            """)
        defer { session.stop() }
        let chart = try #require(session.tree, "\(session.problem?.message ?? "")")
        let annotation = try #require(chart.chartPresentation.annotations.first?.content)
        let legend = try #require(chart.chartPresentation.legendEntries?.first?.content)
        #expect(annotation.kind == .hstack)
        #expect(legend.kind == .vstack)
        #expect(chart.children.map(\.kind) == [.point])
        #expect(session.values["details"] == .bool(false))

        let renderer = ImageRenderer(
            content: AppletChartView(node: chart, session: session)
                .frame(width: 350, height: 230)
                .background(Color.white)
        )
        let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        var green = 0
        var blue = 0
        for row in 0..<bitmap.pixelsHigh {
            for column in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB) else { continue }
                if color.greenComponent > 0.8, color.redComponent < 0.2, color.blueComponent < 0.2 { green += 1 }
                if color.blueComponent > 0.8, color.redComponent < 0.2, color.greenComponent < 0.2 { blue += 1 }
            }
        }
        #expect(green > 20)
        #expect(blue > 20)

        await session.send(AppletEvent(elementID: "reset", name: "tap"))
        #expect(session.values["details"] == .bool(true))
    }

    @Test func resolvesMarkAccessibilityOverridesAndRowFallbacks() async throws {
        let session = try await load("""
            function render()
              return ui.chart{
                ui.point{
                  vectorized = true,
                  accessibility_label = "Count", accessibility_label_by = "name", accessibility_value_by = "spoken",
                  data = {{x = 1, y = 3, name = "First", spoken = 42}, {x = 2, y = 4}},
                },
                ui.rule{ x = 2, accessibility_label = "Target", accessibility_value = "Two" },
              }
            end
            """)
        defer { session.stop() }
        let chart = try #require(session.tree, "\(session.problem?.message ?? "")")
        let points = try #require(chart.children.first)
        let rule = try #require(chart.children.last)

        #expect(points.points.map { points.accessibilityLabel(for: $0) } == ["First", "Count"])
        #expect(points.points.map { points.accessibilityValue(for: $0) } == ["42", nil])
        #expect(!points.hasUniformAccessibilityOverrides)
        #expect(rule.accessibilityLabel(for: nil) == "Target")
        #expect(rule.accessibilityValue(for: nil) == "Two")
    }

    private func load(_ source: String) async throws -> AppletSession {
        let folder = try TemporaryFolder()
        let script = try folder.write(source, to: "Presentation.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        return session
    }
}
