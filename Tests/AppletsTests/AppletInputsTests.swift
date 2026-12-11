import Foundation
import Testing
@testable import Applets

@MainActor
struct AppletInputsTests {
    // MARK: - Date pickers

    @Test func aDatePickerHoldsISOTextInTheShapeOfItsComponents() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            heard = "none"
            function render()
              return ui.vstack{
                ui.datepicker{ "Due", id = "due", value = "2026-12-10T09:15", min = "2026-01-01", max = "2027-12-31",
                  on_change = function(value) heard = value end },
                ui.datepicker{ "Alarm", id = "alarm", components = "time", value = "7:05", style = "field" },
                ui.datepicker{ "Start", id = "start", components = "datetime", value = "2026-12-10", style = "graphical" },
                ui.datepicker{ "Unset", id = "unset" },
                ui.text{ heard .. " " .. tostring(ui.get("due")) .. " " .. tostring(ui.get("unset")), id = "heard" },
              }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem == nil)

        let due = try #require(session.node("due"))
        #expect(session.value(for: due) == .string("2026-12-10"))
        #expect(session.value(for: try #require(session.node("alarm"))) == .string("07:05:00"))
        #expect(session.value(for: try #require(session.node("start"))) == .string("2026-12-10T00:00:00"))
        #expect(session.value(for: try #require(session.node("unset"))) == .null)
        // Values reach the script from the render after a control is first drawn.
        await session.send(nil)
        #expect(session.node("heard")?.string("label") == "none 2026-12-10 nil")

        session.setValue(.string("2026-12-24"), for: due)
        try await settled { session.node("heard")?.string("label") == "2026-12-24 2026-12-24 nil" }
        session.stop()
    }

    @Test func aDatePickerRefusesTextThatIsNoDate() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render() return ui.datepicker{ id = "due", value = "next tuesday" } end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem?.message.contains("value on ui.datepicker 'due' must be ISO 8601 text") == true)

        try folder.write("""
            function render() return ui.datepicker{ id = "due", components = "week" } end
            """, to: "Applets/Main.lua")
        await session.reload()
        #expect(session.problem?.message.contains("components on ui.datepicker 'due'") == true)
        session.stop()
    }

    @Test func dateTextRoundTripsInLocalTime() throws {
        let moment = try #require(AppletDateValue.date(from: "2026-12-10T14:30:05"))
        #expect(AppletDateValue.text(for: moment, .datetime) == "2026-12-10T14:30:05")
        #expect(AppletDateValue.text(for: moment, .date) == "2026-12-10")
        #expect(AppletDateValue.text(for: moment, .time) == "14:30:05")

        let day = try #require(AppletDateValue.date(from: "2026-03-01"))
        let time = try #require(AppletDateValue.date(from: "18:45", on: day))
        #expect(AppletDateValue.text(for: time, .datetime) == "2026-03-01T18:45:00")
        #expect(AppletDateValue.date(from: "2026-02-30") == nil)
        #expect(AppletDateValue.date(from: "") == nil)
    }

    @Test func aDateReadsOnTheDayItsZoneSkipsMidnight() throws {
        // Daylight saving starts at midnight on 6 September 2026 in Santiago, so 00:00 does not exist that day.
        let santiago = try #require(TimeZone(identifier: "America/Santiago"))
        let moment = try #require(AppletDateValue.date(from: "2026-09-06", in: santiago))
        #expect(AppletDateValue.text(for: moment, .date, in: santiago) == "2026-09-06")
        let skipped = try #require(AppletDateValue.date(from: "2026-09-06T00:30:00", in: santiago))
        #expect(AppletDateValue.text(for: skipped, .date, in: santiago) == "2026-09-06")
        #expect(AppletDateValue.date(from: "2026-02-30", in: santiago) == nil)
    }

    // MARK: - Colour pickers

    @Test func aColorPickerHoldsHexAndReportsChanges() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            heard = "none"
            function render()
              return ui.vstack{
                ui.colorpicker{ "Tint", id = "tint", value = "#ff8000", on_change = function(value) heard = value end },
                ui.colorpicker{ "Fill", id = "fill", supports_opacity = true },
                ui.text{ heard .. " " .. tostring(ui.get("tint")), id = "heard" },
              }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem == nil)

        let tint = try #require(session.node("tint"))
        #expect(session.value(for: tint) == .string("#FF8000"))
        #expect(session.value(for: try #require(session.node("fill"))) == .string("#000000FF"))

        session.setValue(.string("#102030"), for: tint)
        try await settled { session.node("heard")?.string("label") == "#102030 #102030" }

        try folder.write("""
            function render() return ui.colorpicker{ id = "tint", value = "accent" } end
            """, to: "Applets/Main.lua")
        await session.reload()
        #expect(session.problem?.message.contains("value on ui.colorpicker 'tint' must be a colour") == true)
        session.stop()
    }

    @Test func colourTextRoundTripsAndClampsWideColours() throws {
        let orange = try #require(AppletColorValue.components(from: "#FF800080"))
        #expect(AppletColorValue.text(for: orange, includesOpacity: true) == "#FF800080")
        #expect(AppletColorValue.text(for: orange, includesOpacity: false) == "#FF8000")
        let wide = AppletColorValue.Components(red: 1.2, green: -0.1, blue: 0.5)
        #expect(AppletColorValue.text(for: wide, includesOpacity: false) == "#FF0080")
        #expect(AppletColorValue.components(from: "#12345") == nil)
        #expect(AppletColorValue.components(from: "red") == nil)
    }

    // MARK: - Text fields

    @Test func aSecureFieldIsReadLikeATextFieldButHiddenFromTheOutline() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.vstack{
                ui.textfield{ "Token", id = "token", secure = true, style = "plain" },
                ui.textfield{ "Find", id = "find", style = "search", placeholder = "Search" },
                ui.text{ tostring(#(ui.get("token") or "")), id = "echo" },
              }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem == nil)

        let token = try #require(session.node("token"))
        session.setValue(.string("hunter2"), for: token)
        await session.send(nil)
        #expect(session.node("echo")?.string("label") == "7")
        #expect(!session.outline.contains("hunter2"))
        #expect(session.outline.contains(#"textfield #token "Token" value="•••""#))
        session.stop()
    }

    @Test func aNumberFieldHoldsALuaNumberWithinItsBounds() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            heard = "none"
            function render()
              local count = ui.get("count")
              return ui.vstack{
                ui.textfield{ "Count", id = "count", format = "number", value = "12", min = 0, max = 10,
                  on_change = function(value) heard = math.type(value) .. " " .. value end },
                ui.textfield{ "Empty", id = "empty", format = "number" },
                ui.text{ tostring(math.type(count)) .. " " .. tostring(count), id = "count_text" },
                ui.text{ heard .. " " .. tostring(ui.get("empty")), id = "heard" },
              }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem == nil)

        let count = try #require(session.node("count"))
        #expect(session.value(for: count) == .number(10))
        await session.send(nil)
        #expect(session.node("count_text")?.string("label") == "integer 10")
        #expect(session.node("heard")?.string("label") == "none nil")

        session.setValue(.number(2.5), for: count)
        try await settled { session.node("heard")?.string("label") == "float 2.5 nil" }
        session.stop()
    }

    @Test func numberEntryReadsOnlyFiniteNumbersAndClamps() {
        let node = AppletNode(id: "n", kind: .textfield, props: ["min": .number(-1), "max": .number(5)])
        #expect(AppletNumberEntry.number(from: " 4.5 ") == 4.5)
        #expect(AppletNumberEntry.number(from: "abc") == nil)
        #expect(AppletNumberEntry.number(from: "inf") == nil)
        #expect(AppletNumberEntry.clamped(9, for: node) == 5)
        #expect(AppletNumberEntry.clamped(-3, for: node) == -1)
    }

    // MARK: - Toggles and pickers

    @Test func togglesAndPickersTakeTheirStyles() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.vstack{
                ui.toggle{ "Live", id = "live", style = "switch", value = true },
                ui.toggle{ "Pin", id = "pin", style = "button" },
                ui.picker{ "Size", id = "size", style = "radio", options = { "S", "M", "L" }, value = "M" },
                ui.picker{ "Mode", id = "mode", style = "inline", options = { "a", "b" } },
              }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem == nil)
        #expect(session.node("live")?.string("style") == "switch")
        #expect(session.value(for: try #require(session.node("live"))) == .bool(true))
        #expect(session.value(for: try #require(session.node("size"))) == .string("M"))
        #expect(session.value(for: try #require(session.node("mode"))) == .string("a"))
        session.stop()
    }

    // MARK: - Control groups

    @Test func aControlGroupHoldsOnlyButtonsAndMenus() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.controlgroup{ id = "nav", ui.button{ "Back" }, ui.divider{} }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem?.message.contains("ui.controlgroup holds only ui.button and ui.menu, not ui.divider") == true)
        session.stop()
    }

    @Test func aControlGroupsButtonsAndMenuItemsRunTheirHandlers() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            picked = "none"
            function render()
              return ui.vstack{
                ui.controlgroup{ "Navigate", id = "nav",
                  ui.button{ id = "back", symbol = "chevron.left", on_tap = function() picked = "back" end },
                  ui.button{ id = "forward", symbol = "chevron.right", disabled = true },
                  ui.menu{ "More", id = "more",
                    ui.button{ "Home", id = "home", on_tap = function() picked = "home" end },
                  },
                },
                ui.text{ picked, id = "picked" },
              }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem == nil)
        #expect(session.node("nav")?.children.map(\.kind) == [.button, .button, .menu])

        await session.send(AppletEvent(elementID: "back", name: "tap"))
        #expect(session.node("picked")?.string("label") == "back")
        await session.send(AppletEvent(elementID: "home", name: "tap"))
        #expect(session.node("picked")?.string("label") == "home")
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
