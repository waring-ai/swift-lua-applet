import Foundation

/// What a text field with `format = "number"` holds: a number within its `min` and `max`, or nothing.
nonisolated enum AppletNumberEntry {
    /// The number `text` reads as, or nil for anything else, including infinity and not-a-number.
    static func number(from text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespaces)).flatMap { $0.isFinite ? $0 : nil }
    }

    /// `number` moved inside the field's `min` and `max`, either of which may be missing.
    static func clamped(_ number: Double, for node: AppletNode) -> Double {
        var number = number
        if let low = node.number("min") { number = max(number, low) }
        if let high = node.number("max") { number = min(number, high) }
        return number
    }

    /// The field's `value` setting as a number in range, or nothing when it gave none a number can be.
    static func initialValue(for node: AppletNode) -> AppletValue {
        let given = node.props["value"]
        guard let start = given?.number ?? given?.string.flatMap(number(from:)) else { return .null }
        return .number(clamped(start, for: node))
    }
}
