import Foundation
import Testing
@testable import Applets

@MainActor
struct AppletStateTests {
    @Test func assignmentsSurviveReloadAndReopeningAndStayWithTheirApplet() async throws {
        let folder = try TemporaryFolder()
        let source = """
            State.opens = (State.opens or 0) + 1
            function render()
              return ui.button{ State.opens .. "/" .. (State.settings or { labels = {"new"} }).labels[1],
                id = "save", on_tap = function()
                  State.settings = { labels = {"saved"}, enabled = false }
                end }
            end
            """
        let script = try folder.write(source, to: "Applets/Main.lua")
        func open(_ url: URL) async -> AppletSession {
            let session = AppletSession(
                script: url,
                files: folder.url,
                stateStore: AppletStateStore(script: url, root: folder.url)
            )
            await session.reload()
            return session
        }
        let first = await open(script)
        #expect(first.node("save")?.string("label") == "1/new")
        await first.send(AppletEvent(elementID: "save", name: "tap"))
        #expect(first.node("save")?.string("label") == "1/saved")
        await first.reload()
        #expect(first.node("save")?.string("label") == "2/saved")
        first.stop()
        let other = await open(try folder.write(source, to: "Applets/Other.lua"))
        #expect(other.node("save")?.string("label") == "1/new")
        other.stop()
        let reopened = await open(script)
        #expect(reopened.node("save")?.string("label") == "3/saved")
        reopened.stop()
    }

    @Test func checkingAndInvalidAssignmentsPreserveSavedState() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            assert(State.flag == false)
            assert(not pcall(function() State.flag = { [8] = "sparse" } end))
            assert(State.flag == false)
            State.flag = nil
            assert(State.flag == nil)
            State.flag = 8
            function render() return ui.text{ State.flag } end
            """, to: "Applets/Main.lua")
        var saved = AppletStateStore(script: script, root: folder.url)
        try saved.write(.bool(false), for: "flag")
        let check = AppletSession(
            script: script,
            files: folder.url,
            stateStore: AppletStateStore(script: script, root: folder.url, preview: true)
        )
        await check.reload()
        #expect(check.problem == nil)
        #expect(try saved.read("flag") == .bool(false))
        check.stop()
        try saved.write(.nil, for: "flag")
        try saved.write(.nil, for: "flag")
        #expect(try saved.read("flag") == .nil)
    }
}
