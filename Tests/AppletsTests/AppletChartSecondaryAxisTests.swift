import AppKit
import SwiftUI
import Testing
@testable import Applets

@MainActor
struct AppletChartSecondaryAxisTests {
    @Test func resolvesTwoScalesAndKeepsOriginalSecondaryValues() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.chart{id="chart", y_min=10, y_max=20, y2_min=0, y2_max=200, y2_label="Sales",
                ui.line{data={{x=1,y=12},{x=2,y=15}}},
                ui.bar{id="sales", y_axis="secondary", data={{x=1,y=40}}},
                ui.rule{id="threshold", y_axis="secondary", y=120}}
            end
            """, to: "axes.lua")
        let session = AppletSession(script: script, files: folder.url)
        defer { session.stop() }
        await session.reload()
        #expect(session.problem == nil)
        let point = try #require(session.node("sales")?.points.first)
        #expect(point.y == .number(12))
        #expect(point.sourceY == .number(40))
        #expect(point.yStart == .number(10))
        #expect(point.yEnd == .number(12))
        #expect(session.node("threshold")?.number("y") == 16)
        let chart = try #require(session.node("chart"))
        #expect(AppletChartSecondaryAxis(chart: chart)?.source(at: 12) == 40)
    }

    @Test func infersDomainsByAxisAndKeepsNonlinearSelectionsInSourceUnits() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.chart{id="chart", selection="point",
                y_scale="power", y_exponent=2, y2_scale="log", y2_max=100,
                y2_ticks={{value=10,label="Ten"}}, y2_grid={1, 100},
                ui.point{data={{x=1,y=0},{x=2,y=10}}},
                ui.line{id="sales", y_axis="secondary", data={{x=1,y=1},{x=2,y=10}}},
                ui.rule{id="threshold", y_axis="secondary", y=100},
                ui.rule{hidden=true, y=1000}}
            end
            """, to: "axes.lua")
        let session = AppletSession(script: script, files: folder.url)
        defer { session.stop() }
        await session.reload()
        let chart = try #require(session.node("chart"), "\(session.problem?.message ?? "")")
        let axis = try #require(AppletChartSecondaryAxis(chart: chart))
        #expect(axis.primary == 0...10)
        #expect(axis.secondary == 1...100)
        let mark = try #require(session.node("sales"))
        let point = try #require(mark.points.last)
        #expect(abs(point.y.number - Double(50).squareRoot()) < 1e-10)
        #expect(abs(axis.source(at: point.y.number) - 10) < 1e-10)
        #expect(session.node("threshold")?.number("y") == 10)
        #expect(chart.chartPresentation.ticks["y2"]?[.number(10)]?.label.text == "Ten")
        #expect(chart.chartAxisValues["y2_grid"] == [.number(1), .number(100)])
        let key = AppletChartSelection(chart).key(for: point, in: mark, at: 1)
        #expect(key == .chartPoint(mark: "sales", row: 1, x: .number(2), y: .number(10)))
    }

    @Test(arguments: [
        ("", 10.0, 100.0, 200.0, 4.0, 140.0),
        ("y_scale='sqrt', y2_scale='log',", 36.0, 1.0, 100.0, 9.0, 10.0),
    ])
    func paintsEquivalentValuesAtTheSameHeight(test: (String, Double, Double, Double, Double, Double)) async throws {
        let (scales, yMax, y2Min, y2Max, y, y2) = test
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.chart{\(scales) y_min=0, y_max=\(yMax), y2_min=\(y2Min), y2_max=\(y2Max),
                x_min=0, x_max=3, y_label="Speed", y2_label="Revenue",
                ui.point{size=120, color="#ff0000", data={{x=1,y=\(y)}}},
                ui.point{size=120, color="#00ff00", y_axis="secondary", data={{x=2,y=\(y2)}}}}
            end
            """, to: "axes.lua")
        let session = AppletSession(script: script, files: folder.url)
        defer { session.stop() }
        await session.reload()
        let chart = try #require(session.tree)
        let renderer = ImageRenderer(content: AppletChartView(node: chart, session: session)
            .frame(width: 350, height: 220).background(Color.white))
        let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        var red = Set<Int>()
        var green = Set<Int>()
        for row in 0..<bitmap.pixelsHigh {
            for column in 0..<bitmap.pixelsWide {
                guard let rgb = bitmap.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB) else { continue }
                if rgb.redComponent > 0.8 && rgb.greenComponent < 0.25 { red.insert(row) }
                if rgb.greenComponent > 0.8 && rgb.redComponent < 0.25 { green.insert(row) }
            }
        }
        #expect(red.count > 5)
        #expect(green.count > 5)
        let redMin = try #require(red.min())
        let greenMin = try #require(green.min())
        let redMax = try #require(red.max())
        let greenMax = try #require(green.max())
        // Nonlinear transforms can put equivalent values on opposite sides of a pixel boundary.
        #expect(abs(redMin - greenMin) <= 1)
        #expect(abs(redMax - greenMax) <= 1)
    }

    @Test func chartTechniquesGalleryLoadsThroughLua() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let script = root.appendingPathComponent("Packages/lua-metal/Gallery/Applets/ChartTechniques.lua")
        let folder = try TemporaryFolder()
        let session = AppletSession(script: script, files: folder.url)
        defer { session.stop() }
        await session.reload()
        let tree = try #require(session.tree, "\(session.problem?.message ?? "")")
        let charts = tree.flattened.filter { $0.kind == .chart }
        #expect(charts.contains { $0.string("y2_format") == "percent" })
        #expect(charts.contains { $0.string("selection") == "brush" })
        #expect(charts.contains { $0.string("camera_projection") == "perspective" })
        let volume = try #require(session.node("station_volume"))
        #expect(volume.chartPresentation.annotations.first?.z == .number(220))
        #expect(volume.chartPresentation.legendEntries?.first?.content?.kind == .text)
        #expect(charts.contains { $0.handlers.contains("plot_zoom") })
        #expect(charts.contains { $0.handlers.contains("plot_hover") })
    }

    @Test func acceptsLargeCollectionWithManySeries() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            local rows = {}
            for i = 1, 6200 do rows[i] = {x=i, y=i%20, channel=i%32} end
            function render()
              return ui.chart{id="chart", vectorized=true,
                ui.point{id="points", data=rows, series="channel"}}
            end
            """, to: "collection.lua")
        let session = AppletSession(script: script, files: folder.url)
        defer { session.stop() }
        await session.reload()
        #expect(session.problem == nil)
        let chart = try #require(session.node("chart"))
        #expect(chart.children.first?.points.count == 6200)
        #expect(AppletChart.seriesNames(in: chart).count == 32)
    }
}
