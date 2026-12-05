import SwiftUI
import Testing
@testable import Applets

@MainActor
struct AppletChartSamplesTests {
    @Test(arguments: [false, true])
    func resolutionUsesTheRuntimeBudget(surface: Bool) async throws {
        let folder = try TemporaryFolder()
        let chart = surface
            ? "dimension=3, ui.surface{x_min=0,x_max=1,z_min=0,z_max=1,fn=function(x,z) return x*z end,samples=65}"
            : "ui.line{x_min=0,x_max=1,fn=math.sin,samples=3000}"
        let script = try folder.write("function render() return ui.chart{" + chart + "} end", to: "Resolution.lua")
        let session = AppletSession(script: script, files: folder.url)
        defer { session.stop() }
        await session.reload()
        let mark = try #require(session.tree?.children.first, "\(session.problem?.message ?? "")")
        #expect(mark.points.count == (surface ? 65 * 65 : 3000))
    }

    @Test
    func luaFunctionSamplesFeedNativeLineAndAreaPlots() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.chart{
                ui.line{ fn = function(x) return x * x end, x_min = -2, x_max = 2, samples = 5 },
                ui.area{ fn = math.abs, x_min = -2, x_max = 2, samples = 5 },
                ui.area{ fn = function(x) return x, x + 3 end, x_min = -2, x_max = 2, samples = 5 },
              }
            end
            """, to: "Functions.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        defer { session.stop() }

        let chart = try #require(session.tree, "\(session.problem?.message ?? "")")
        let line = try #require(AppletChartSamples(mark: chart.children[0]))
        let area = try #require(AppletChartSamples(mark: chart.children[1]))
        let band = try #require(AppletChartSamples(mark: chart.children[2]))
        #expect(line.height(at: 1.5) == 2.5)
        #expect(area.height(at: -1.5) == 1.5)
        #expect(band.hasBounds)
        #expect(band.bounds(at: 0.5).yStart == 0.5)
        #expect(band.bounds(at: 0.5).yEnd == 3.5)
        #expect(chart.children[2].points.first?.yStart == .number(-2))
        #expect(chart.children[2].points.first?.yEnd == .number(1))

        let renderer = ImageRenderer(content: AppletChartView(node: chart, session: session).frame(width: 320))
        #expect(renderer.cgImage != nil)
    }

    @Test(arguments: [
        "return 2, 1",
        "return 0, math.huge",
        "if x == 0 then return 0 end return 0, 1",
    ])
    func invalidAreaBoundsFailTheLuaRender(body: String) async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.chart{
                ui.area{ fn = function(x) \(body) end, x_min = 0, x_max = 1, samples = 2 },
              }
            end
            """, to: "InvalidBand.lua")
        let session = AppletSession(script: script, files: folder.url)
        defer { session.stop() }
        await session.reload()

        #expect(session.problem?.kind == .render)
        #expect(session.problem?.message.contains("bounds") == true)
    }

    @Test
    func surfaceGridInterpolatesAfterLuaRender() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.chart{dimension = 3,
                ui.surface{ fn = function(x, z) return x + z * 2 end,
                  x_min = -4, x_max = 8, z_min = -3, z_max = 9, samples = 4 },
                ui.point{ data = {{x = 0, y = 0, z = 0}} },
                ui.rectangle{ x_start = "lo", x_end = "hi", y_start = "base", y_end = "top",
                  data = {{lo = 0, hi = 2, base = 1, top = 2, z = 1}} },
                ui.rule{ x_start = 0, x_end = 3, y = 2, z = 3 },
              }
            end
            """, to: "Surface.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        defer { session.stop() }

        let chart = try #require(session.tree, "\(session.problem?.message ?? "")")
        let samples = try #require(AppletChartSamples(mark: chart.children[0], surface: true))
        #expect(samples.xDomain == -4...8)
        #expect(samples.zDomain == -3...9)
        #expect(samples.height(at: -2, z: 2) == 2)

        let renderer = ImageRenderer(content: AppletChartView(node: chart, session: session).frame(width: 320))
        #expect(renderer.cgImage != nil)
    }

    @Test
    func incompleteSurfaceGridFailsTheLuaRender() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.chart{dimension = 3,
                ui.surface{ data = {{x = 0, y = 3, z = 0}, {x = 1, y = 4, z = 1}} },
              }
            end
            """, to: "IncompleteSurface.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        defer { session.stop() }

        #expect(session.problem?.kind == .render)
        #expect(session.problem?.message.contains("grid") == true)
    }
}
