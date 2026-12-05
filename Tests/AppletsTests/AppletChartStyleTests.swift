import SwiftUI
import Testing
@testable import Applets

@MainActor
struct AppletChartStyleTests {
    @Test(arguments: [false, true])
    func styleOptionsDecodeAndRender(vectorized: Bool) async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              local rows = {
                {x = 0, y = 1, name = "North", volume = 2},
                {x = 1, y = 2, name = "North", volume = 4},
                {x = 0, y = 2, name = "South", volume = 6},
                {x = 1, y = 1, name = "South", volume = 8},
              }
              return ui.chart{
                vectorized = \(vectorized),
                strokes = { North = { width = 3, dash = {6, 2} }, South = 4 },
                symbols = { North = "triangle", South = "square" },
                symbol_sizes = { North = 80, South = 120 },
                size_range = {16, 144},
                ui.line{ data = rows, series = "name", curve = "cardinal", tension = 0.4 },
                ui.line{ data = rows, series = "name", curve = "catmull_rom", alpha = 0.6, dash = {2, 2} },
                ui.point{ data = rows, series = "name", size_by = "volume" },
                ui.point{ data = rows, series = "name" },
              }
            end
            """, to: "Styles.lua")
        let session = AppletSession(script: script, files: folder.url)
        defer { session.stop() }
        await session.reload()

        let chart = try #require(session.tree, "\(session.problem?.message ?? "")")
        #expect(chart.chartStyle.strokes["North"]?.width == 3)
        #expect(chart.chartStyle.strokes["North"]?.dash == [6, 2])
        #expect(chart.chartStyle.strokes["South"]?.width == 4)
        #expect(chart.chartStyle.symbols["North"] == "triangle")
        #expect(chart.chartStyle.symbolSizes["South"] == 120)
        #expect(chart.chartStyle.sizeRange == 16...144)
        #expect(chart.children[1].chartStyle.dash == [2, 2])

        let plot = AppletChartPlot(node: chart, session: session, picked: nil, x: \.number, y: \.number) { _ in }
        let north = chart.children[0].points[0]
        #expect(plot.stroke(chart.children[0], point: north, width: 2).dash == [6, 2])
        #expect(plot.stroke(chart.children[1], point: north, width: 2).lineWidth == 3)
        #expect(plot.stroke(chart.children[1], point: north, width: 2).dash == [2, 2])
        let domain = plot.numericSizeDomain
        let resized = chart.children[2]
        #expect(plot.symbolSize(resized, resized.points[0], domain: domain, fallback: 50) == 16)
        #expect(plot.symbolSize(resized, resized.points[3], domain: domain, fallback: 50) == 144)
        let mapped = chart.children[3]
        #expect(plot.symbolSize(mapped, mapped.points[3], domain: domain, fallback: 50) == 120)

        let renderer = ImageRenderer(content: AppletChartView(node: chart, session: session).frame(width: 320))
        #expect(renderer.cgImage != nil)
    }
}
