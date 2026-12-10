import Foundation

/// Hands `on_hover` to the script once the pointer settles, with where it ended up, so sweeping the pointer across a
/// list does not queue a render for every element it crosses, and passing straight over one sends nothing.
@MainActor
final class AppletHoverThrottle {
    /// How long the pointer must stay put, in or out, before the script hears of it.
    static let interval = Duration.milliseconds(80)

    /// Where the pointer is, by element id.
    private var latest: [String: Bool] = [:]
    /// Where the script last heard the pointer was, by element id. Out until it hears otherwise.
    private var delivered: [String: Bool] = [:]
    private var pending: [String: Task<Void, Never>] = [:]

    /// Notes that the pointer moved into or out of element `id`. `deliver` runs with where the pointer is once it has
    /// stayed there for `interval`, never twice at once for one element and never with what was delivered last.
    func update(_ id: String, inside: Bool, deliver: @escaping @MainActor (Bool) async -> Void) {
        latest[id] = inside
        guard pending[id] == nil else { return }
        pending[id] = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.interval)
                guard !Task.isCancelled, let self else { return }
                guard let inside = latest[id], (delivered[id] ?? false) != inside else {
                    pending[id] = nil
                    return
                }
                delivered[id] = inside
                await deliver(inside)
            }
        }
    }

    /// Forgets everything, as when the script starts over.
    func cancel() {
        pending.values.forEach { $0.cancel() }
        pending = [:]
        latest = [:]
        delivered = [:]
    }
}
