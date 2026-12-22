import LuaSandbox
import SwiftUI

/// A snapshot made on the interpreter thread. Colours stay symbolic until SwiftUI supplies the host theme.
nonisolated struct AppletCanvas2D: Hashable, Sendable {
    enum Content: Hashable, Sendable {
        case shape(Shape)
        case text(String, at: CGPoint, size: Double, anchor: String, color: String)
    }

    struct Shape: Hashable, Sendable {
        let path: Path
        let fill: String?
        let direction: String?
        let stroke: String?
        let lineWidth: Double

        func hash(into hasher: inout Hasher) {
            // Path is Equatable but not Hashable. Equality still compares the complete geometry.
            hasher.combine(path.boundingRect)
            hasher.combine(fill)
            hasher.combine(direction)
            hasher.combine(stroke)
            hasher.combine(lineWidth)
        }
    }

    struct Mark: Hashable, Sendable {
        let transform: CGAffineTransform
        let opacity: Double
        let content: Content
    }

    let size: CGSize
    let marks: [Mark]

    // MARK: - Recording

    init(node: AppletNode, commands: LuaValue?) throws {
        func failure(_ message: String) -> LuaError {
            LuaError(kind: .host, message: "ui.canvas2d '\(node.id)': \(message)")
        }
        guard let width = node.number("view_width"), let height = node.number("view_height"),
              (1...65536).contains(width), (1...65536).contains(height),
              let commands = commands?.tableValue?.array, commands.count <= 4096 else {
            throw failure("invalid drawing")
        }
        size = CGSize(width: width, height: height)
        var transform = CGAffineTransform.identity
        var stack: [CGAffineTransform] = []
        var marks: [Mark] = []
        for (index, value) in commands.enumerated() {
            guard let command = value.tableValue, let op = command.fields["op"]?.stringValue else {
                throw failure("invalid command \(index + 1)")
            }
            let input = Input(command: command, location: "ui.canvas2d '\(node.id)' \(op) \(index + 1)")
            switch op {
            case "save":
                guard stack.count < 64 else { throw input.error("at most 64 nested saves") }
                stack.append(transform)
            case "restore":
                guard let saved = stack.popLast() else { throw input.error("restore without save") }
                transform = saved
            case "translate":
                transform = try transform.translatedBy(x: input.number(0), y: input.number(1))
            case "scale":
                transform = try transform.scaledBy(x: input.number(0), y: input.number(1))
            case "rotate":
                transform = try transform.rotated(by: input.number(0) * .pi / 180)
            default:
                let opacity = try input.setting("opacity", default: 1, range: 0...1)
                marks.append(Mark(transform: transform, opacity: opacity, content: try input.content(op)))
                continue
            }
            let components = [transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty]
            guard components.allSatisfy({ abs($0) <= 1_000_000 }),
                  abs(transform.a * transform.d - transform.b * transform.c) >= 1e-10 else {
                throw input.error("transform is too large or singular")
            }
        }
        guard stack.isEmpty else { throw failure("save without restore") }
        self.marks = marks
    }

    // MARK: - Command arguments

    private struct Input {
        let command: LuaTable
        let location: String

        func error(_ message: String) -> LuaError {
            LuaError(kind: .host, message: "\(location): \(message)")
        }

        func number(_ index: Int) throws -> Double {
            guard command.array.indices.contains(index),
                  let value = command.array[index].doubleValue, abs(value) <= 1_000_000 else {
                throw error("invalid coordinate")
            }
            return value
        }

        func point(_ index: Int) throws -> CGPoint {
            try CGPoint(x: number(index), y: number(index + 1))
        }

        func setting(_ key: String, default fallback: Double, range: ClosedRange<Double>) throws -> Double {
            guard let value = command.fields[key] else { return fallback }
            guard let number = value.doubleValue, range.contains(number) else {
                throw error("\(key) must be between \(range.lowerBound) and \(range.upperBound)")
            }
            return number
        }

        func content(_ op: String) throws -> Content {
            let fields = command.fields
            if op == "text" {
                let anchor = fields["anchor"]?.stringValue ?? "center"
                guard let text = command.array.first?.stringValue,
                      ["leading", "center", "trailing"].contains(anchor) else {
                    throw error("text needs a string and a leading, center or trailing anchor")
                }
                return try .text(
                    text,
                    at: point(1),
                    size: setting("size", default: 13, range: 1...512),
                    anchor: anchor,
                    color: fields["color"]?.stringValue ?? "ink"
                )
            }
            var fill = fields["fill"]?.stringValue
            var stroke = fields["stroke"]?.stringValue
            if fill == nil && stroke == nil {
                if op == "line" || op == "path" {
                    stroke = "ink"
                } else {
                    fill = "accent"
                }
            }
            return try .shape(Shape(
                path: geometry(op),
                fill: fill,
                direction: fields["direction"]?.stringValue,
                stroke: stroke,
                lineWidth: setting("line_width", default: 1, range: 0.01...1024)
            ))
        }

        // MARK: - Geometry

        func geometry(_ op: String) throws -> Path {
            switch op {
            case "rect", "ellipse":
                let width = try number(2)
                let height = try number(3)
                guard width >= 0, height >= 0 else { throw error("negative width or height") }
                let rect = try CGRect(origin: point(0), size: CGSize(width: width, height: height))
                if op == "ellipse" { return Path(ellipseIn: rect) }
                let radius = try setting("corner_radius", default: 0, range: 0...1_000_000)
                return Path(roundedRect: rect, cornerRadius: min(radius, min(width, height) / 2))
            case "circle":
                let center = try point(0)
                let radius = try number(2)
                guard radius >= 0 else { throw error("negative radius") }
                let rect = CGRect(origin: center, size: .zero).insetBy(dx: -radius, dy: -radius)
                return Path(ellipseIn: rect)
            case "line":
                var path = Path()
                try path.move(to: point(0))
                try path.addLine(to: point(2))
                return path
            case "path":
                return try customPath()
            default:
                throw error("unknown drawing command")
            }
        }

        func customPath() throws -> Path {
            guard let segments = command.array.first?.tableValue?.array, !segments.isEmpty else {
                throw error("expected path segments")
            }
            var path = Path()
            var needsMove = true
            for (index, value) in segments.enumerated() {
                guard let part = value.tableValue, let op = part.array.first?.stringValue else {
                    throw error("invalid path segment")
                }
                let segment = Input(command: part, location: "\(location) segment \(index + 1)")
                if needsMove && op != "move" { throw segment.error("begin a subpath with move") }
                needsMove = op == "close"
                switch op {
                case "move": try path.move(to: segment.point(1))
                case "line": try path.addLine(to: segment.point(1))
                case "quad": try path.addQuadCurve(to: segment.point(3), control: segment.point(1))
                case "curve":
                    try path.addCurve(
                        to: segment.point(5),
                        control1: segment.point(1),
                        control2: segment.point(3)
                    )
                case "close": path.closeSubpath()
                default: throw segment.error("unknown path segment")
                }
            }
            return path
        }
    }
}
