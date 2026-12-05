import SwiftUI
import Testing
@testable import Applets

extension AppletChartSamplesTests {
    @Test
    func parametricLineKeepsBacktrackingHorizontalCoordinates() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.chart{
                ui.line{ fn = function(t) return t * t, t end, t_min = -2, t_max = 2, samples = 5 },
              }
            end
            """, to: "Parametric.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        defer { session.stop() }

        let chart = try #require(session.tree, "\(session.problem?.message ?? "")")
        let line = try #require(AppletChartSamples(mark: chart.children[0]))
        #expect(line.parameterDomain == -2...2)
        #expect(line.point(at: -1.5).x == 2.5)
        #expect(line.point(at: -1.5).y == -1.5)
        #expect(line.point(at: 1.5).x == 2.5)
        #expect(line.point(at: 1.5).y == 1.5)

        let renderer = ImageRenderer(content: AppletChartView(node: chart, session: session).frame(width: 320))
        #expect(renderer.cgImage != nil)
    }

    @Test
    func parametricLineRejectsAnIncompleteReturn() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.chart{ ui.line{ fn = function(t) return t end, t_min = 0, t_max = 1 } }
            end
            """, to: "InvalidParametric.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        defer { session.stop() }

        #expect(session.problem?.kind == .render)
        #expect(session.problem?.message.contains("two finite numbers") == true)
    }
}
