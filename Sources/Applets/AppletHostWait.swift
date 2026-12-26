import Foundation

/// How long the host's functions have waited on something outside the script, such as another device's reply. That is
/// not the script's own time, so neither Lua's deadline nor the watchdog counts it, up to an allowance for each step.
///
/// The interpreter thread waits; the watchdog reads `seconds` from elsewhere.
nonisolated final class AppletHostWait: @unchecked Sendable {
    private let allowance: Double
    private let lock = NSLock()
    // Guarded by `lock`.
    private var finished = 0.0
    private var usedThisStep = 0.0
    private var start: UInt64?

    init(allowance: Double) {
        self.allowance = allowance
    }

    /// Every wait so far, the one under way included, without what went past a step's allowance.
    var seconds: Double {
        lock.withLock { finished + allowed(elapsed) }
    }

    func beginStep() {
        lock.withLock { usedThisStep = 0 }
    }

    func begin() {
        lock.withLock { start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
    }

    /// Ends the wait `begin` started and returns how much of it the script is given back.
    func end() -> Double {
        lock.withLock {
            let wait = allowed(elapsed)
            finished += wait
            usedThisStep += wait
            start = nil
            return wait
        }
    }

    private var elapsed: Double {
        start.map { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - $0) / 1_000_000_000 } ?? 0
    }

    private func allowed(_ wait: Double) -> Double {
        min(wait, max(0, allowance - usedThisStep))
    }
}
