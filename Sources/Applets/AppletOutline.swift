import Foundation

/// An applet's interface written out for a reader that cannot see it, such as the agent that wrote the script.
nonisolated enum AppletOutline {
    static let maxOutlineLines = 400
    /// How many of a chart mark's or a table's rows the outline shows.
    static let maxOutlineRows = 8

    /// The interface as indented text, one element a line: kind, `#id`, its text, its current
    /// value, the settings that say what it is for, and the events it handles.
    static func text(_ tree: AppletNode, values: [String: AppletValue]) -> String {
        var lines: [String] = []
        var skipped = 0
        func visit(_ node: AppletNode, depth: Int) {
            guard lines.count < maxOutlineLines else {
                skipped += node.flattened.count
                return
            }
            var line = String(repeating: "  ", count: depth) + node.kind.rawValue + " #" + node.id
            if let label = node.string("label") { line += " " + quoted(label) }
            if node.kind.holdsValue, let start = AppletRuntime.initialValue(for: node) {
                let value = values[node.id] ?? start
                // A secure field's text stays out of what an agent reads back.
                let shown = node.flag("secure") && value != .string("") ? quoted("•••") : value.string.map(quoted) ?? value.text
                line += " value=" + shown
            } else if node.kind == .progress, let value = node.number("value") {
                line += " value=" + AppletValue.format(value)
            }
            for key in ["title", "placeholder", "symbol", "group", "field", "subtitle", "key", "shortcut", "confirm"] {
                if let text = node.string(key) { line += " \(key)=" + quoted(text) }
            }
            if !node.options.isEmpty { line += " options=[" + node.options.map(\.value.text).joined(separator: ", ") + "]" }
            line += plotted(node)
            if node.flag("disabled") { line += " disabled" }
            if node.flag("hidden") { line += " hidden" }
            if !node.handlers.isEmpty { line += " [" + node.handlers.sorted().joined(separator: ", ") + "]" }
            lines.append(line)
            node.children.forEach { visit($0, depth: depth + 1) }
            if !node.contextMenu.isEmpty {
                lines.append(String(repeating: "  ", count: depth + 1) + "context_menu")
                node.contextMenu.forEach { visit($0, depth: depth + 2) }
            }
        }
        visit(tree, depth: 0)
        if skipped > 0 { lines.append("… \(skipped) more elements") }
        return lines.joined(separator: "\n")
    }

    /// What a chart, one of its marks or a table draws: the axis types, the columns, and the
    /// first rows, so an agent can check the data reached it without seeing it.
    private static func plotted(_ node: AppletNode) -> String {
        switch node.kind {
        case .tab:
            // What to set the tabs to, when it is not the tab's title.
            return node.props["value"].map { " value=" + ($0.string.map(quoted) ?? $0.text) } ?? ""
        case .table:
            let named = node.string("key") != nil
            let rows = node.rows.prefix(maxOutlineRows).map { row in
                (named ? row.key.text + ": " : "") + "(" + row.cells.map { $0 == .null ? "" : $0.text }.joined(separator: ", ") + ")"
            }
            let more = node.rows.count > maxOutlineRows ? " …" : ""
            return " rows=\(node.rows.count)" + (rows.isEmpty ? "" : " data=" + rows.joined(separator: " ") + more)
        case .lines:
            return " lines=\(node.textLines.count)" + (node.textLines.last.map { " last=" + quoted($0) } ?? "")
        case .chart:
            return AppletChart.isPie(node) ? "" : " x=\(node.string("x_type") ?? "category") y=\(node.string("y_type") ?? "category")"
        case .rule:
            return ["x", "y"].compactMap { key in node.props[key].map { " \(key)=" + ($0.string.map(quoted) ?? $0.text) } }.joined()
        case .bar, .line, .area, .point, .sector, .rectangle, .surface:
            let columns = ["x", "y", "angle", "series"].compactMap { key in node.string(key).map { " \(key)=" + quoted($0) } }.joined()
            let rows = node.points.prefix(maxOutlineRows).map { point in
                let pair = node.kind == .sector ? "\(point.x.label): \(point.y.label)" : "\(point.x.label), \(point.y.label)"
                return "(" + pair + (node.kind == .sector ? "" : point.series.map { ", " + $0 } ?? "") + ")"
            }
            let more = node.points.count > maxOutlineRows ? " …" : ""
            return columns + " rows=\(node.points.count)" + (rows.isEmpty ? "" : " data=" + rows.joined(separator: " ") + more)
        default:
            return ""
        }
    }

    private static func quoted(_ text: String) -> String {
        let clipped = text.count > 200 ? String(text.prefix(200)) + "…" : text
        return "\"" + clipped.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n") + "\""
    }
}
