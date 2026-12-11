import Foundation
import LuaSandbox

/// A date picker's value as the script sees it: ISO 8601 text in local time, `2026-12-10` for a date,
/// `14:30:00` for a time of day and `2026-12-10T14:30:00` for both.
nonisolated enum AppletDateValue {
    /// What a date picker lets the person choose, from its `components` setting.
    enum Components: String, CaseIterable, Sendable {
        case date, time, datetime

        init(_ node: AppletNode) {
            self = node.string("components").flatMap(Components.init(rawValue:)) ?? .date
        }

        /// The formatter pattern the value is written in.
        var pattern: String {
            switch self {
            case .date: "yyyy-MM-dd"
            case .time: "HH:mm:ss"
            case .datetime: "yyyy-MM-dd'T'HH:mm:ss"
            }
        }
    }

    /// Every shape a script may give, longest first so that a full date and time is not read as a date.
    private static let patterns = [
        "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd", "HH:mm:ss", "HH:mm",
    ]

    /// The moment `text` names in `timeZone`. A time of day alone falls on `day`.
    ///
    /// The text is read in UTC, where every wall-clock time exists, and only then placed in `timeZone`. Read
    /// directly in a zone whose clocks skip midnight on the day daylight saving starts, such as America/Santiago,
    /// a strict formatter finds no such moment and a date the person picked would read as nothing. The calendar
    /// moves a skipped time forward to the first one that exists instead, which still falls on the same day.
    static func date(from text: String?, on day: Date = Date(), in timeZone: TimeZone = .current) -> Date? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        let utc = TimeZone(identifier: "UTC") ?? .gmt
        for pattern in patterns {
            guard let parsed = formatter(pattern, in: utc).date(from: text) else { continue }
            let local = calendar(in: timeZone)
            var parts = pattern.hasPrefix("yyyy")
                ? calendar(in: utc).dateComponents([.year, .month, .day], from: parsed)
                : local.dateComponents([.year, .month, .day], from: day)
            let time = calendar(in: utc).dateComponents([.hour, .minute, .second], from: parsed)
            parts.hour = time.hour
            parts.minute = time.minute
            parts.second = time.second
            return local.date(from: parts)
        }
        return nil
    }

    /// `date` as the value of a picker showing `components`, in `timeZone`.
    static func text(for date: Date, _ components: Components, in timeZone: TimeZone = .current) -> String {
        formatter(components.pattern, in: timeZone).string(from: date)
    }

    /// The picker's `value` setting written the way the picker itself writes it, or nil when it has none, so a
    /// script reads the same shape whatever it gave. Without a value the picker starts on the current moment but
    /// holds nothing until the person picks: a value taken from the clock would change from render to render.
    static func initialValue(for node: AppletNode) -> AppletValue {
        guard let date = date(from: node.string("value")) else { return .null }
        return .string(text(for: date, Components(node)))
    }

    /// Fails the render when a setting the picker reads is not something it can show.
    static func validate(_ node: AppletNode) throws {
        if let components = node.props["components"], Components(rawValue: components.text) == nil {
            throw LuaError(
                kind: .host,
                message: "components on ui.datepicker '\(node.id)' must be \"date\", \"time\" or \"datetime\""
            )
        }
        for key in ["value", "min", "max"] {
            guard let given = node.props[key] else { continue }
            guard date(from: given.string) != nil else {
                throw LuaError(
                    kind: .host,
                    message: "\(key) on ui.datepicker '\(node.id)' must be ISO 8601 text such as \"2026-12-10\", "
                        + "\"14:30\" or \"2026-12-10T14:30:00\""
                )
            }
        }
    }

    private static func calendar(in timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    /// A strict formatter for one pattern in `timeZone`. Built for each call because `DateFormatter` is not
    /// safe to share between the interpreter's thread and the main actor.
    private static func formatter(_ pattern: String, in timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar(in: timeZone)
        formatter.timeZone = timeZone
        formatter.isLenient = false
        formatter.dateFormat = pattern
        return formatter
    }
}
