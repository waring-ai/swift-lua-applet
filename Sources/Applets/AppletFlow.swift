import SwiftUI

/// Where a flow's children fall: left to right at their own size, starting a new line when the next one does not
/// fit. No view code: the arithmetic is here so it can be checked without drawing anything.
nonisolated enum AppletFlow {
    struct Plan: Equatable {
        var size: CGSize
        var frames: [CGRect]
    }

    /// The children on each line, by index, for children `widths` wide in a flow `width` wide. A child starts a
    /// new line when it would cross the edge, unless it is the first on its line. With no width, all share one line.
    static func lines(widths: [Double], spacing: Double, in width: Double?) -> [Range<Int>] {
        var lines: [Range<Int>] = []
        var start = 0
        var used = 0.0
        for (index, child) in widths.enumerated() {
            if index == start {
                used = child
            } else if let width, used + spacing + child > width + 0.001 {
                lines.append(start..<index)
                start = index
                used = child
            } else {
                used += spacing + child
            }
        }
        if start < widths.count {
            lines.append(start..<widths.count)
        }
        return lines
    }

    /// Each child's frame and the flow's size. A line is as tall as its tallest child, and the others sit in its
    /// middle. Justified, the flow takes all of `width` and each line sits within it; at the leading edge it is
    /// as wide as its widest line.
    static func plan(
        sizes: [CGSize],
        spacing: Double,
        lineSpacing: Double,
        justify: AppletJustify,
        width: Double?
    ) -> Plan {
        let lines = lines(widths: sizes.map { Double($0.width) }, spacing: spacing, in: width)
        let lineWidths = lines.map { line in
            line.reduce(0.0) { $0 + Double(sizes[$1].width) } + spacing * Double(line.count - 1)
        }
        let widest = lineWidths.max() ?? 0
        let span = justify == .leading ? widest : width ?? widest
        var frames = Array(repeating: CGRect.zero, count: sizes.count)
        var y = 0.0
        for (line, lineWidth) in zip(lines, lineWidths) {
            let height = line.map { Double(sizes[$0].height) }.max() ?? 0
            var x = justify.indent(content: lineWidth, in: span)
            for index in line {
                let size = sizes[index]
                let top = y + (height - Double(size.height)) / 2
                frames[index] = CGRect(x: x, y: top, width: size.width, height: size.height)
                x += Double(size.width) + spacing
            }
            y += height + lineSpacing
        }
        return Plan(size: CGSize(width: span, height: max(0, y - lineSpacing)), frames: frames)
    }
}

/// Lays a flow's children out in lines that wrap at the width it is given, each child at its ideal size. A child
/// wider than the flow is offered the flow's width, so its text wraps.
struct AppletFlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat
    var justify: AppletJustify

    func makeCache(subviews: Subviews) -> [CGSize] {
        subviews.map { $0.sizeThatFits(.unspecified) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) -> CGSize {
        plan(width: proposal.width, subviews: subviews, ideals: cache).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) {
        let plan = plan(width: bounds.width, subviews: subviews, ideals: cache)
        for (subview, frame) in zip(subviews, plan.frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    private func plan(width: CGFloat?, subviews: Subviews, ideals: [CGSize]) -> AppletFlow.Plan {
        let offered = width.flatMap { $0.isFinite ? Double($0) : nil }
        let sizes = zip(subviews, ideals).map { subview, ideal in
            guard let offered, Double(ideal.width) > offered else { return ideal }
            let fitted = subview.sizeThatFits(ProposedViewSize(width: CGFloat(offered), height: nil))
            return CGSize(width: min(fitted.width, CGFloat(offered)), height: fitted.height)
        }
        return AppletFlow.plan(
            sizes: sizes,
            spacing: Double(spacing),
            lineSpacing: Double(lineSpacing),
            justify: justify,
            width: offered
        )
    }
}
