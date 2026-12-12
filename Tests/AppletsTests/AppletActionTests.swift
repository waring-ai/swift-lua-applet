import Foundation
import Testing
@testable import Applets

/// A host acting on an applet's elements on the person's behalf, as an agent does.
@MainActor
struct AppletActionTests {
    // MARK: - Tapping

    @Test func tappingRunsTheHandlerAndWaitsForTheNextRender() async throws {
        let session = try await load("""
            local taps = 0
            function render()
              return ui.vstack{
                ui.text{ "taps " .. taps, id = "out" },
                ui.button{ "Tap", id = "tap", on_tap = function() taps = taps + 1 end },
                ui.button{ "Off", id = "off", disabled = true, on_tap = function() taps = 100 end },
                ui.button{ "Mute", id = "mute" },
                ui.hstack{ id = "card", on_tap = function() taps = taps + 10 end, ui.text{ "card" } },
              }
            end
            """)

        #expect(try await session.perform(.tap, on: "tap") == .done)
        #expect(session.node("out")?.string("label") == "taps 1")
        try await session.perform(.tap, on: "card")
        #expect(session.node("out")?.string("label") == "taps 11")

        await #expect(throws: AppletActionError.self) { try await session.perform(.tap, on: "off") }
        await #expect(throws: AppletActionError.self) { try await session.perform(.tap, on: "mute") }
        do {
            try await session.perform(.tap, on: "nowhere")
            Issue.record("A missing element was tapped")
        } catch let error as AppletActionError {
            #expect(error.message.contains("no element with the id 'nowhere'"))
        }
        #expect(session.node("out")?.string("label") == "taps 11")
        session.stop()
    }

    @Test func anElementThatAsksForConfirmationWaitsForThePerson() async throws {
        let session = try await load("""
            local deleted = false
            function render()
              return ui.vstack{
                ui.text{ deleted and "gone" or "here", id = "out" },
                ui.button{ "Delete", id = "delete", style = "destructive", confirm = "Delete every row?",
                  on_tap = function() deleted = true end },
              }
            end
            """)

        let outcome = try await session.perform(.tap, on: "delete")

        #expect(outcome == .awaitingConfirmation(question: "Delete every row?"))
        #expect(session.confirmationQuestion == "Delete every row?")
        #expect(session.node("out")?.string("label") == "here")
        session.stop()
    }

    // MARK: - Setting values

    @Test func settingAControlRunsItsChangeHandlerAtOnce() async throws {
        let session = try await load("""
            local heard = "-"
            function render()
              return ui.vstack{
                ui.text{ heard, id = "out" },
                ui.textfield{ id = "name", on_change = function(value) heard = "name " .. value end },
                ui.toggle{ "On", id = "on", on_change = function(value) heard = "on " .. tostring(value) end },
                ui.slider{ id = "level", min = 0, max = 10, on_change = function(value) heard = "level " .. value end },
                ui.picker{ "Size", id = "size", options = { "S", "M" }, on_change = function(v) heard = "size " .. v end },
              }
            end
            """)

        try await session.perform(.set(.string("Ada")), on: "name")
        #expect(session.node("out")?.string("label") == "name Ada")
        try await session.perform(.set(.bool(true)), on: "on")
        #expect(session.node("out")?.string("label") == "on true")
        try await session.perform(.set(.number(42)), on: "level")
        #expect(session.value(of: "level") == .number(10))
        #expect(session.node("out")?.string("label") == "level 10.0")
        try await session.perform(.set(.string("M")), on: "size")
        #expect(session.node("out")?.string("label") == "size M")

        await #expect(throws: AppletActionError.self) { try await session.perform(.set(.number(3)), on: "name") }
        await #expect(throws: AppletActionError.self) { try await session.perform(.set(.string("XL")), on: "size") }
        await #expect(throws: AppletActionError.self) { try await session.perform(.set(.string("x")), on: "out") }
        #expect(session.value(of: "size") == .string("M"))
        session.stop()
    }

    @Test func valuesTakeTheShapeTheControlWouldWrite() async throws {
        let session = try await load("""
            function render()
              return ui.vstack{
                ui.textfield{ id = "count", format = "number", min = 0, max = 5 },
                ui.datepicker{ id = "due" },
                ui.datepicker{ id = "alarm", components = "time" },
                ui.colorpicker{ id = "tint" },
                ui.tabs{ id = "view", ui.tab{ "One" }, ui.tab{ "Two", value = "second" } },
                ui.disclosure{ "More", id = "more", ui.text{ "inside" } },
              }
            end
            """)

        try await session.perform(.set(.string("9")), on: "count")
        #expect(session.value(of: "count") == .number(5))
        try await session.perform(.set(.null), on: "count")
        #expect(session.value(of: "count") == .null)
        try await session.perform(.set(.string("2026-12-24")), on: "due")
        #expect(session.value(of: "due") == .string("2026-12-24"))
        try await session.perform(.set(.string("7:05")), on: "alarm")
        #expect(session.value(of: "alarm") == .string("07:05:00"))
        try await session.perform(.set(.string("#ff8000")), on: "tint")
        #expect(session.value(of: "tint") == .string("#FF8000"))
        try await session.perform(.set(.string("second")), on: "view")
        #expect(session.value(of: "view") == .string("second"))
        try await session.perform(.set(.bool(true)), on: "more")
        #expect(session.outline.contains("inside"))

        await #expect(throws: AppletActionError.self) { try await session.perform(.set(.string("soon")), on: "due") }
        await #expect(throws: AppletActionError.self) { try await session.perform(.set(.string("red")), on: "tint") }
        await #expect(throws: AppletActionError.self) { try await session.perform(.set(.string("Two")), on: "view") }
        session.stop()
    }

    @Test func picksInTablesAndChartsMustBeRowsTheyDraw() async throws {
        let session = try await load("""
            local rows = { { id = 1, name = "Ada" }, { id = 2, name = "Lin" }, { id = 3, name = "Kim" } }
            function render()
              return ui.vstack{
                ui.table{ id = "one", data = rows, key = "id", selectable = true, ui.column{ "Name", field = "name" } },
                ui.table{ id = "many", data = rows, key = "id", selectable = "multiple", ui.column{ "Name", field = "name" } },
                ui.table{ id = "none", data = rows, key = "id", ui.column{ "Name", field = "name" } },
                ui.chart{ id = "chart", selectable = true, ui.bar{ data = rows, x = "name", y = "id" } },
                ui.text{ "picked " .. tostring(ui.get("one")) .. " " .. tostring(ui.get("chart")), id = "out" },
              }
            end
            """)

        try await session.perform(.set(.number(2)), on: "one")
        try await session.perform(.set(.list([.number(1), .number(3)])), on: "many")
        try await session.perform(.set(.string("Kim")), on: "chart")

        #expect(session.value(of: "many") == .list([.number(1), .number(3)]))
        #expect(session.node("out")?.string("label") == "picked 2 Kim")
        await #expect(throws: AppletActionError.self) { try await session.perform(.set(.number(9)), on: "one") }
        await #expect(throws: AppletActionError.self) { try await session.perform(.set(.number(1)), on: "none") }
        await #expect(throws: AppletActionError.self) { try await session.perform(.set(.string("Zed")), on: "chart") }
        session.stop()
    }

    // MARK: - Submitting

    @Test func submittingGivesTheFieldItsValueThenRunsTheHandler() async throws {
        let session = try await load("""
            local added = {}
            function render()
              return ui.vstack{
                ui.textfield{ id = "new", on_submit = function(text) added[#added + 1] = text; ui.set("new", "") end },
                ui.textfield{ id = "plain" },
                ui.text{ table.concat(added, ","), id = "out" },
              }
            end
            """)

        try await session.perform(.submit(.string("milk")), on: "new")
        try await session.perform(.submit(.string("eggs")), on: "new")

        #expect(session.node("out")?.string("label") == "milk,eggs")
        #expect(session.value(of: "new") == .string(""))
        await #expect(throws: AppletActionError.self) { try await session.perform(.submit(nil), on: "plain") }
        session.stop()
    }

    // MARK: - Inputs from JSON

    @Test func inputsReadFromJSONKeepBooleansApartFromNumbers() throws {
        let decoded = try JSONSerialization.jsonObject(with: Data(#"[true, 1, 2.5, "a", null, [false]]"#.utf8))
        #expect(AppletInput(json: decoded) == .list([
            .bool(true), .number(1), .number(2.5), .string("a"), .null, .list([.bool(false)]),
        ]))
        #expect(AppletInput(json: ["key": "value"]) == nil)
    }

    // MARK: - Private helpers

    private func load(_ source: String) async throws -> AppletSession {
        let session = AppletSession(source: source, name: "Actions")
        await session.reload()
        try #require(session.problem == nil, "\(session.problem?.message ?? "")")
        return session
    }
}
