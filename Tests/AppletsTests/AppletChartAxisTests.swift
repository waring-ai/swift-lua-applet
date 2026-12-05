import Foundation
import Testing
@testable import Applets

@MainActor
struct AppletChartAxisTests {
    @Test func resolvesDatesAndExplicitAxisValues() async throws {
        let session = try await load("""
            function render()
              return ui.chart{
                id = "timeline", x_type = "date", x_format = "MMM d", y_format = "percent",
                x_min = "2026-03-01", x_max = "2026-04-01", x_ticks = {"2026-03-01", "2026-03-15"},
                x_grid = {"2026-03-08"}, y_grid = false, y_ticks = {0, 0.5, 1},
                scroll = "x", x_window = 604800, x_scroll = "2026-03-08", x_snap = "day",
                ui.line{ data = {{x = "2026-03-08", y = 0.5}} },
              }
            end
            """)
        defer { session.stop() }
        #expect(session.problem == nil)
        let chart = try #require(session.node("timeline"))
        let x = AppletChartAxisOptions(chart: chart, name: "x")
        let y = AppletChartAxisOptions(chart: chart, name: "y")
        let march8 = try #require(AppletChart.date("2026-03-08"))
        #expect(x.dates?.lowerBound == AppletChart.date("2026-03-01"))
        #expect(x.dates?.upperBound == AppletChart.date("2026-04-01"))
        #expect(x.ticks?.count == 2)
        #expect(x.grid == [.date(march8)])
        #expect(x.scrollStart == .date(march8))
        #expect(x.window == 604800)
        #expect(x.dateSnap?.hour == 0)
        #expect(y.ticks == [.number(0), .number(0.5), .number(1)])
        #expect(!y.showsGrid)
    }

    @Test func logarithmicAxisRequiresPositiveCoordinates() async throws {
        let session = try await load("""
            function render()
              return ui.chart{
                id = "measures", y_scale = "log",
                ui.point{ data = {{x = 1, y = 0}, {x = 2, y = 10}} },
              }
            end
            """)
        defer { session.stop() }
        #expect(session.problem?.message.contains("logarithmic y values must be positive") == true)
    }

    @Test(arguments: [
        ("x_scale='power', x_exponent=0", "x_exponent must be finite and positive"),
        ("x_scale='sqrt', x_ticks={-1,4}", "x values must be nonnegative"),
        ("y2_scale='log', y2_min=0", "logarithmic y2 values must be positive"),
    ])
    func rejectsInvalidNumericScaleConfiguration(configuration: (String, String)) async throws {
        let (options, message) = configuration
        let session = try await load("""
            function render()
              return ui.chart{\(options), ui.point{data={{x=1,y=5}}}}
            end
            """)
        defer { session.stop() }
        #expect(session.problem?.message.contains(message) == true)
    }

    @Test func projects3DValuesAndTicksThroughEachNumericScale() async throws {
        let session = try await load("""
            function render()
              return ui.chart{id="chart", dimension=3, selection="point",
                x_scale="log", y_scale="sqrt", z_scale="power", z_exponent=2,
                x_min=1, x_max=100, y_min=0, y_max=36, z_min=0, z_max=10,
                x_ticks={10}, y_ticks={9}, z_ticks={5},
                annotations={{x=10, y=9, z=5, label="Same position"}},
                ui.point{data={{x=10,y=9,z=5}}}}
            end
            """)
        defer { session.stop() }
        let chart = try #require(session.node("chart"), "\(session.problem?.message ?? "")")
        let data = AppletChart3DData(node: chart)
        let axes = ["x", "y", "z"]
        let projection = AppletChart3DProjection(
            domains: axes.map(data.domain),
            scales: axes.map { AppletChartAxisOptions(chart: chart, name: $0).numericScale },
            size: CGSize(width: 350, height: 220),
            azimuth: 0,
            inclination: 0,
            isPerspective: false
        )
        let point = try #require(chart.children.first?.points.first)
        let z = try #require(point.z)
        let position = try #require(projection.normalized(SIMD3(point.x.number, point.y.number, z.number)))
        #expect(abs(position.x) < 1e-10)
        #expect(abs(position.y) < 1e-10)
        #expect(position.z == -0.25)
        for (index, axis) in axes.enumerated() {
            let tick = try #require(chart.chartAxisValues[axis + "_ticks"]?.first)
            #expect(abs(projection.normalize(tick.number, on: index) - position[index]) < 1e-10)
            #expect(abs(projection.source(at: position[index], on: index) - tick.number) < 1e-10)
        }
    }

    @Test func resolvesRecurringTicksAndSymmetricLogOnPrimaryAndSecondaryAxes() async throws {
        let session = try await load("""
            function render()
              return ui.vstack{
                ui.chart{id="chart", x_type="date", x_ticks="month", x_tick_count=2,
                  x_min="2026-01-01", x_max="2026-07-01", x_label_orientation="vertical",
                  x_label_collision="truncate", y_scale="symlog", y_slope=0.5,
                  y_min=-10, y_max=10, y_ticks=5, y2_scale="symmetricLog",
                  y2_min=-100, y2_max=100, y2_ticks=50,
                  ui.point{data={{x="2026-03-15",y=-2}}},
                  ui.point{y_axis="secondary",data={{x="2026-02-01",y=-50}}},
                },
                ui.chart{id="three", dimension=3, z_scale="symlog", z_slope=2,
                  z_min=-10, z_max=10, z_ticks=5, ui.point{data={{x=1,y=2,z=-3}}}},
              }
            end
            """)
        defer { session.stop() }
        let chart = try #require(session.node("chart"), "\(session.problem?.message ?? "")")
        let x = AppletChartAxisOptions(chart: chart, name: "x")
        let y = AppletChartAxisOptions(chart: chart, name: "y")
        let y2 = AppletChartAxisOptions(chart: chart, name: "y2")
        let dateTicks = try #require(x.resolvedTicks())
        let calendar = Calendar.current
        #expect(dateTicks.count >= 3)
        #expect(zip(dateTicks, dateTicks.dropFirst()).allSatisfy {
            calendar.dateComponents([.month], from: $0.date, to: $1.date).month == 2
        })
        #expect(x.projectedLabelRotation == -90)
        #expect(y.resolvedTicks() == [-10, -5, 0, 5, 10].map(AppletChartValue.number))
        #expect(y2.resolvedTicks() == [-100, -50, 0, 50, 100].map(AppletChartValue.number))
        #expect(abs(y.numericScale.transform(-2) + log(2)) < 1e-10)
        #expect(abs(y.numericScale.inverse(y.numericScale.transform(-2)) + 2) < 1e-10)
        let secondary = try #require(AppletChartSecondaryAxis(chart: chart))
        #expect(secondary.project(0) == 0)
        #expect(abs(secondary.source(at: secondary.project(-50)) + 50) < 1e-10)

        let three = try #require(session.node("three"))
        let z = AppletChartAxisOptions(chart: three, name: "z")
        #expect(z.numericScale == .symmetricLog(2))
        #expect(z.resolvedTicks() == [-10, -5, 0, 5, 10].map(AppletChartValue.number))
    }

    @Test func denseRecurringTicksSpanTheSecondaryOrProjectedDomain() {
        let ticks = AppletChartTickStride.numbers(in: -1_000...1_000, step: 0.1)
        #expect(ticks.count <= 200)
        #expect(ticks.first?.number ?? 0 < -990)
        #expect(ticks.last?.number ?? 0 > 990)
        #expect(ticks.contains(.number(0)))
        #expect(AppletChartTickStride.boundedStep(1, span: 10) == 1)
    }

    @Test(arguments: [
        ("x_scale='symlog', x_slope=0", "x_slope must be finite and positive"),
        ("y_ticks=0", "y_ticks stride must be finite and positive"),
        ("y_ticks='week'", "y_ticks stride must be finite and positive"),
        ("y_tick_count=2", "y_tick_count must be a positive integer"),
        ("x_label_orientation='diagonal'", "x_label_orientation must be one of"),
        ("y_label_collision=false", "y_label_collision must be one of"),
    ])
    func rejectsInvalidAxisPresentation(configuration: (String, String)) async throws {
        let (options, message) = configuration
        let session = try await load("""
            function render()
              return ui.chart{\(options), ui.point{data={{x=1,y=5}}}}
            end
            """)
        defer { session.stop() }
        #expect(session.problem?.message.contains(message) == true)
    }

    @Test func scrollPositionsCanBeReadAndWrittenFromLua() async throws {
        let session = try await load("""
            function render()
              return ui.vstack{
                ui.chart{ id = "chart", scroll = "x", x_scroll_id = "position", x_scroll = 2, x_window = 5,
                  ui.line{ data = {{x = 1, y = 2}, {x = 10, y = 4}} },
                },
                ui.text{ id = "report", tostring(ui.get("position")) },
                ui.button{ id = "jump", on_tap = function() ui.set("position", 8) end },
              }
            end
            """)
        defer { session.stop() }
        #expect(session.problem == nil)
        #expect(session.values["position"] == .number(2))
        session.setChartScrollPosition(.number(5), id: "position")
        await session.send(nil)
        #expect(session.node("report")?.string("label") == "5")
        await session.send(AppletEvent(elementID: "jump", name: "tap"))
        #expect(session.values["position"] == .number(8))
        #expect(session.node("report")?.string("label") == "8")
    }

    @Test func rangeAndPointSelectionsReachLua() async throws {
        let session = try await load("""
            function render()
              return ui.vstack{
                ui.chart{ id = "range", selection = "range",
                  on_change = function(value)
                    report = string.format("%g to %g", value.lower, value.upper)
                  end,
                  ui.line{ data = {{x = 1, y = 2}, {x = 5, y = 4}} },
                },
                ui.chart{ id = "point", selection = "point",
                  on_change = function(value)
                    report = string.format("%s #%d: %g, %g", value.mark, value.row, value.x, value.y)
                  end,
                  ui.point{ id = "samples", data = {{x = 1, y = 2}, {x = 1, y = 4}} },
                },
                ui.text{ id = "report", report or "" },
              }
            end
            """)
        defer { session.stop() }
        let range = try #require(AppletChartSelection.range(from: .number(5), to: .number(2)))
        await session.send(AppletEvent(elementID: "range", name: "change", value: range))
        #expect(session.problem == nil)
        #expect(session.node("report")?.string("label") == "2 to 5")
        let chart = try #require(session.node("point"))
        let mark = try #require(chart.children.first)
        try #require(mark.points.count == 2)
        let point = mark.points[1]
        let key = AppletChartSelection(chart).key(for: point, in: mark, at: 1)
        #expect(AppletChartSelection.rows(at: key, in: chart).first?.point == point)
        await session.send(AppletEvent(elementID: "point", name: "change", value: key))
        #expect(session.problem == nil)
        #expect(session.node("report")?.string("label") == "samples #2: 1, 4")
    }

    @Test func structuredSelectionsCanBeInitializedAndRoundTripThroughSetAndGet() async throws {
        let session = try await load("""
            function render()
              return ui.vstack{
                ui.chart{ id = "timeline", selection = "range", x_type = "date",
                  value = { lower = "2026-03-01", upper = "2026-03-02" },
                  ui.line{ data = {{x = "2026-03-01", y = 2}, {x = "2026-03-02", y = 3}} },
                },
                ui.chart{ id = "point", selection = "point", x_type = "date",
                  value = { mark = "observations", row = 2, x = "2026-03-02", y = 4 },
                  ui.point{ id = "observations", data = {{x = "2026-03-01", y = 2}, {x = "2026-03-02", y = 4}} },
                },
                ui.button{ id = "copy", on_tap = function()
                  ui.set("timeline", ui.get("timeline"))
                  ui.set("point", ui.get("point"))
                end },
              }
            end
            """)
        defer { session.stop() }
        #expect(session.problem == nil)

        let start = try #require(AppletChart.date("2026-03-01"))
        let end = try #require(AppletChart.date("2026-03-02"))
        let range = AppletValue.chartRange(lower: start.timeIntervalSince1970, upper: end.timeIntervalSince1970)
        let point = AppletValue.chartPoint(mark: "observations", row: 1, x: .date(end), y: .number(4))
        #expect(session.values["timeline"] == range)
        #expect(session.values["point"] == point)

        await session.send(AppletEvent(elementID: "copy", name: "tap"))
        #expect(session.problem == nil)
        #expect(session.values["timeline"] == range)
        #expect(session.values["point"] == point)
    }

    private func load(_ source: String) async throws -> AppletSession {
        let folder = try TemporaryFolder()
        let script = try folder.write(source, to: "axes.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        return session
    }
}
