import LuaMetal
import LuaSandbox
@preconcurrency import Metal
import os

/// One display tick. Only the applet thread touches Lua, including when releasing completed GPU resources.
nonisolated final class LiveCanvasFrame: @unchecked Sendable {
    let target: MTLTexture
    let drawable: MTLDrawable?
    private let input: LuaValue
    private let cancelled = OSAllocatedUnfairLock(initialState: false)
    private let completion = AsyncStream<String>.makeStream()

    init(target: MTLTexture, drawable: MTLDrawable? = nil, input: LuaValue = .nil) {
        self.input = input
        self.target = target
        self.drawable = drawable
    }

    func cancel() {
        cancelled.withLock { $0 = true }
    }

    func encode(id: String, elapsed: Double, lua: LuaState, thread: LuaThread) throws -> MTLCommandBuffer? {
        guard !cancelled.withLock({ $0 }) else {
            completion.continuation.finish()
            return nil
        }
        return try lua.withNativeState { state in
            guard let command = lm_begin_frame(state, target) else {
                throw LuaError(kind: .host, message: "Could not begin the Metal canvas frame.")
            }
            do {
                try lua.call("__applet_frame", [
                    .string(id), .number(elapsed), .integer(Int64(target.width)), .integer(Int64(target.height)), input,
                ])
            } catch {
                _ = lm_end_frame(state)
                lm_release_frame(state, command)
                throw error
            }
            guard lm_end_frame(state) else {
                lm_release_frame(state, command)
                throw LuaError(kind: .host, message: "A live frame needs successful passes ending with metal.present.")
            }
            return cancelled.withLockUnchecked { stopped in
                guard !stopped else {
                    lm_release_frame(state, command)
                    completion.continuation.finish()
                    return nil
                }
                command.addCompletedHandler { [completion] finished in
                    thread.async {
                        lua.withNativeState { lm_release_frame($0, finished) }
                        if let message = finished.error?.localizedDescription { completion.continuation.yield(message) }
                        completion.continuation.finish()
                    }
                }
                if let drawable { command.present(drawable) }
                command.commit()
                return command
            }
        }
    }

    func gpuError() async -> String? {
        for await error in completion.stream { return error }
        return nil
    }
}
