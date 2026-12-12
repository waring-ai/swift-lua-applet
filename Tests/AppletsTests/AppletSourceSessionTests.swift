import Foundation
import Testing
@testable import Applets

/// Sessions made from script text, for hosts that keep scripts somewhere other than files.
@MainActor
struct AppletSourceSessionTests {
    @Test func aScriptGivenAsTextLoadsAndRendersWithNoFile() async throws {
        let session = AppletSession(source: """
            local count = 0
            function render()
              return ui.vstack{
                ui.text{ "Count " .. count, id = "count" },
                ui.button{ "Add", id = "add", on_tap = function() count = count + 1 end },
              }
            end
            """, name: "Counter")
        await session.reload()

        #expect(session.problem == nil)
        #expect(session.scriptURL == nil)
        #expect(session.outline.contains("text #count \"Count 0\""))
        try await session.perform(.tap, on: "add")
        #expect(session.outline.contains("text #count \"Count 1\""))
        session.stop()
    }

    @Test func withoutFilesAScriptHasNoFsRequireOrStateButKeepsJSON() async throws {
        let session = AppletSession(source: """
            local seen = {}
            seen[#seen + 1] = "fs=" .. tostring(fs)
            seen[#seen + 1] = "State=" .. tostring(State)
            local ok, message = pcall(require, "lib.stats")
            seen[#seen + 1] = "require=" .. tostring(ok) .. ":" .. message
            seen[#seen + 1] = "json=" .. json.encode(json.decode('{"a":[1,2]}'))
            function render() return ui.text{ table.concat(seen, " | "), id = "seen" } end
            """, name: "Bare")
        await session.reload()

        #expect(session.problem == nil)
        let label = try #require(session.node("seen")?.string("label"))
        #expect(label.contains("fs=nil"))
        #expect(label.contains("State=nil"))
        #expect(label.contains("require=false:"))
        #expect(label.contains("require is not available: this applet has no files to load modules from"))
        #expect(label.contains(#"json={"a":[1,2]}"#))
        session.stop()
    }

    @Test func aScriptGivenAsTextReachesTheFilesItIsGiven() async throws {
        let folder = try TemporaryFolder()
        try folder.write("hello from a file", to: "notes.txt")
        try folder.write("return { greeting = 'from a module' }", to: "lib/words.lua")
        let session = AppletSession(source: """
            local words = require("lib.words")
            function render()
              return ui.text{ fs.read("notes.txt") .. " / " .. words.greeting, id = "out" }
            end
            """, name: "Reader", files: folder.url)
        await session.reload()

        #expect(session.problem == nil)
        #expect(session.node("out")?.string("label") == "hello from a file / from a module")
        session.stop()
    }

    @Test func reloadingWithNewTextStartsOverAndKeepsWhatTheControlsHold() async throws {
        let session = AppletSession(source: """
            function render() return ui.vstack{ ui.textfield{ id = "name" }, ui.text{ "first", id = "which" } } end
            """, name: "Swap")
        await session.reload()
        try await session.perform(.set(.string("Ada")), on: "name")

        await session.reload(source: """
            function render()
              return ui.vstack{ ui.textfield{ id = "name" }, ui.text{ "second " .. ui.get("name"), id = "which" } }
            end
            """)

        #expect(session.problem == nil)
        #expect(session.value(of: "name") == .string("Ada"))
        #expect(session.node("which")?.string("label") == "second Ada")
        session.stop()
    }

    @Test func aScriptTooLargeToRunIsALoadProblemNamingIt() async {
        let filler = String(repeating: "-- padding\n", count: (AppletSession.maxScriptBytes / 11) + 1)
        let session = AppletSession(source: filler + "function render() return ui.text{ 'x' } end", name: "Huge")
        await session.reload()

        #expect(session.problem?.kind == .load)
        #expect(session.problem?.message.contains("Huge is larger than 256 KB") == true)
        #expect(!session.hasInterface)
        session.stop()
    }

    @Test func anInspectionOfTextReportsTheOutlineOrTheError() async {
        let good = await AppletInspection.report(source: """
            function render() return ui.button{ "Go", id = "go", on_tap = function() end } end
            """, name: "Good")
        #expect(good.contains("The script loaded and rendered."))
        #expect(good.contains("button #go \"Go\" [tap]"))

        let bad = await AppletInspection.report(source: "function render() return ui.text{ fs.read('x') } end", name: "Bad")
        #expect(bad.contains("error (render):"))
    }
}
