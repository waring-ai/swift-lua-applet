import Foundation
import Testing
@testable import Applets

@MainActor
struct AppletElementsTests {
    @Test func aMenuHoldsOnlyActions() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.menu{ "More", id = "more", ui.button{ "Suspend", id = "suspend" }, ui.text{ "no" } }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()

        #expect(session.problem?.message.contains("ui.menu holds only ui.button, ui.divider and ui.menu") == true)
        session.stop()
    }

    @Test func aMenuItemRunsItsHandler() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            picked = "none"
            function render()
              return ui.vstack{
                ui.menu{ "More", id = "more", control_size = "mini",
                  ui.button{ "Suspend", id = "suspend", on_tap = function() picked = "suspend" end },
                  ui.divider{},
                  ui.menu{ "Advanced", ui.button{ "Re-Onboard", id = "onboard" } },
                },
                ui.text{ picked, id = "picked" },
              }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem == nil)

        await session.send(AppletEvent(elementID: "suspend", name: "tap"))
        #expect(session.node("picked")?.string("label") == "suspend")
        #expect(session.node("more")?.string("control_size") == "mini")
        session.stop()
    }

    @Test func aPopoverIsOpenWhileItsValueIsTrueAndAHandlerClosesIt() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              local open = ui.get("seed")
              return ui.popover{ "Seed site", id = "seed", symbol = "plus",
                open and ui.textfield{ "Site", id = "site" },
                open and ui.button{ "Seed", id = "go", on_tap = function() ui.set("seed", false) end },
              }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        let popover = try #require(session.node("seed"))
        #expect(session.value(for: popover) == .bool(false))
        #expect(session.node("site") == nil)

        session.setValue(.bool(true), for: popover)
        try await settled { session.node("site") != nil }

        await session.send(AppletEvent(elementID: "go", name: "tap"))
        #expect(session.value(for: popover) == .bool(false))
        #expect(session.node("site") == nil)
        session.stop()
    }

    @Test func splitsHoldPanesAndAPinnedRootDoesNotScroll() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.vstack{ id = "root", scroll = false,
                ui.hstack{ ui.text{ "Header" } },
                ui.tabs{ id = "view", max_height = "fill",
                  ui.tab{ "Devices", scroll = false,
                    ui.hsplit{ id = "split",
                      ui.vstack{ min_width = 200, ideal_width = 260, ui.text{ "List" } },
                      ui.vsplit{ ui.text{ "Detail" }, ui.text{ "Payload" } },
                    },
                  },
                },
              }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()

        #expect(session.problem == nil)
        let root = try #require(session.tree)
        #expect(AppletSurface.fillsPane(root))
        #expect(session.node("split")?.children.map(\.kind) == [.vstack, .vsplit])
        #expect(session.node("split")?.children.first?.number("ideal_width") == 260)
        session.stop()
    }

    @Test func tableColumnsCarrySubtitlesColoursAndRowButtons() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            removed = "none"
            local rules = {
              { id = "r1", domain = "site-1", name = "Main site", mode = "Deployed" },
              { id = "r2", domain = "site-2", name = "Lab", mode = "Simulated" },
            }
            function render()
              return ui.vstack{
                ui.table{ id = "rules", data = rules, key = "id",
                  ui.column{ "Domain", field = "domain", subtitle = "name" },
                  ui.column{ "Mode", id = "mode", field = "mode", style = "badge",
                    colors = { Deployed = "ok", Simulated = "accent" } },
                  ui.column{ "", id = "delete", symbol = "xmark.circle", width = 28,
                    on_tap = function(key) removed = key end },
                },
                ui.text{ removed, id = "removed" },
              }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem == nil)

        let table = try #require(session.node("rules"))
        #expect(table.rows.map(\.subtitles.first) == [.string("Main site"), .string("Lab")])
        #expect(session.node("mode")?.tints == ["Deployed": "ok", "Simulated": "accent"])
        #expect(table.rows.map { $0.cells[2] } == [.null, .null])

        await session.send(AppletEvent(elementID: "delete", name: "tap", value: .string("r2")))
        #expect(session.node("removed")?.string("label") == "r2")
        session.stop()
    }

    @Test func adaptiveGridsAndFlowsRenderAndTakeTaps() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            picked = "none"
            function render()
              return ui.vstack{
                ui.grid{ id = "tiles", min_column_width = 96, max_column_width = 120, columns = 6, justify = "center",
                  ui.text{ "Recent", id = "heading", span = "all" },
                  ui.vstack{ id = "projects", on_tap = function() picked = "projects" end, ui.image{ "folder" } },
                },
                ui.flow{ id = "tags", spacing = 6, line_spacing = 4, align = "center",
                  on_tap = function() picked = "tags" end,
                  ui.badge{ "swift" }, ui.badge{ "lua" } },
                ui.text{ picked, id = "picked" },
              }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem == nil)

        let tiles = try #require(session.node("tiles"))
        #expect(try AppletGrid.columns(of: tiles) == .adaptive(minimum: 96, maximum: 120, limit: 6))
        #expect(try AppletGrid.justify(of: tiles) == .center)
        #expect(session.node("heading").map(AppletGrid.span) == .max)
        #expect(session.node("tags")?.kind == .flow)
        #expect(session.node("tags")?.children.count == 2)

        await session.send(AppletEvent(elementID: "projects", name: "tap"))
        #expect(session.node("picked")?.string("label") == "projects")
        await session.send(AppletEvent(elementID: "tags", name: "tap"))
        #expect(session.node("picked")?.string("label") == "tags")
        session.stop()
    }

    @Test(arguments: [
        ("ui.grid{ id = 'g', max_column_width = 100 }", "max_column_width on 'g' needs min_column_width"),
        ("ui.grid{ id = 'g', min_column_width = 4 }", "min_column_width on 'g' must be a width of at least 8 points"),
        ("ui.grid{ id = 'g', min_column_width = 100, max_column_width = 50 }", "max_column_width on 'g' must be a width no less"),
        ("ui.grid{ id = 'g', min_column_width = 100, columns = '1fr 2fr' }", "columns on 'g' must be a count when min_column_width"),
        ("ui.grid{ id = 'g', justify = 'middle' }", "justify on 'g' must be leading, center or trailing"),
        ("ui.grid{ ui.text{ 'a', id = 't', span = 'half' } }", "span on 't' must be a count of columns or \"all\""),
    ])
    func adaptiveGridSettingsAreChecked(element: String, message: String) async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("function render() return \(element) end", to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()

        #expect(session.problem?.message.contains(message) == true, "\(session.problem?.message ?? "no problem")")
        session.stop()
    }

    // MARK: - Private helpers

    private func settled(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}
