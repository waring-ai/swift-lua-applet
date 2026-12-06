import Foundation
import Testing
@testable import Applets

/// `require` as an applet sees it: modules of the project's files, run once, kept inside the files, and loaded
/// again when they change.
@MainActor
struct AppletSessionModuleTests {
    @Test func requiresModulesBesideTheScriptAndFromTheRoot() async throws {
        let folder = try TemporaryFolder()
        try folder.write("""
            local M = {}
            function M.mean(values)
              local total = 0
              for _, v in ipairs(values) do total = total + v end
              return total / #values
            end
            return M
            """, to: "Applets/lib/stats.lua")
        try folder.write("return { title = 'Shared ' .. select(1, ...) }", to: "shared/init.lua")
        let script = try folder.write("""
            local stats = require("lib.stats")
            local shared = require("shared")
            function render()
              return ui.vstack{
                ui.text{ tostring(stats.mean({ 2, 4 })), id = "mean" },
                ui.text{ shared.title, id = "title" },
                ui.text{ tostring(require("lib.stats") == stats), id = "same" },
              }
            end
            """, to: "Applets/Main.lua")

        let session = AppletSession(script: script, files: folder.url)
        await session.reload()

        #expect(session.problem == nil, "\(session.problem?.message ?? "")")
        #expect(session.node("mean")?.string("label") == "3.0")
        #expect(session.node("title")?.string("label") == "Shared shared")
        #expect(session.node("same")?.string("label") == "true")
        session.stop()
    }

    @Test func aMissingModuleSaysWhereItLooked() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write(#"local m = require("lib.missing")"#, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()

        let message = try #require(session.problem?.message)
        #expect(message.contains("applet:1:"))
        #expect(message.contains("Applets/lib/missing.lua"))
        #expect(message.contains("lib/missing/init.lua"))
        session.stop()
    }

    @Test func aModulesErrorsNameItsFileAndLine() async throws {
        let folder = try TemporaryFolder()
        try folder.write("local x = 1\nlocal y = = 2", to: "lib/broken.lua")
        try folder.write("local x = 1\nerror('boom')", to: "lib/failing.lua")
        let broken = try folder.write(#"require("lib.broken")"#, to: "Broken.lua")
        let failing = try folder.write(#"require("lib.failing")"#, to: "Failing.lua")

        let first = AppletSession(script: broken, files: folder.url)
        await first.reload()
        #expect(first.problem?.message.contains("lib/broken.lua:2:") == true, "\(first.problem?.message ?? "")")
        first.stop()

        let second = AppletSession(script: failing, files: folder.url)
        await second.reload()
        #expect(second.problem?.message.contains("lib/failing.lua:2: boom") == true, "\(second.problem?.message ?? "")")
        second.stop()
    }

    @Test func aModuleThatRequiresItselfFails() async throws {
        let folder = try TemporaryFolder()
        try folder.write(#"return require("b")"#, to: "a.lua")
        try folder.write(#"return require("a")"#, to: "b.lua")
        let script = try folder.write(#"require("a")"#, to: "Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem?.message.contains("requires itself") == true, "\(session.problem?.message ?? "")")
        session.stop()
    }

    @Test func modulesCannotLeaveTheFilesOrLoadBytecode() async throws {
        let folder = try TemporaryFolder()
        try folder.write("[core]", to: ".git/config.lua")
        try folder.write("\u{1B}Lua\u{54}", to: "binary.lua")
        let script = try folder.write("""
            local results = {}
            for _, name in ipairs({ "..secret", ".git.config", "binary" }) do
              local ok = pcall(require, name)
              results[#results + 1] = tostring(ok)
            end
            function render() return ui.text{ table.concat(results, ","), id = "results" } end
            """, to: "Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem == nil, "\(session.problem?.message ?? "")")
        #expect(session.node("results")?.string("label") == "false,false,false")
        session.stop()
    }

    @Test func changingAModuleLoadsTheScriptAgain() async throws {
        let folder = try TemporaryFolder()
        try folder.write("return 'one'", to: "lib/value.lua")
        let script = try folder.write("""
            local value = require("lib.value")
            function render() return ui.text{ value, id = "value" } end
            """, to: "Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.node("value")?.string("label") == "one")

        try folder.write("return 'two'", to: "lib/value.lua")
        try touch(folder, "lib/value.lua", secondsAhead: 5)
        session.refresh()
        await waitUntil { session.node("value")?.string("label") == "two" }
        #expect(session.node("value")?.string("label") == "two")
        session.stop()
    }

    @Test func fixingAModuleBringsAFailedAppletBack() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            local value = require("lib.value")
            function render() return ui.text{ value, id = "value" } end
            """, to: "Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem != nil)

        try folder.write("return 'fixed'", to: "lib/value.lua")
        session.refresh()
        await waitUntil { session.node("value") != nil }
        #expect(session.problem == nil, "\(session.problem?.message ?? "")")
        #expect(session.node("value")?.string("label") == "fixed")
        session.stop()
    }

    // MARK: - Private helpers

    /// The reload a refresh starts runs in a task of its own, so the test waits for what it should show.
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Moves the file's modification date on, since a rewrite within the same second may not change it.
    private func touch(_ folder: TemporaryFolder, _ path: String, secondsAhead: TimeInterval) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(secondsAhead)],
            ofItemAtPath: folder.url.appending(path: path).path(percentEncoded: false)
        )
    }
}
