import Foundation
import LuaSandbox

/// Installs a host's own Lua functions on the interpreter thread, after the built-ins and before each script load.
///
/// Use the state only during this call. Functions registered here run synchronously on the interpreter thread, as
/// part of whatever step the script is in; `context` tells them which step that is.
public typealias AppletConfiguration = @Sendable (LuaState, AppletHostContext) throws -> Void

/// What a host's own Lua functions can ask about the step they run in, and how they report back.
///
/// The applet's runtime keeps it up to date. Read it only on the interpreter thread, from inside the functions an
/// `AppletConfiguration` registered: anywhere else its answers describe no step at all.
public nonisolated final class AppletHostContext: @unchecked Sendable {
    private weak var runtime: AppletRuntime?

    // MARK: - Init

    init(runtime: AppletRuntime) {
        self.runtime = runtime
    }

    // MARK: - Public API

    /// True while the script's `render()` runs. Drawing must only read, so a function that changes anything should
    /// refuse with `refuseWhileRendering(_:)`.
    public var isRendering: Bool {
        runtime?.isRendering ?? false
    }

    /// True while a handler runs: one the person triggered, `on_load`, a timer's tick, or a run's `on_done` or
    /// `on_output`.
    public var isHandling: Bool {
        runtime?.isHandling ?? false
    }

    /// Runs `body`, which blocks the interpreter thread until something outside the script answers, such as another
    /// device, without counting the wait as time the script ran. A step gets `AppletRuntime.hostWaitSeconds` of this;
    /// waits past that count as usual. `body` has to give up by itself, since a script cannot be stopped inside it.
    public func waiting<T>(_ body: () throws -> T) rethrows -> T {
        guard let runtime else { return try body() }
        return try runtime.waitOnHost(body)
    }

    /// Adds a line to the applet's log, where the person and the agent read what the script printed.
    public func log(_ text: String) {
        runtime?.hostLog(text)
    }

    /// Throws the error the built-in functions raise when a script tries to change something from `render()`.
    /// `function` is the name the script called, such as `db.exec`.
    public func refuseWhileRendering(_ function: String) throws {
        guard isRendering else { return }
        throw LuaError(
            kind: .host,
            message: "\(function) cannot run inside render(); call it from a handler such as on_tap"
        )
    }
}
