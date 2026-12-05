import AppKit
import SwiftUI
import Testing
@testable import Applets

@MainActor
struct AppletChartRenderingTests {
    /// Exercise both Charts renderers through the Lua bridge and check the geometry of the rendered bins.
    @Test(arguments: [false, true])
    func unequalHistogramBinsFillTheirIntervals(vectorized: Bool) async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.chart{
                vectorized = \(vectorized), x_axis = false, y_axis = false, legend = "hidden",
                x_min = 0, x_max = 4, y_min = 0, y_max = 2,
                ui.rectangle{ color = "#ff0000", x_start = "lo", x_end = "hi", y_start = "base", y_end = "top",
                  data = {{lo=0, hi=1, base=0, top=2}, {lo=1, hi=4, base=0, top=1}} },
              }
            end
            """, to: "Histogram.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        defer { session.stop() }
        let chart = try #require(session.tree, "\(session.problem?.message ?? "")")
        let renderer = ImageRenderer(
            content: AppletChartView(node: chart, session: session)
                .frame(width: 320, height: 220)
                .background(Color.white)
        )
        let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        func paintedHeight(at fraction: Double) -> Int {
            let column = Int(Double(bitmap.pixelsWide) * fraction)
            return (0..<bitmap.pixelsHigh).count { row in
                guard let color = bitmap.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB) else { return false }
                return color.redComponent > 0.8 && color.greenComponent < 0.3 && color.blueComponent < 0.3
            }
        }
        let left = paintedHeight(at: 0.15)
        let right = paintedHeight(at: 0.70)
        #expect(left > 150)
        #expect(right > 60 && right < 140)
        #expect(left > right * 3 / 2)
    }
}
