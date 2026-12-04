import Foundation
import Testing
@testable import Applets

@MainActor
struct AppletRunsTests {
    @Test func aHandlerRunsAScriptAndHearsHowItEnded() async throws {
        let folder = try TemporaryFolder()
        try folder.write("println(\"hi\")", to: "scripts/fit.jl")
        let script = try folder.write("""
            finished = "not yet"
            function render()
              local last = runs.last()
              return ui.vstack{
                ui.button{ "Fit", id = "fit", on_tap = function()
                  julia.run("scripts/fit.jl", { timeout = 30, on_done = function(run)
                    finished = run.state .. " " .. run.output .. " " .. run.value
                  end })
                end },
                ui.text{ last and last.state or "idle", id = "state" },
                ui.text{ finished, id = "finished" },
              }
            end
            """, to: "Applets/Main.lua")
        let runner = RecordingRunner { _ in AppletRunOutcome(output: "hi", value: "42") }
        let session = AppletSession(script: script, files: folder.url, capabilities: .julia, runner: runner)
        await session.reload()

        await session.send(AppletEvent(elementID: "fit", name: "tap"))
        try await settled { session.node("finished")?.string("label") == "done hi 42" }

        #expect(session.problem == nil)
        #expect(session.node("state")?.string("label") == "done")
        #expect(await runner.requests == [.init(function: .juliaScript, value: "scripts/fit.jl")])
        #expect(await runner.timeouts == [.seconds(30)])
        #expect(!session.hasActiveRuns)
        session.stop()
    }

    @Test func runsGoOneAtATimeInTheOrderTheyWereAskedFor() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.button{ "Go", id = "go", on_tap = function()
                julia.eval("1")
                julia.eval("2")
              end }
            end
            """, to: "Applets/Main.lua")
        let runner = RecordingRunner { request in
            try? await Task.sleep(for: .milliseconds(20))
            guard request.function == .juliaCode else { return AppletRunOutcome() }
            return AppletRunOutcome(value: request.value)
        }
        let session = AppletSession(script: script, files: folder.url, capabilities: .julia, runner: runner)
        await session.reload()

        await session.send(AppletEvent(elementID: "go", name: "tap"))
        #expect(session.hasActiveRuns)
        try await settled { !session.hasActiveRuns }

        #expect(await runner.requests == [.init(function: .juliaCode, value: "1"), .init(function: .juliaCode, value: "2")])
        #expect(await runner.mostAtOnce == 1)
        #expect(session.runs.values.map(\.state) == [.done, .done])
        session.stop()
    }

    @Test func aFailedRunReportsJuliasError() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              local last = runs.last()
              return ui.vstack{
                ui.button{ "Go", id = "go", on_tap = function() julia.eval("error(1)") end },
                ui.text{ last and (last.state .. ": " .. tostring(last.error)) or "idle", id = "state" },
              }
            end
            """, to: "Applets/Main.lua")
        let runner = RecordingRunner { _ in AppletRunOutcome(error: "ErrorException(1)") }
        let session = AppletSession(script: script, files: folder.url, capabilities: .julia, runner: runner)
        await session.reload()

        await session.send(AppletEvent(elementID: "go", name: "tap"))
        try await settled { session.node("state")?.string("label") == "failed: ErrorException(1)" }
        session.stop()
    }

    @Test func juliaStartsOnlyFromHandlers() async throws {
        let folder = try TemporaryFolder()
        let runner = RecordingRunner { _ in AppletRunOutcome() }
        let atLoad = try folder.write(#"julia.eval("1") function render() return ui.text{ "x" } end"#, to: "Applets/Main.lua")
        let loading = AppletSession(script: atLoad, files: folder.url, capabilities: .julia, runner: runner)
        await loading.reload()
        #expect(loading.problem?.kind == .load)
        #expect(loading.problem?.message.contains("only in a handler") == true)

        try folder.write(#"function render() julia.eval("1") return ui.text{ "x" } end"#, to: "Applets/Main.lua")
        let rendering = AppletSession(script: atLoad, files: folder.url, capabilities: .julia, runner: runner)
        await rendering.reload()
        #expect(rendering.problem?.kind == .render)
        #expect(await runner.requests.isEmpty)
    }

    @Test func aRunMustNameAScriptInTheProject() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.vstack{
                ui.button{ "Missing", id = "missing", on_tap = function() julia.run("nowhere.jl") end },
                ui.button{ "Outside", id = "outside", on_tap = function() julia.run("../etc/passwd") end },
              }
            end
            """, to: "Applets/Main.lua")
        let runner = RecordingRunner { _ in AppletRunOutcome() }
        let session = AppletSession(script: script, files: folder.url, capabilities: .julia, runner: runner)
        await session.reload()

        await session.send(AppletEvent(elementID: "missing", name: "tap"))
        #expect(session.problem?.message.contains("there is no nowhere.jl") == true)
        await session.send(AppletEvent(elementID: "outside", name: "tap"))
        #expect(session.problem?.message.contains("cannot leave the project's files") == true)
        #expect(await runner.requests.isEmpty)
        session.stop()
    }

    @Test func aScriptHasOnlyTheTablesItsCapabilitiesAllow() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.text{ table.concat({ tostring(julia ~= nil), tostring(shell ~= nil), tostring(runs ~= nil) }, " "),
                id = "tables" }
            end
            """, to: "Applets/Main.lua")
        var seen: [String] = []
        for capabilities: AppletCapabilities in [[], .julia, .commands, .julia + .commands] {
            let session = AppletSession(script: script, files: folder.url, capabilities: capabilities)
            await session.reload()
            seen.append(session.node("tables")?.string("label") ?? "")
            session.stop()
        }

        #expect(seen == ["false false false", "true false true", "false true true", "true true true"])
    }

    @Test func aShellCommandRunsWhereCommandsAreAllowed() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              local last = runs.last()
              return ui.vstack{
                ui.button{ "Make", id = "make", on_tap = function() shell.run("make figures") end },
                ui.text{ last and (last.kind .. " " .. last.state .. " " .. tostring(last.exit_status)) or "idle",
                  id = "state" },
              }
            end
            """, to: "Applets/Main.lua")
        let runner = RecordingRunner { _ in AppletRunOutcome(output: "make: *** Error 2", exitStatus: 2) }
        let session = AppletSession(script: script, files: folder.url, capabilities: .commands, runner: runner)
        await session.reload()

        await session.send(AppletEvent(elementID: "make", name: "tap"))
        try await settled { session.node("state")?.string("label") == "command failed 2" }

        #expect(await runner.requests == [.init(function: .command, value: "make figures")])
        session.stop()
    }

    @Test func aRunTheCapabilitiesDoNotAllowIsRefused() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.button{ "Make", id = "make", on_tap = function() shell.run("make") end }
            end
            """, to: "Applets/Main.lua")
        let runner = RecordingRunner { _ in AppletRunOutcome() }
        let session = AppletSession(script: script, files: folder.url, capabilities: .julia, runner: runner)
        await session.reload()

        await session.send(AppletEvent(elementID: "make", name: "tap"))

        #expect(session.problem?.kind == .handler)
        #expect(session.problem?.message.contains("shell") == true)
        #expect(await runner.requests.isEmpty)
        session.stop()
    }

    @Test func cancellingARunStopsIt() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            local id
            function render()
              return ui.vstack{
                ui.button{ "Go", id = "go", on_tap = function() id = julia.eval("sleep(60)") end },
                ui.button{ "Stop", id = "stop", on_tap = function() runs.cancel(id) end },
              }
            end
            """, to: "Applets/Main.lua")
        let runner = RecordingRunner { _ in
            try? await Task.sleep(for: .seconds(60))
            return AppletRunOutcome(error: "stopped")
        }
        let session = AppletSession(script: script, files: folder.url, capabilities: .julia, runner: runner)
        await session.reload()

        await session.send(AppletEvent(elementID: "go", name: "tap"))
        try await settled { session.runs[1]?.state == .running }
        await session.send(AppletEvent(elementID: "stop", name: "tap"))
        try await settled { session.runs[1]?.state == .cancelled }
        #expect(!session.hasActiveRuns)
        session.stop()
    }

    // MARK: - Private helpers

    /// Waits for `condition`, which a session meets once its runs and the steps after them have finished.
    private func settled(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}

/// A Julia that answers with `respond` and remembers what it was asked.
private actor RecordingRunner: AppletRunner {
    private(set) var requests: [AppletRunRequest] = []
    private(set) var timeouts: [Duration] = []
    private(set) var mostAtOnce = 0
    private var running = 0
    private let respond: @Sendable (AppletRunRequest) async -> AppletRunOutcome

    init(respond: @escaping @Sendable (AppletRunRequest) async -> AppletRunOutcome) {
        self.respond = respond
    }

    func run(_ request: AppletRunRequest, timeout: Duration) async -> AppletRunOutcome {
        requests.append(request)
        timeouts.append(timeout)
        running += 1
        mostAtOnce = max(mostAtOnce, running)
        defer { running -= 1 }
        return await respond(request)
    }
}

private extension AppletRunFunction {
    nonisolated static let juliaScript = Self(module: "julia", name: "run", kind: "script", argument: "path", requiresFile: true)
    nonisolated static let juliaCode = Self(module: "julia", name: "eval", kind: "eval", argument: "code")
    nonisolated static let command = Self(module: "shell", name: "run", kind: "command", argument: "command")
}

private extension Array where Element == AppletRunFunction {
    nonisolated static var julia: Self { [.juliaScript, .juliaCode] }
    nonisolated static var commands: Self { [.command] }
}
