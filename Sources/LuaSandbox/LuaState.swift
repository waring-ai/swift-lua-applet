import CLua
import Foundation

/// One sandboxed Lua interpreter.
///
/// The script sees only the base, table, string, math and utf8 libraries, with everything that
/// loads code or touches files removed, plus whatever the host registers. Every call into it runs
/// under `LuaLimits`, and a script cannot catch the stop.
///
/// Not thread-safe: one queue owns a state. Only `cancel()` may be called from elsewhere.
public final class LuaState: @unchecked Sendable {
    public typealias HostFunction = ([LuaValue]) throws -> [LuaValue]

    public let limits: LuaLimits

    private let state: OpaquePointer
    private var hostFunctions: [HostFunction] = []

    public init(limits: LuaLimits = LuaLimits()) throws {
        self.limits = limits
        guard let state = klua_open(max(limits.memoryBytes, 0), hostCallback) else {
            throw LuaError(kind: .memory, message: "Lua could not start within its memory cap.")
        }
        self.state = state
        klua_set_context(state, Unmanaged.passUnretained(self).toOpaque())
    }

    deinit {
        klua_close(state)
    }

    // MARK: - Host functions

    /// Makes `body` callable from scripts as `name`, or as `table.name` when a table is given.
    /// An error it throws reaches the script as a Lua error at the calling line.
    public func register(_ name: String, in table: String? = nil, _ body: @escaping HostFunction) {
        install(name, in: table, body) { klua_push_host_function($0, $1) }
    }

    /// Makes `body` callable from scripts as `name`, or as `table.name`, returning a function compiled from the
    /// source it hands back. The source is compiled as text under the script's memory cap; the chunk's `name`
    /// prefixes its error messages, as in `lib/stats.lua:3: …`. A compile error, or an error `body` throws, reaches
    /// the script as a Lua error at the calling line.
    ///
    /// This lets a host decide which code a script may load, such as files of its own folder, without giving the
    /// script `load`.
    public func registerChunkLoader(
        _ name: String,
        in table: String? = nil,
        _ body: @escaping ([LuaValue]) throws -> (source: String, name: String)
    ) {
        let host: HostFunction = { arguments in
            let chunk = try body(arguments)
            return [.string(chunk.source), .string("=" + chunk.name)]
        }
        install(name, in: table, host) { klua_push_chunk_function($0, $1) }
    }

    private func install(
        _ name: String,
        in table: String?,
        _ body: @escaping HostFunction,
        push: (OpaquePointer, Int32) -> Void
    ) {
        hostFunctions.append(body)
        let base = klua_gettop(state)
        defer { klua_settop(state, base) }
        guard klua_checkstack(state, 4) != 0 else { return }
        guard let table else {
            push(state, Int32(hostFunctions.count - 1))
            klua_setglobal(state, name)
            return
        }
        if klua_getglobal(state, table) != Int32(KLUA_TTABLE) {
            klua_settop(state, base)
            klua_newtable(state, 0, 8)
            klua_setglobal(state, table)
            _ = klua_getglobal(state, table)
        }
        let index = klua_gettop(state)
        push(state, Int32(hostFunctions.count - 1))
        setField(name, in: index)
    }

    /// Installs a trusted Lua 5.4 C module on this state's owning thread.
    public func installModule(_ name: String, open: @convention(c) (OpaquePointer?) -> Int32) throws {
        let base = klua_gettop(state)
        defer { klua_settop(state, base) }
        let status = klua_open_module(state, name, open)
        guard status == KLUA_OK else { throw failure(status) }
    }

    /// Calls trusted, non-raising native module code on the owning thread. The pointer is borrowed
    /// for the closure and the module must leave the Lua stack balanced.
    public func withNativeState<T>(_ body: (OpaquePointer) throws -> T) rethrows -> T {
        try body(klua_native_state(state))
    }

    /// Reads a field of a global table with a native module's non-raising accessor. The stack slot is borrowed
    /// for the duration of the closure. Call on the interpreter thread.
    public func withNativeField<T>(
        in table: String,
        key: String,
        _ read: (OpaquePointer, Int32) -> T
    ) -> T? {
        guard !table.utf8.contains(0), klua_checkstack(state, 4) != 0 else { return nil }
        let base = klua_gettop(state)
        defer { klua_settop(state, base) }
        guard klua_getglobal(state, table) == KLUA_TTABLE else { return nil }
        var key = key
        _ = key.withUTF8 { klua_rawgetfield(state, base + 1, $0.baseAddress, $0.count) }
        return read(klua_native_state(state), base + 2)
    }

    /// Gives the running call `seconds` more before its deadline, for time a host function spent waiting on something
    /// outside the script. Call it only from inside a host function. The instruction limit stays as it was.
    public func extendDeadline(by seconds: Double) {
        guard seconds > 0, seconds.isFinite else { return }
        klua_extend_deadline(state, UInt64(seconds * 1_000_000_000))
    }

    // MARK: - Running scripts

    /// Compiles and runs a chunk. `name` prefixes its error messages, as in `applet:12: …`.
    public func run(_ source: String, name: String) throws {
        let base = klua_gettop(state)
        defer { klua_settop(state, base) }
        arm()
        try load(source, name: name)
        try invoke(arguments: 0)
    }

    /// Calls a global function and returns everything it returned.
    @discardableResult
    public func call(_ function: String, _ arguments: [LuaValue] = []) throws -> [LuaValue] {
        let base = klua_gettop(state)
        defer { klua_settop(state, base) }
        guard klua_checkstack(state, Int32(arguments.count + 4)) != 0 else {
            throw LuaError(kind: .host, message: "Too many arguments for \(function).")
        }
        guard klua_getglobal(state, function) == Int32(KLUA_TFUNCTION) else {
            throw LuaError(kind: .host, message: "The script has no function named \(function).")
        }
        var budget = limits.maxValues
        for argument in arguments { try push(argument, depth: 0, budget: &budget) }
        arm()
        try invoke(arguments: arguments.count)
        return try values(from: base + 1)
    }

    public func hasFunction(_ name: String) -> Bool {
        let base = klua_gettop(state)
        defer { klua_settop(state, base) }
        guard klua_checkstack(state, 2) != 0 else { return false }
        return klua_getglobal(state, name) == Int32(KLUA_TFUNCTION)
    }

    /// Stops the state for good: the running call fails with `.cancelled`, as does every later
    /// one. Safe from any thread.
    public func cancel() {
        klua_cancel(state)
    }

    public var memoryUsed: Int { klua_memory_used(state) }

    /// The compile error in `source`, or nil when it compiles. Runs nothing.
    public static func syntaxError(in source: String, name: String) -> LuaError? {
        do {
            let lua = try LuaState(limits: LuaLimits(memoryBytes: 16 << 20))
            let base = klua_gettop(lua.state)
            defer { klua_settop(lua.state, base) }
            try lua.load(source, name: name)
            return nil
        } catch var error as LuaError {
            // Nothing ran, so whatever stopped the compiler (nesting too deep, say) is a fault
            // in the source.
            if error.kind == .runtime { error.kind = .syntax }
            return error
        } catch {
            return LuaError(kind: .host, message: "\(error)")
        }
    }

    // MARK: - Calls

    private func arm() {
        let deadline = limits.seconds > 0
            ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + UInt64(limits.seconds * 1_000_000_000)
            : 0
        klua_set_budget(state, limits.instructions, deadline)
    }

    private func load(_ source: String, name: String) throws {
        guard klua_checkstack(state, 4) != 0 else { throw LuaError(kind: .host, message: "Lua stack overflow.") }
        var source = source
        let status = source.withUTF8 { bytes in
            klua_load(state, bytes.baseAddress, bytes.count, "=" + name)
        }
        guard status == Int32(KLUA_OK) else { throw failure(status) }
    }

    private func invoke(arguments: Int) throws {
        let status = klua_call(state, Int32(arguments), -1)
        guard status == Int32(KLUA_OK) else { throw failure(status) }
    }

    /// The error on top of the stack, classified. A stop wins over the status the call reported,
    /// because the stop is what caused it.
    private func failure(_ status: Int32) -> LuaError {
        let message = string(at: klua_gettop(state)) ?? "The script failed."
        let kind: LuaError.Kind
        switch Int(klua_killed(state)) {
        case KLUA_KILLED_BUDGET: kind = .budget
        case KLUA_KILLED_DEADLINE: kind = .deadline
        case KLUA_KILLED_CANCELLED: kind = .cancelled
        default:
            switch Int(status) {
            case KLUA_ERRSYNTAX: kind = .syntax
            case KLUA_ERRMEM: kind = .memory
            default: kind = .runtime
            }
        }
        return LuaError(kind: kind, message: message)
    }

    /// Runs host function `id` for the trampoline: arguments are the whole stack, and the
    /// result count, or -1 with the message on top, goes back to C.
    fileprivate func callHost(_ id: Int) -> Int32 {
        do {
            guard hostFunctions.indices.contains(id) else {
                throw LuaError(kind: .host, message: "Unknown host function.")
            }
            let arguments = try values(from: 1)
            let results = try hostFunctions[id](arguments)
            klua_settop(state, 0)
            guard klua_checkstack(state, Int32(results.count + 4)) != 0 else {
                throw LuaError(kind: .host, message: "Too many results.")
            }
            var budget = limits.maxValues
            for result in results { try push(result, depth: 0, budget: &budget) }
            return Int32(results.count)
        } catch {
            let message = (error as? LuaError)?.message
                ?? (error as? LocalizedError)?.errorDescription
                ?? "\(error)"
            klua_settop(state, 0)
            // A fresh stack always has room for one slot.
            pushString(message)
            return -1
        }
    }

    // MARK: - Values in

    private func push(_ value: LuaValue, depth: Int, budget: inout Int) throws {
        budget -= 1
        guard budget >= 0 else { throw LuaError(kind: .host, message: "The value is too large to pass to the script.") }
        guard depth <= limits.maxDepth else { throw LuaError(kind: .host, message: "The value is nested too deeply.") }
        guard klua_checkstack(state, 4) != 0 else { throw LuaError(kind: .host, message: "Lua stack overflow.") }
        switch value {
        case .nil: klua_pushnil(state)
        case .bool(let value): klua_pushboolean(state, value ? 1 : 0)
        case .integer(let value): klua_pushinteger(state, value)
        case .number(let value): klua_pushnumber(state, value)
        case .string(let value): pushString(value)
        case .table(let table):
            klua_newtable(state, Int32(clamping: table.array.count), Int32(clamping: table.fields.count))
            let index = klua_gettop(state)
            for (offset, element) in table.array.enumerated() {
                try push(element, depth: depth + 1, budget: &budget)
                klua_rawseti(state, index, Int64(offset + 1))
            }
            for (key, element) in table.fields {
                try push(element, depth: depth + 1, budget: &budget)
                setField(key, in: index)
            }
        }
    }

    private func pushString(_ value: String) {
        var value = value
        value.withUTF8 { klua_pushlstring(state, $0.baseAddress, $0.count) }
    }

    /// Pops the value on top into `table[key]`.
    private func setField(_ key: String, in table: Int32) {
        var key = key
        key.withUTF8 { klua_rawsetfield(state, table, $0.baseAddress, $0.count) }
    }

    // MARK: - Values out

    /// Every value from stack slot `first` to the top.
    private func values(from first: Int32) throws -> [LuaValue] {
        let top = klua_gettop(state)
        guard top >= first else { return [] }
        var budget = limits.maxValues
        return try (first...top).map { try read($0, depth: 0, budget: &budget) }
    }

    private func read(_ index: Int32, depth: Int, budget: inout Int) throws -> LuaValue {
        budget -= 1
        guard budget >= 0 else { throw LuaError(kind: .host, message: "The value is too large to pass to the app.") }
        switch Int(klua_type(state, index)) {
        case KLUA_TNIL: return .nil
        case KLUA_TBOOLEAN: return .bool(klua_toboolean(state, index) != 0)
        case KLUA_TNUMBER:
            return klua_isinteger(state, index) != 0
                ? .integer(klua_tointeger(state, index))
                : .number(klua_tonumber(state, index))
        case KLUA_TSTRING: return .string(string(at: index) ?? "")
        case KLUA_TTABLE: return .table(try readTable(index, depth: depth, budget: &budget))
        case KLUA_TFUNCTION: throw LuaError(kind: .host, message: "A function cannot be passed to the app.")
        default: throw LuaError(kind: .host, message: "This kind of value cannot be passed to the app.")
        }
    }

    private func readTable(_ index: Int32, depth: Int, budget: inout Int) throws -> LuaTable {
        guard depth < limits.maxDepth else { throw LuaError(kind: .host, message: "The value is nested too deeply.") }
        guard klua_checkstack(state, 4) != 0 else { throw LuaError(kind: .host, message: "Lua stack overflow.") }
        var table = LuaTable()
        let length = klua_rawlen(state, index)
        if length > 0 {
            guard length <= budget else { throw LuaError(kind: .host, message: "The value is too large to pass to the app.") }
            table.array.reserveCapacity(length)
            for position in 1...length {
                _ = klua_rawgeti(state, index, Int64(position))
                let top = klua_gettop(state)
                table.array.append(try read(top, depth: depth + 1, budget: &budget))
                klua_settop(state, top - 1)
            }
        }
        klua_pushnil(state)
        while klua_next(state, index) != 0 {
            let top = klua_gettop(state)
            // Keys are never converted in place: that would confuse the traversal.
            if klua_type(state, top - 1) == Int32(KLUA_TSTRING), let key = string(at: top - 1) {
                table.fields[key] = try read(top, depth: depth + 1, budget: &budget)
            }
            klua_settop(state, top - 1)
        }
        return table
    }

    private func string(at index: Int32) -> String? {
        var length = 0
        guard let bytes = klua_tolstring(state, index, &length) else { return nil }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: length), as: UTF8.self)
    }
}

private let hostCallback: klua_host_fn = { context, _, id in
    guard let context else { return -1 }
    return Unmanaged<LuaState>.fromOpaque(context).takeUnretainedValue().callHost(Int(id))
}
