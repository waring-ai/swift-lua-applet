import Foundation

/// A serial worker thread with a stack deep enough for Lua.
///
/// Lua bounds its C recursion at 200 levels (nested `pcall`, metamethods, `string.gsub`
/// callbacks, the parser), and in an unoptimised build that depth needs more than the 512 KB a
/// Dispatch worker thread has: it overflows the stack and takes the process down. A `LuaState`
/// therefore lives on one of these, which also gives it the single owner it needs.
///
/// Work runs in the order it was submitted. The thread exits once this object is released and
/// its queue has drained.
public final class LuaThread: Sendable {
    /// Several times what the deepest recursion measured in a debug build (under 768 KB).
    public static let defaultStackSize = 4 << 20

    private let core: Core

    public init(name: String, stackSize: Int = LuaThread.defaultStackSize) {
        let core = Core()
        self.core = core
        // The thread holds the core, never this object, so releasing the last reference stops it.
        let thread = Thread { core.run() }
        thread.name = name
        thread.stackSize = stackSize
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    deinit {
        core.stop()
    }

    /// Queues work and returns at once.
    public func async(_ work: @escaping @Sendable () -> Void) {
        core.submit(work)
    }

    /// Queues work and suspends until it has run.
    public func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            core.submit { continuation.resume(returning: work()) }
        }
    }

    /// Queues work and blocks until it has run. Never call this from the thread itself.
    public func sync<T: Sendable>(_ work: @escaping @Sendable () -> T) -> T {
        let done = DispatchSemaphore(value: 0)
        let box = ResultBox<T>()
        core.submit {
            box.value = work()
            done.signal()
        }
        done.wait()
        // The semaphore orders this read after the write above.
        return box.value!
    }

    private final class ResultBox<T>: @unchecked Sendable {
        var value: T?
    }

    private final class Core: @unchecked Sendable {
        private let condition = NSCondition()
        private var queue: [@Sendable () -> Void] = []
        private var stopped = false

        func submit(_ work: @escaping @Sendable () -> Void) {
            condition.lock()
            queue.append(work)
            condition.signal()
            condition.unlock()
        }

        func stop() {
            condition.lock()
            stopped = true
            condition.signal()
            condition.unlock()
        }

        func run() {
            while true {
                condition.lock()
                while queue.isEmpty && !stopped { condition.wait() }
                guard !queue.isEmpty else {
                    condition.unlock()
                    return
                }
                let work = queue.removeFirst()
                condition.unlock()
                autoreleasepool { work() }
            }
        }
    }
}
