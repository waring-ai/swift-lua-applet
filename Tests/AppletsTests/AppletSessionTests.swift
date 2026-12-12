import Foundation
import Testing
@testable import Applets

@MainActor
struct AppletSessionTests {
    @Test func inspectionInstallsHostFunctionsBeforeLoadingScript() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            local title = catalog.title()
            function render() return ui.text{ title } end
            """, to: "sample.lua")
        let report = await AppletInspection.report(script: script, files: folder.url) { lua, _ in
            lua.register("title", in: "catalog") { _ in [.string("Custom title")] }
        }
        #expect(report.contains("The script loaded and rendered."))
        #expect(report.contains("Custom title"))
    }

    @Test func drawsWhatTheScriptDescribesFromTheProjectsFiles() async throws {
        let folder = try TemporaryFolder()
        try folder.write("resolution,error\n64,0.25\n128,0.06\n", to: "results/runs.csv")
        let script = try folder.write("""
            function render()
              local runs = fs.read_csv("results/runs.csv") or {}
              return ui.vstack{
                ui.text{ #runs .. " runs", id = "count" },
                ui.chart{ id = "errors", ui.line{ data = runs, x = "resolution", y = "error" } },
              }
            end
            """, to: "Applets/Main.lua")

        let session = AppletSession(script: script, files: folder.url)
        await session.reload()

        #expect(session.problem == nil)
        #expect(session.node("count")?.string("label") == "2 runs")
        #expect(session.node("errors")?.children.first?.points.count == 2)
        #expect(session.outline.contains(#"text #count "2 runs""#))
        session.stop()
    }

    @Test func rendersAgainWhenAskedAfterAFileChanged() async throws {
        let folder = try TemporaryFolder()
        try folder.write("1", to: "value.txt")
        let script = try folder.write(
            #"function render() return ui.text{ fs.read("value.txt") or "none", id = "value" } end"#,
            to: "Applets/Main.lua"
        )
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.node("value")?.string("label") == "1")

        try folder.write("2", to: "value.txt")
        session.refresh()
        await session.send(nil)
        #expect(session.node("value")?.string("label") == "2")
        session.stop()
    }

    @Test func handlersWriteFilesAndRenderingCannot() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.vstack{
                ui.stepper{ "Resolution", id = "resolution", min = 32, max = 512, step = 32, value = 64 },
                ui.button{ "Save", id = "save", on_tap = function()
                  fs.write_json("settings.json", { resolution = ui.get("resolution") })
                end },
              }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        let save = try #require(session.node("save"))

        await session.send(AppletEvent(elementID: save.id, name: "tap"))
        #expect(session.problem == nil)
        #expect(try folder.text(at: "settings.json").contains(#""resolution" : 64"#))

        try folder.write(
            #"function render() fs.write("made-by-render.txt", "x") return ui.text{ "hello" } end"#,
            to: "Applets/Main.lua"
        )
        await session.reload()
        #expect(session.problem?.kind == .render)
        #expect(!FileManager.default.fileExists(atPath: folder.url.appending(path: "made-by-render.txt").path(percentEncoded: false)))
        session.stop()
    }

    @Test func reportsAScriptThatDoesNotLoadAndRecoversWhenItIsFixed() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("function render( return end", to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem?.kind == .load)
        #expect(!session.hasInterface)

        try folder.write(#"function render() print("drawn") return ui.text{ "fixed", id = "t" } end"#, to: "Applets/Main.lua")
        await session.reload()
        #expect(session.problem == nil)
        #expect(session.node("t")?.string("label") == "fixed")
        #expect(session.logLines == ["drawn"])
        session.stop()
    }

    @Test func aMissingScriptIsAProblemNotACrash() async throws {
        let folder = try TemporaryFolder()
        let session = AppletSession(script: folder.url.appending(path: "Applets/Main.lua"), files: folder.url)
        await session.reload()
        #expect(session.problem?.kind == .load)
        #expect(!session.isStarting)
    }

    @Test func scriptsCannotReachOutsideTheProject() async throws {
        let outside = try TemporaryFolder()
        try outside.write("secret", to: "key.txt")
        let folder = try TemporaryFolder()
        try FileManager.default.createSymbolicLink(at: folder.url.appending(path: "escape"), withDestinationURL: outside.url)
        let script = try folder.write(
            #"function render() return ui.text{ fs.read("escape/key.txt") or "none", id = "leak" } end"#,
            to: "Applets/Main.lua"
        )
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem?.kind == .render)
        #expect(session.node("leak") == nil)
        session.stop()
    }

    @Test func inspectionReportsTheInterfaceTheErrorAndTheLog() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write(
            #"function render() print("checked") return ui.button{ "Run", id = "run", on_tap = function() end } end"#,
            to: "Applets/Main.lua"
        )
        let good = await AppletInspection.report(script: script, files: folder.url)
        #expect(good.contains("The script loaded and rendered."))
        #expect(good.contains(#"button #run "Run" [tap]"#))
        #expect(good.contains("log:\nchecked"))

        try folder.write("function render() return 3 end", to: "Applets/Main.lua")
        let bad = await AppletInspection.report(script: script, files: folder.url)
        #expect(bad.contains("error (render)"))
    }
}
