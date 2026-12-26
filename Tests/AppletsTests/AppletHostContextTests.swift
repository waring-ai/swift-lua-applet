import Foundation
import LuaSandbox
import Testing
@testable import Applets

/// Functions a host installs with `configure`, and what the step they run in tells them.
@MainActor
struct AppletHostContextTests {
    @Test func aHostFunctionKnowsWhetherRenderOrAHandlerIsRunning() async throws {
        let session = AppletSession(source: """
            local during_tap = "-"
            function render()
              return ui.vstack{
                ui.text{ "render " .. host.phase(), id = "render" },
                ui.text{ "tap " .. during_tap, id = "tap" },
                ui.button{ "Go", id = "go", on_tap = function() during_tap = host.phase() end },
              }
            end
            """, name: "Phases") { lua, context in
            lua.register("phase", in: "host") { _ in
                [.string(context.isRendering ? "rendering" : context.isHandling ? "handling" : "loading")]
            }
        }
        await session.reload()
        #expect(session.problem == nil)
        #expect(session.node("render")?.string("label") == "render rendering")

        try await session.perform(.tap, on: "go")
        #expect(session.node("tap")?.string("label") == "tap handling")
        session.stop()
    }

    @Test func aHostFunctionCanRefuseToChangeAnythingFromRender() async throws {
        let writes = Counter()
        let session = AppletSession(source: """
            function render()
              host.write()
              return ui.text{ "never" }
            end
            """, name: "Writer") { lua, context in
            lua.register("write", in: "host") { _ in
                try context.refuseWhileRendering("host.write")
                writes.increment()
                return []
            }
        }
        await session.reload()

        #expect(session.problem?.kind == .render)
        #expect(session.problem?.message.contains(
            "host.write cannot run inside render(); call it from a handler such as on_tap"
        ) == true)
        #expect(writes.value == 0)
        session.stop()
    }

    @Test func aHostFunctionWritesToTheAppletsLog() async throws {
        let session = AppletSession(source: """
            host.note("loaded")
            function render() return ui.text{ "x" } end
            """, name: "Logger") { lua, context in
            lua.register("note", in: "host") { arguments in
                context.log("host says " + (arguments.first?.stringValue ?? ""))
                return []
            }
        }
        await session.reload()

        #expect(session.logLines == ["host says loaded"])
        session.stop()
    }

    /// A host function that waits longer than the script and the watchdog allow, as one asking another device does.
    @Test func timeSpentWaitingOnTheHostIsNotTheScripts() async {
        let step = await Self.waitingStep(hostWaitSeconds: 5)
        #expect(step.problem == nil)
        #expect(step.tree?.string("label") == "answered")
    }

    @Test func aStepCannotWaitOnTheHostForEver() async {
        let step = await Self.waitingStep(hostWaitSeconds: 0.05)
        #expect(step.problem != nil)
        #expect(step.tree == nil)
    }

    private static func waitingStep(hostWaitSeconds: Double) async -> AppletStep {
        let runtime = AppletRuntime(
            files: nil,
            stateStore: nil,
            configure: { lua, context in
                lua.register("ask", in: "host") { _ in
                    context.waiting { Thread.sleep(forTimeInterval: 0.6) }
                    return []
                }
            },
            limits: LuaLimits(memoryBytes: 32 << 20, instructions: 20_000_000, seconds: 0.3),
            watchdogSeconds: 0.5,
            hostWaitSeconds: hostWaitSeconds
        )
        defer { runtime.shutdown() }
        return await runtime.load(script: """
            function render()
              host.ask()
              for _ = 1, 100000 do end
              return ui.text{ "answered" }
            end
            """, values: [:], runs: AppletRunSnapshot())
    }

    @Test func eachLoadInstallsTheHostsFunctionsAfresh() async throws {
        let installs = Counter()
        let session = AppletSession(source: "function render() return ui.text{ tostring(host.ready) } end", name: "Again") {
            lua, _ in
            installs.increment()
            try lua.run("host = { ready = true }", name: "host")
        }
        await session.reload()
        await session.reload(source: "function render() return ui.text{ 'still ' .. tostring(host.ready), id = 'out' } end")

        #expect(installs.value == 2)
        #expect(session.node("out")?.string("label") == "still true")
        session.stop()
    }
}

/// A count shared with the interpreter thread.
nonisolated final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    func increment() {
        lock.withLock { count += 1 }
    }
}
