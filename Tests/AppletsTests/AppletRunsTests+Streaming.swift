import Foundation
import Testing
@testable import Applets

@MainActor
struct AppletStreamingRunsTests {
    @Test func onLoadStartsARunBeforeAnyoneClicks() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            status = "unknown"
            function on_load()
              shell.run("simulator status", { on_done = function(run) status = run.output end })
            end
            function render() return ui.text{ status, id = "status" } end
            """, to: "Applets/Main.lua")
        let runner = StreamingRunner { _, _ in AppletRunOutcome(output: "running") }
        let session = AppletSession(script: script, files: folder.url, capabilities: [.command], runner: runner)
        await session.reload()

        try await settled { session.node("status")?.string("label") == "running" }
        #expect(session.problem == nil)
        #expect(await runner.requests.map(\.value) == ["simulator status"])
        session.stop()
    }

    @Test func aFailingOnLoadIsAHandlerProblemAndTheInterfaceStillDraws() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function on_load() error("no simulator") end
            function render() return ui.text{ "up", id = "up" } end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()

        #expect(session.problem?.kind == .handler)
        #expect(session.problem?.message.contains("no simulator") == true)
        #expect(session.node("up") != nil)
        session.stop()
    }

    @Test func lanesRunSideBySideWhileEachLaneKeepsItsOrder() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.button{ "Go", id = "go", on_tap = function()
                shell.run("deploy")
                shell.run("deploy again")
                shell.run("status", { lane = "poll" })
              end }
            end
            """, to: "Applets/Main.lua")
        let runner = StreamingRunner { _, _ in
            try? await Task.sleep(for: .milliseconds(50))
            return AppletRunOutcome()
        }
        let session = AppletSession(script: script, files: folder.url, capabilities: [.command], runner: runner)
        await session.reload()

        await session.send(AppletEvent(elementID: "go", name: "tap"))
        try await settled { !session.hasActiveRuns }

        #expect(await runner.mostAtOnce == 2)
        let deploys = await runner.requests.map(\.value).filter { $0.hasPrefix("deploy") }
        #expect(deploys == ["deploy", "deploy again"])
        #expect(session.runs[3]?.lane == "poll")
        session.stop()
    }

    @Test func aRunShowsWhatItPrintsBeforeItEnds() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            lines = {}
            function render()
              local last = runs.last()
              return ui.vstack{
                ui.button{ "Deploy", id = "deploy", on_tap = function()
                  shell.run("deploy", { on_output = function(text, run) lines[#lines + 1] = text end })
                end },
                ui.text{ last and (last.state .. ":" .. last.output) or "idle", id = "state" },
                ui.text{ table.concat(lines), id = "lines" },
              }
            end
            """, to: "Applets/Main.lua")
        let gate = Gate()
        let runner = StreamingRunner { _, output in
            output("step 1\n")
            await gate.wait()
            output("step 2\n")
            return AppletRunOutcome(output: "step 1\nstep 2\n")
        }
        let session = AppletSession(script: script, files: folder.url, capabilities: [.command], runner: runner)
        await session.reload()

        await session.send(AppletEvent(elementID: "deploy", name: "tap"))
        try await settled { session.node("state")?.string("label") == "running:step 1\n" }
        #expect(session.node("lines")?.string("label") == "step 1\n")

        await gate.open()
        try await settled { session.node("state")?.string("label") == "done:step 1\nstep 2\n" }
        #expect(session.node("lines")?.string("label") == "step 1\nstep 2\n")
        session.stop()
    }

    @Test func aTimerTicksUntilItIsCancelled() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            ticks = 0
            local id
            id = timer.every(1, function()
              ticks = ticks + 1
              if ticks == 2 then timer.cancel(id) end
            end)
            function render() return ui.text{ tostring(ticks), id = "ticks" } end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()

        try await settled(seconds: 4) { session.node("ticks")?.string("label") == "2" }
        try await Task.sleep(for: .milliseconds(1_300))
        #expect(session.node("ticks")?.string("label") == "2")
        session.stop()
    }

    @Test func timersCannotStartWhileRendering() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render() timer.every(1, function() end) return ui.text{ "x" } end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()

        #expect(session.problem?.kind == .render)
        #expect(session.problem?.message.contains("cannot start inside render()") == true)
        session.stop()
    }

    // MARK: - Private helpers

    private func settled(seconds: Double = 2, _ condition: () -> Bool) async throws {
        for _ in 0..<Int(seconds * 100) where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}

/// A runner that can print as it goes, and remembers what it was asked and how many ran at once.
private actor StreamingRunner: AppletRunner {
    typealias Respond = @Sendable (AppletRunRequest, @escaping @Sendable (String) -> Void) async -> AppletRunOutcome

    private(set) var requests: [AppletRunRequest] = []
    private(set) var mostAtOnce = 0
    private var running = 0
    private let respond: Respond

    init(respond: @escaping Respond) {
        self.respond = respond
    }

    func run(_ request: AppletRunRequest, timeout: Duration) async -> AppletRunOutcome {
        await run(request, timeout: timeout) { _ in }
    }

    func run(
        _ request: AppletRunRequest,
        timeout: Duration,
        output: @escaping @Sendable (String) -> Void
    ) async -> AppletRunOutcome {
        requests.append(request)
        running += 1
        mostAtOnce = max(mostAtOnce, running)
        defer { running -= 1 }
        return await respond(request, output)
    }
}

/// Holds a run until the test lets it go on.
private actor Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

private extension AppletRunFunction {
    nonisolated static let command = Self(module: "shell", name: "run", kind: "command", argument: "command")
}
