import Foundation
import Testing
@testable import LuaSandbox

@Suite struct LuaStateTests {
    @Test func runsScriptsAndCallsGlobals() throws {
        let lua = try LuaState()
        try lua.run("function add(a, b) return a + b, 'ok' end", name: "test")
        #expect(try lua.call("add", [.integer(2), .integer(3)]) == [.integer(5), .string("ok")])
        #expect(lua.hasFunction("add"))
        #expect(!lua.hasFunction("missing"))
    }

    @Test(arguments: ["dofile", "loadfile", "load", "require", "collectgarbage", "io", "os", "package", "debug",
                      "coroutine", "print", "warn"])
    func sandboxHasNoGlobal(_ name: String) throws {
        let lua = try LuaState()
        try lua.run("function probe() return _G[\"\(name)\"] == nil end", name: "test")
        #expect(try lua.call("probe") == [.bool(true)])
    }

    @Test func sandboxKeepsSafeLibrariesAndDropsStringDump() throws {
        let lua = try LuaState()
        try lua.run("""
            function probe()
              return string.dump == nil, string.format("%d", 3), math.floor(2.5), utf8.char(228), #table.pack(1, 2)
            end
            """, name: "test")
        #expect(try lua.call("probe") == [.bool(true), .string("3"), .integer(2), .string("ä"), .integer(2)])
    }

    @Test func binaryChunksAreRejected() throws {
        let lua = try LuaState()
        #expect(throws: LuaError.self) { try lua.run("\u{1B}Lua\u{54}", name: "test") }
    }

    @Test func chunkLoadersCompileTextTheHostChose() throws {
        let lua = try LuaState()
        lua.registerChunkLoader("load", in: "host") { arguments in
            switch arguments.first?.stringValue {
            case "good": ("return ... .. '!'", "good.lua")
            case "broken": ("return = 1", "broken.lua")
            case "binary": ("\u{1B}Lua\u{54}", "binary.lua")
            default: throw LuaError(kind: .host, message: "no such chunk")
            }
        }
        try lua.run("""
            function probe(name)
              local ok, result = pcall(function() return host.load(name)("hi") end)
              return ok, result
            end
            """, name: "test")
        #expect(try lua.call("probe", [.string("good")]) == [.bool(true), .string("hi!")])
        let broken = try lua.call("probe", [.string("broken")])
        #expect(broken.first == .bool(false))
        #expect(broken.last?.stringValue?.hasPrefix("broken.lua:1:") == true)
        #expect(try lua.call("probe", [.string("binary")]).first == .bool(false))
        let missing = try lua.call("probe", [.string("other")])
        #expect(missing.last?.stringValue?.contains("no such chunk") == true)
    }

    @Test func syntaxErrorsCarryTheLine() throws {
        let error = try #require(LuaState.syntaxError(in: "local a = 1\nlocal b = = 2", name: "applet"))
        #expect(error.kind == .syntax)
        #expect(error.message.hasPrefix("applet:2:"))
        #expect(LuaState.syntaxError(in: "return 1", name: "applet") == nil)
    }

    @Test func runtimeErrorsCarryTheLine() throws {
        let lua = try LuaState()
        try lua.run("function fail()\n  error('boom')\nend", name: "applet")
        let error = try #require(throws: LuaError.self) { try lua.call("fail") }
        #expect(error.kind == .runtime)
        #expect(error.message == "applet:2: boom")
    }

    @Test func nonStringErrorsBecomeText() throws {
        let lua = try LuaState()
        try lua.run("function fail() error({}) end", name: "applet")
        let error = try #require(throws: LuaError.self) { try lua.call("fail") }
        #expect(error.kind == .runtime)
        #expect(!error.message.isEmpty)
    }

    @Test func infiniteLoopHitsTheBudgetAndCannotBeCaught() throws {
        let lua = try LuaState(limits: LuaLimits(instructions: 200_000, seconds: 30))
        try lua.run("""
            function spin() while true do end end
            function guarded() while true do pcall(spin) end end
            function handled() return xpcall(spin, function(message) return message end) end
            function fine() return 1 end
            """, name: "test")
        #expect(try #require(throws: LuaError.self) { try lua.call("spin") }.kind == .budget)
        #expect(try #require(throws: LuaError.self) { try lua.call("guarded") }.kind == .budget)
        #expect(try #require(throws: LuaError.self) { try lua.call("handled") }.kind == .budget)
        // Each call gets its allowance again.
        #expect(try lua.call("fine") == [.integer(1)])
    }

    @Test func deadlineStopsLongRuns() throws {
        let lua = try LuaState(limits: LuaLimits(instructions: .max, seconds: 0.05))
        try lua.run("function spin() while true do end end", name: "test")
        #expect(try #require(throws: LuaError.self) { try lua.call("spin") }.kind == .deadline)
    }

    @Test func timeAHostFunctionWaitedCanBeGivenBack() throws {
        for isGivenBack in [true, false] {
            let lua = try LuaState(limits: LuaLimits(instructions: 1 << 40, seconds: 0.2))
            lua.register("wait") { [unowned lua] _ in
                Thread.sleep(forTimeInterval: 0.3)
                if isGivenBack { lua.extendDeadline(by: 0.3) }
                return []
            }
            // Long enough after the wait for the instruction hook to look at the clock.
            try lua.run("function go() wait() for _ = 1, 100000 do end return 'done' end", name: "wait")
            if isGivenBack {
                #expect(try lua.call("go").first?.stringValue == "done")
            } else {
                #expect(try #require(throws: LuaError.self) { try lua.call("go") }.kind == .deadline)
            }
        }
    }

    @Test func cancelStopsARunningCallForGood() async throws {
        let lua = try LuaState(limits: LuaLimits(instructions: .max, seconds: 30))
        try lua.run("function spin() while true do end end function fine() return 1 end", name: "test")
        Task.detached {
            try? await Task.sleep(for: .milliseconds(50))
            lua.cancel()
        }
        #expect(try #require(throws: LuaError.self) { try lua.call("spin") }.kind == .cancelled)
        // The loop below runs long enough for the hook to see the flag.
        try? lua.run("for i = 1, 100000 do end", name: "test")
        #expect(throws: LuaError.self) { try lua.call("spin") }
    }

    @Test func memoryCapFailsTheCallAndLeavesTheStateUsable() throws {
        let lua = try LuaState(limits: LuaLimits(memoryBytes: 4 << 20))
        try lua.run("""
            function hog() return #string.rep("x", 64 * 1024 * 1024) end
            function grow() local t = {} for i = 1, 1e9 do t[i] = "row " .. i end end
            function fine() return "still here" end
            """, name: "test")
        #expect(try #require(throws: LuaError.self) { try lua.call("hog") }.kind == .memory)
        #expect(try #require(throws: LuaError.self) { try lua.call("grow") }.kind == .memory)
        #expect(try lua.call("fine") == [.string("still here")])
        #expect(lua.memoryUsed < 4 << 20)
    }

    @Test func whatAFailedCallLeftBehindIsCollectedBeforeTheNextOne() throws {
        let lua = try LuaState(limits: LuaLimits(memoryBytes: 4 << 20))
        try lua.run("""
            function grow() local t = {} for i = 1, 1e9 do t[i] = ("x"):rep(1000) end end
            function deep(n) if n == 0 then return 0 end return 1 + deep(n - 1) end
            """, name: "test")
        #expect(try #require(throws: LuaError.self) { try lua.call("grow") }.kind == .memory)
        // The rows the failed call built are garbage now. Growing the Lua stack is the one
        // allocation that never collects on its own, so the cap would refuse it otherwise.
        #expect(lua.memoryUsed < 1 << 20)
        #expect(try lua.call("deep", [.integer(2000)]) == [.integer(2000)])
    }

    @Test func hostFunctionsReceiveAndReturnValues() throws {
        let lua = try LuaState()
        var seen: [LuaValue] = []
        lua.register("record") { arguments in
            seen = arguments
            return [.table(LuaTable(array: [.integer(1), .string("two")], fields: ["ok": .bool(true)]))]
        }
        lua.register("double", in: "host") { [.number(($0.first?.doubleValue ?? 0) * 2)] }
        try lua.run("""
            function go()
              local reply = record("a", 2, 2.5, true, nil, { 1, 2, name = "n", nested = { deep = false } })
              return reply[2], reply.ok, host.double(4)
            end
            """, name: "test")
        #expect(try lua.call("go") == [.string("two"), .bool(true), .number(8)])
        #expect(seen == [
            .string("a"), .integer(2), .number(2.5), .bool(true), .nil,
            .table(LuaTable(array: [.integer(1), .integer(2)],
                            fields: ["name": .string("n"), "nested": .table(LuaTable(fields: ["deep": .bool(false)]))])),
        ])
    }

    @Test func throwingHostFunctionIsALuaErrorAtTheCallingLine() throws {
        struct Refused: Error, LocalizedError { var errorDescription: String? { "refused" } }
        let lua = try LuaState()
        lua.register("refuse") { _ in throw Refused() }
        try lua.run("""
            function caught()
              local ok, message = pcall(function() refuse() end)
              return ok, message
            end
            function uncaught()
              refuse()
            end
            """, name: "applet")
        #expect(try lua.call("caught") == [.bool(false), .string("applet:2: refused")])
        let error = try #require(throws: LuaError.self) { try lua.call("uncaught") }
        #expect(error.kind == .runtime)
        #expect(error.message == "applet:6: refused")
    }

    @Test func functionsCannotCrossToTheHost() throws {
        let lua = try LuaState()
        lua.register("take") { _ in [] }
        try lua.run("function leak() return function() end end function pass() take(print, {}) take(leak) end", name: "test")
        #expect(try #require(throws: LuaError.self) { try lua.call("leak") }.kind == .host)
        #expect(try #require(throws: LuaError.self) { try lua.call("pass") }.kind == .runtime)
    }

    @Test func largeTablesRoundTrip() throws {
        let lua = try LuaState(limits: LuaLimits(maxValues: 50_000))
        try lua.run("function echo(rows) return rows end", name: "test")
        let rows = (0..<10_000).map { LuaValue.table(LuaTable(fields: ["id": .integer(Int64($0)), "name": .string("row \($0)")])) }
        #expect(try lua.call("echo", [.table(LuaTable(array: rows))]) == [.table(LuaTable(array: rows))])
    }

    @Test func oversizedAndCyclicValuesAreRefusedNotCrashed() throws {
        let lua = try LuaState(limits: LuaLimits(maxDepth: 8, maxValues: 100))
        try lua.run("""
            function cycle() local t = {} t.self = t return t end
            function many() local t = {} for i = 1, 1000 do t[i] = i end return t end
            """, name: "test")
        #expect(try #require(throws: LuaError.self) { try lua.call("cycle") }.kind == .host)
        #expect(try #require(throws: LuaError.self) { try lua.call("many") }.kind == .host)
    }

    @Test func aThousandFailingCallsLeaveTheStateSound() throws {
        let lua = try LuaState()
        lua.register("refuse") { _ in throw LuaError(kind: .host, message: "no") }
        try lua.run("function fail(i) if i % 2 == 0 then error('even') else refuse() end end function fine() return 7 end", name: "test")
        for index in 0..<1_000 {
            #expect(throws: LuaError.self) { try lua.call("fail", [.integer(Int64(index))]) }
        }
        #expect(try lua.call("fine") == [.integer(7)])
    }

    /// Lua's deepest C recursion overflows a Dispatch worker's 512 KB stack in a debug build. This
    /// proves it fails as an ordinary script error on the thread applets actually run on.
    @Test func deepRecursionFailsCleanlyOnALuaThread() async throws {
        let thread = LuaThread(name: "lua recursion")
        let outcome: [String] = await thread.run {
            var kinds: [String] = []
            do {
                let lua = try LuaState()
                try lua.run("""
                    function nest(n) return select(2, pcall(string.gsub, "x", "x", function() return nest(n + 1) end)) end
                    function sorted() local t = {} for i = 1, 300 do t[i] = i end
                      table.sort(t, function(a, b) return nest(0) end) end
                    function meta() local t = setmetatable({}, { __index = function(t, k) return t[k + 1] end }) return t[1] end
                    function climb() local function f() return 1 + f() end return f() end
                    """, name: "test")
                for name in ["nest", "sorted", "meta", "climb"] {
                    do {
                        _ = try lua.call(name, [.integer(0)])
                        kinds.append("ok")
                    } catch let error as LuaError {
                        kinds.append("\(error.kind)")
                    } catch {
                        kinds.append("other")
                    }
                }
                let deep = "return " + String(repeating: "(", count: 5_000) + "1" + String(repeating: ")", count: 5_000)
                kinds.append(LuaState.syntaxError(in: deep, name: "deep").map { "\($0.kind)" } ?? "ok")
            } catch {
                kinds.append("no state")
            }
            return kinds
        }
        #expect(outcome.count == 5)
        #expect(outcome[0] == "ok")
        #expect(outcome[1...3].allSatisfy { $0 == "runtime" || $0 == "memory" })
        #expect(outcome[4] == "syntax")
    }

    @Test func luaThreadRunsWorkInOrderAndStopsWhenReleased() async {
        var thread: LuaThread? = LuaThread(name: "lua order")
        let log = Log()
        for index in 0..<50 { thread?.async { log.append(index) } }
        let last = await thread?.run { log.values }
        #expect(last == Array(0..<50))
        #expect(thread?.sync { Thread.current.name } == "lua order")
        thread = nil
    }

    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Int] = []
        var values: [Int] { lock.withLock { stored } }
        func append(_ value: Int) { lock.withLock { stored.append(value) } }
    }

    @Test func metatablesOnGlobalsCannotReachTheHostPath() throws {
        let lua = try LuaState()
        try lua.run("""
            setmetatable(_G, { __index = function() error("trap") end, __newindex = function() error("trap") end })
            """, name: "test")
        lua.register("late") { _ in [.integer(1)] }
        #expect(!lua.hasFunction("nothing"))
        #expect(try lua.call("late") == [.integer(1)])
    }

    /// Lua turns its hooks off inside a finalizer, so one that loops could never be stopped.
    @Test func finalizersAreRefused() throws {
        let lua = try LuaState()
        let error = try #require(throws: LuaError.self) {
            try lua.run("keep = setmetatable({}, { __gc = function() while true do end end })", name: "test")
        }
        #expect(error.kind == .runtime)
        try lua.run("""
            local meta = {}
            later = setmetatable({}, meta)
            meta.__gc = function() while true do end end
            later = nil
            plain = getmetatable(setmetatable({}, { __index = function() return 5 end })).__index()
            """, name: "test")
    }
}
