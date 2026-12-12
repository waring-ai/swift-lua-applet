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
