import AppKit
import SwiftUI
import Testing
@testable import Applets

extension AppletChartRenderingTests {
    @Test
    func allVectorizedPlotFamiliesPaintMarks() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              local data = {{x = 1, y = 2}, {x = 2, y = 3}, {x = 3, y = 1}}
              local function chart(mark)
                return ui.chart{
                  vectorized = true, x_axis = false, y_axis = false, legend = "hidden",
                  x_min = 0, x_max = 4, y_min = 0, y_max = 4,
                  colors = {a = "#ff0000", b = "#00ff00"}, mark,
                }
              end
              return ui.vstack{
                chart(ui.bar{ data = data, color = "#ff0000" }),
                chart(ui.line{ data = data, color = "#ff0000" }),
                chart(ui.area{ data = data, color = "#ff0000", opacity = 1 }),
                chart(ui.point{ data = data, color = "#ff0000" }),
                chart(ui.rectangle{ data = data, color = "#ff0000", width = 24, height = 24 }),
                chart(ui.rule{ data = data, x = "x", color = "#ff0000", width = 4 }),
                chart(ui.sector{ data = {{series = "a", angle = 1}, {series = "b", angle = 2}} }),
              }
            end
            """, to: "VectorPlots.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        defer { session.stop() }

        let tree = try #require(session.tree, "\(session.problem?.message ?? "")")
        try #require(tree.children.count == 7)
        for chart in tree.children {
            let mark = try #require(chart.children.first)
            let renderer = ImageRenderer(
                content: AppletChartView(node: chart, session: session)
                    .frame(width: 220, height: 190)
                    .background(Color.white)
            )
            let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            let hues = paintedHues(in: bitmap)
            #expect(hues.red > 15, "\(mark.kind.rawValue) did not paint its red mark")
            if mark.kind == .sector {
                #expect(hues.green > hues.red, "the larger green slice did not paint its share")
            }
        }
    }

    private func paintedHues(in bitmap: NSBitmapImageRep) -> (red: Int, green: Int) {
        var red = 0
        var green = 0
        for row in 0..<bitmap.pixelsHigh {
            for column in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB) else {
                    continue
                }
                if color.redComponent > 0.8, color.greenComponent < 0.3, color.blueComponent < 0.3 { red += 1 }
                if color.greenComponent > 0.8, color.redComponent < 0.3, color.blueComponent < 0.3 { green += 1 }
            }
        }
        return (red, green)
    }
}
