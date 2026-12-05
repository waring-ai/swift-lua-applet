import Foundation
import Testing
@testable import Applets

@MainActor
struct AppletChartBinsTests {
    @Test func binsAreAvailableToLuaAndRespectBoundaryValues() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              local numbers = ui.number_bins({-1, 0, 0.5, 1, 3, 5}, {thresholds = {0, 1, 2, 3}})
              assert(#numbers == 3 and numbers[1].count == 2 and numbers[2].count == 1)
              assert(numbers[3].count == 1 and numbers[3].lower == 2 and numbers[3].upper == 3)
              assert(#ui.number_bins({}) == 0)
              assert(ui.number_bins({2, 2})[1].count == 2)
              assert(#ui.number_bins({0, 10}, {count = 5}) == 5)
              local fine = ui.number_bins({0, 10}, {count = 1500})
              assert(#fine == 1500 and fine[1].count == 1 and fine[1500].count == 1)
              assert(not pcall(ui.number_bins, {0, 10}, {count = 1e15}))
              local dates = ui.date_bins({"2024-01-03", "2024-03-01"}, {unit = "month"})
              assert(#dates == 3 and dates[1].count == 1 and dates[2].count == 0 and dates[3].count == 1)
              assert(dates[1].upper == dates[2].lower)
              assert(not pcall(ui.number_bins, {0, 1}, {thresholds = {1, 1}}))
              assert(not pcall(ui.date_bins, {"1900-01-01", "2100-01-01"}, {unit = "minute"}))
              return ui.text{"Bins verified"}
            end
            """, to: "Bins.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        defer { session.stop() }
        #expect(session.problem == nil, "\(session.problem?.message ?? "")")
        #expect(session.tree?.string("label") == "Bins verified")
    }
}
