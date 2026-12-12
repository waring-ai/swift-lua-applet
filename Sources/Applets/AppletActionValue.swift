import Foundation

/// Checks a value handed to a control from outside the applet, and puts it in the shape the control itself would
/// write, so a script cannot tell a host's value from the person's.
nonisolated enum AppletActionValue {
    /// `given` as `node` holds it. Throws, saying what the control takes, when it cannot hold it.
    static func fitted(_ given: AppletValue, for node: AppletNode) throws -> AppletValue {
        switch node.kind {
        case .textfield where node.string("format") == "number":
            return try number(given, for: node)
        case .textfield, .texteditor:
            guard case .string = given else { throw failure("This control takes text.") }
            return given
        case .toggle, .disclosure, .popover:
            guard case .bool = given else { throw failure("This control takes true or false.") }
            return given
        case .slider, .stepper:
            guard case .number(let number) = given, number.isFinite else {
                throw failure("This control takes a number.")
            }
            let low = node.number("min") ?? -Double.greatestFiniteMagnitude
            let high = max(low, node.number("max") ?? Double.greatestFiniteMagnitude)
            return .number(min(max(number, low), high))
        case .picker:
            guard node.options.contains(where: { $0.value == given }) else {
                throw failure("The value must be one of this picker's options: \(list(node.options.map(\.value))).")
            }
            return given
        case .tabs, .sidebar:
            let tabs = node.tabs.filter { !$0.flag("disabled") }
            guard tabs.contains(where: { $0.tabKey == given }) else {
                throw failure("The value must be one of its tabs: \(list(tabs.map(\.tabKey))).")
            }
            return given
        case .datepicker:
            return try date(given, for: node)
        case .colorpicker:
            guard let components = AppletColorValue.components(from: given.string) else {
                throw failure("This control takes a colour such as \"#FF8000\".")
            }
            return .string(AppletColorValue.text(for: components, includesOpacity: node.flag("supports_opacity")))
        case .chart:
            return try chartPick(given, for: node)
        case .table:
            return try tablePick(given, for: node)
        default:
            throw failure("A \(node.kind.rawValue) holds no value. Tap it if it has an on_tap handler.")
        }
    }

    // MARK: - Private helpers

    private static func number(_ given: AppletValue, for node: AppletNode) throws -> AppletValue {
        switch given {
        case .null:
            return .null
        case .number(let number) where number.isFinite:
            return .number(AppletNumberEntry.clamped(number, for: node))
        case .string(let text):
            if text.trimmingCharacters(in: .whitespaces).isEmpty { return .null }
            guard let number = AppletNumberEntry.number(from: text) else {
                throw failure("This field takes a number, or null to empty it.")
            }
            return .number(AppletNumberEntry.clamped(number, for: node))
        default:
            throw failure("This field takes a number, or null to empty it.")
        }
    }

    private static func date(_ given: AppletValue, for node: AppletNode) throws -> AppletValue {
        let components = AppletDateValue.Components(node)
        guard let date = AppletDateValue.date(from: given.string) else {
            let example = switch components {
            case .date: "\"2026-12-10\""
            case .time: "\"14:30\""
            case .datetime: "\"2026-12-10T14:30\""
            }
            throw failure("This date picker takes ISO 8601 text in local time, such as \(example).")
        }
        return .string(AppletDateValue.text(for: date, components))
    }

    private static func chartPick(_ given: AppletValue, for node: AppletNode) throws -> AppletValue {
        guard AppletChartSelection(node) == .axis else {
            throw failure(
                "Only a chart with selectable = true can be picked from here; this one takes no picks or a "
                    + "selection that needs the pointer."
            )
        }
        let keys = AppletChart.keys(in: node)
        guard given == .null || keys.contains(given) else {
            throw failure("The value must be something the chart plots (\(list(keys))), or null to pick nothing.")
        }
        return given
    }

    private static func tablePick(_ given: AppletValue, for node: AppletNode) throws -> AppletValue {
        let selection = AppletTableSelection(node)
        let keys = Set(node.rows.flattened.map(\.key))
        switch selection.mode {
        case .none:
            throw failure("This table takes no picks. Its script must give it selectable = true or \"multiple\".")
        case .single:
            guard given == .null || keys.contains(given) else {
                throw failure("The value must be the key of one of the table's rows, or null to pick none.")
            }
            return given
        case .multiple:
            let picked: [AppletValue] = switch given {
            case .null: []
            case .list(let items): items
            default: [given]
            }
            guard picked.allSatisfy(keys.contains) else {
                throw failure("Every value must be the key of one of the table's rows.")
            }
            return .list(picked)
        }
    }

    private static func list(_ values: [AppletValue]) -> String {
        let shown = values.prefix(12).map(\.text).joined(separator: ", ")
        return values.count > 12 ? shown + ", …" : shown
    }

    private static func failure(_ message: String) -> AppletActionError {
        AppletActionError(message)
    }
}
