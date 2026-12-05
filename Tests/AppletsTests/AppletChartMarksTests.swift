import Foundation
import Testing
@testable import Applets

@MainActor
struct AppletChartMarksTests {
    @Test func resolvesRangesAndAttributesFromLuaRows() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.chart{
                id = "marks", x_type = "date",
                ui.bar{
                  id = "interval", x_start = "from", x_end = "to", y = "stage",
                  data = {{from = "2026-03-01", to = "2026-03-03", stage = "Build"}},
                },
                ui.area{
                  id = "band", y_start = "low", y_end = "high",
                  data = {{x = "2026-03-02", low = 2, high = 4}},
                },
                ui.rule{
                  id = "rule", x_start = "from", x_end = "to", y = "stage",
                  data = {{from = "2026-03-01", to = "2026-03-02", stage = "Test"}},
                },
                ui.rule{
                  id = "date_markers", x = "milestone",
                  data = {{milestone = "2026-03-03"}},
                },
                ui.rect{
                  id = "cell", x_start = "from", x_end = "to", y_start = "low", y_end = "high", color_by = "intensity",
                  data = {{from = "2026-03-01", to = "2026-03-03", low = 2, high = 4, intensity = 0.6}},
                },
                ui.point{
                  id = "bubble", size_by = "area", shape_by = "symbol", color_by = "tint",
                  tooltip = "detail", key = "tag",
                  data = {{x = "2026-03-02", y = "Build", area = "144", symbol = "diamond",
                    tint = "#257DE0", detail = "Ready", tag = false}},
                },
              }
            end
            """, to: "marks.lua")
        let session = AppletSession(script: script, files: folder.url)
        defer { session.stop() }
        await session.reload()

        #expect(session.problem == nil)
        let interval = try #require(session.node("interval")?.points.first)
        #expect(interval.xStart == AppletChart.date("2026-03-01").map(AppletChartValue.date))
        #expect(interval.xEnd == AppletChart.date("2026-03-03").map(AppletChartValue.date))
        #expect(interval.y == .category("Build"))

        let band = try #require(session.node("band")?.points.first)
        #expect(band.yStart == .category("2"))
        #expect(band.yEnd == .category("4"))
        let rule = try #require(session.node("rule")?.points.first)
        #expect(rule.xEnd == AppletChart.date("2026-03-02").map(AppletChartValue.date))
        #expect(rule.y == .category("Test"))
        let marker = try #require(session.node("date_markers")?.points.first)
        #expect(marker.ruleAxis == "x")
        #expect(marker.x == AppletChart.date("2026-03-03").map(AppletChartValue.date))

        let cell = try #require(session.node("cell"))
        #expect(cell.kind == .rectangle)
        #expect(cell.points.first?.color == .number(0.6))
        #expect(cell.points.first?.yEnd == .category("4"))

        let bubble = try #require(session.node("bubble")?.points.first)
        #expect(bubble.color == .category("#257DE0"))
        #expect(bubble.size == 144)
        #expect(bubble.shape == "diamond")
        #expect(bubble.tooltip == "Ready")
        #expect(bubble.rowKey == .bool(false))
    }

    @Test func sectorHitTestingUsesEachRingAndSliceRadius() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.chart{
                id = "rings",
                ui.sector{
                  inner_radius = 0.25, outer_radius = 0.45,
                  data = {{series = "Inner", angle = 20}},
                },
                ui.sector{
                  inner_radius = 0.55, outer_radius_by = "reach", gap = 4,
                  data = {{series = "Right", angle = 1, reach = 0.8},
                          {series = "Left", angle = 1, reach = 1}},
                },
              }
            end
            """, to: "rings.lua")
        let session = AppletSession(script: script, files: folder.url)
        defer { session.stop() }
        await session.reload()

        #expect(session.problem == nil)
        let chart = try #require(session.node("rings"))
        #expect(AppletChart.sectorAngles(in: chart.children[0]) == [0..<1])
        #expect(AppletChart.sectorAngles(in: chart.children[1]) == [0..<0.5, 0.5..<1])
        let size = CGSize(width: 200, height: 200)
        func hit(_ x: Double, _ y: Double = 100) -> AppletValue? {
            AppletChart.slice(at: CGPoint(x: x, y: y), in: size, of: chart)
        }
        #expect(hit(110) == nil)
        #expect(hit(130) == .string("Inner"))
        #expect(hit(150) == nil)
        #expect(hit(170) == .string("Right"))
        #expect(hit(190) == nil)
        #expect(hit(10) == .string("Left"))
        #expect(hit(102, 30) == nil)
        #expect(hit(106, 30) == .string("Right"))
    }
}
