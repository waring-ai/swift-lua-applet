import Foundation

/// Hands `on_hover` to the script once the pointer settles, with where it ended up, so sweeping the pointer across a
/// list does not queue a render for every element it crosses, and passing straight over one sends nothing.
///
/// One delivery at a time for the whole applet: the next waits until the script has handled the last, and then
/// carries where the pointer is by then, so however many elements the pointer crosses, at most one hover event waits
/// in the session's queue.
@MainActor
final class AppletHoverThrottle {
    /// How long the pointer must stay put, in or out, before the script hears of it.
    static let interval = Duration.milliseconds(80)

    private struct Spot {
        /// Whether the pointer is inside the element.
        var isInside: Bool
        /// When the pointer last moved into or out of it.
        var changedAt: ContinuousClock.Instant
    }

    /// Where the pointer is, by element id.
    private var latest: [String: Spot] = [:]
    /// Where the script last heard the pointer was, by element id. Out until it hears otherwise.
    private var delivered: [String: Bool] = [:]
    private var deliver: (@MainActor (String, Bool) async -> Void)?
    private var pending: Task<Void, Never>?

    /// Notes that the pointer moved into or out of element `id`. `deliver` runs with the element and where the
    /// pointer is once it has stayed there for `interval`, never with what was delivered last, and never while
    /// another delivery is under way. Leaving one element is heard before entering the next.
    func update(_ id: String, inside: Bool, deliver: @escaping @MainActor (String, Bool) async -> Void) {
        if latest[id]?.isInside != inside {
            latest[id] = Spot(isInside: inside, changedAt: .now)
        }
        self.deliver = deliver
        guard pending == nil else { return }
        pending = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.interval)
                guard !Task.isCancelled, let self else { return }
                while let (id, inside) = settled() {
                    delivered[id] = inside
                    await self.deliver?(id, inside)
                    guard !Task.isCancelled else { return }
                }
                forgetSettled()
                guard latest.contains(where: { (self.delivered[$0.key] ?? false) != $0.value.isInside }) else {
                    pending = nil
                    return
                }
            }
        }
    }

    /// Forgets the elements that are no longer drawn with an `on_hover`, given the ids of those that are. SwiftUI
    /// reports no exit for a view that goes away under the pointer, so without this an element removed while hovered
    /// would stay inside here, and a later element given its id would enter without the script hearing of it.
    /// Nothing is delivered for them: the script's handler went with the element.
    func keep(_ ids: Set<String>) {
        latest = latest.filter { ids.contains($0.key) }
        delivered = delivered.filter { ids.contains($0.key) }
    }

    /// Forgets everything, as when the script starts over.
    func cancel() {
        pending?.cancel()
        pending = nil
        latest = [:]
        delivered = [:]
        deliver = nil
    }

    /// The next change the script has not heard of whose pointer has stayed put for `interval`: the oldest exit
    /// first, then the oldest entry.
    private func settled() -> (String, Bool)? {
        let now = ContinuousClock.now
        let waiting = latest.filter { id, spot in
            (delivered[id] ?? false) != spot.isInside && now - spot.changedAt >= Self.interval
        }
        let next = waiting.min { left, right in
            if left.value.isInside != right.value.isInside { return !left.value.isInside }
            return left.value.changedAt < right.value.changedAt
        }
        return next.map { ($0.key, $0.value.isInside) }
    }

    /// Drops the elements the pointer is out of and the script knows it, so the record does not grow with every
    /// element ever crossed.
    private func forgetSettled() {
        for (id, spot) in latest where !spot.isInside && (delivered[id] ?? false) == false {
            latest[id] = nil
            delivered[id] = nil
        }
    }
}
