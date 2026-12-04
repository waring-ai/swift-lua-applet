import SwiftUI

/// How a grid's columns are sized and where its cells fall. No view code: the arithmetic is
/// here so it can be checked without drawing anything.
nonisolated enum AppletGrid {
    /// One column: a fixed width in points, or a share of the room the fixed columns leave.
    enum Track: Hashable, Sendable {
        case points(Double)
        case share(Double)
    }

    /// Where one cell sits.
    struct Cell: Hashable, Sendable {
        var row: Int
        var column: Int
        var span: Int
    }

    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    static let maxColumns = 12

    /// The columns a grid's `columns` setting asks for: a count of equal columns, or a width
    /// for each such as `"200 1fr 2fr"`. Two equal columns when it is left out.
    static func tracks(_ columns: AppletValue?, of id: String) throws -> [Track] {
        switch columns {
        case nil, .null?:
            return [.share(1), .share(1)]
        case .number(let count)?:
            guard count.isFinite else { throw Failure(message: "columns on '\(id)' must be a count from 1 to \(maxColumns)") }
            return Array(repeating: .share(1), count: Int(max(1, min(Double(maxColumns), count))))
        case .string(let text)?:
            let tokens = text.split { $0 == " " || $0 == "," }
            let tracks = tokens.compactMap { track(String($0)) }
            guard !tracks.isEmpty, tracks.count == tokens.count, tracks.count <= maxColumns else {
                throw Failure(message: "columns on '\(id)' must be a count from 1 to \(maxColumns), or 1 to \(maxColumns) widths such as \"200 1fr 2fr\": points, or fr for a share of the room left")
            }
            return tracks
        case .bool?:
            throw Failure(message: "columns on '\(id)' must be a count or a list of widths")
        }
    }

    private static func track(_ token: String) -> Track? {
        if token.hasSuffix("fr") {
            guard let share = Double(token.dropLast(2)), share > 0, share.isFinite else { return nil }
            return .share(share)
        }
        guard let points = Double(token.hasSuffix("px") ? String(token.dropLast(2)) : token), points >= 0, points.isFinite else {
            return nil
        }
        return .points(points)
    }

    /// Fills rows left to right: a cell that does not fit in what is left of its row starts the
    /// next one. A span wider than the grid is cut to its width.
    static func cells(spans: [Int], columns: Int) -> [Cell] {
        var row = 0
        var column = 0
        return spans.map { wanted in
            let span = max(1, min(columns, wanted))
            if column + span > columns {
                row += 1
                column = 0
            }
            defer { column += span }
            return Cell(row: row, column: column, span: span)
        }
    }

    /// Each column's width in `width` points: fixed columns take theirs, and the rest is
    /// divided among the shares.
    static func widths(_ tracks: [Track], spacing: Double, in width: Double) -> [Double] {
        let fixed = tracks.reduce(0.0) { if case .points(let points) = $1 { $0 + points } else { $0 } }
        let shares = tracks.reduce(0.0) { if case .share(let share) = $1 { $0 + share } else { $0 } }
        let room = max(0, width - fixed - spacing * Double(tracks.count - 1))
        return widths(tracks, unit: shares > 0 ? room / shares : 0)
    }

    static func widths(_ tracks: [Track], unit: Double) -> [Double] {
        tracks.map { track in
            switch track {
            case .points(let points): points
            case .share(let share): share * unit
            }
        }
    }
}

/// How many columns a grid's child covers.
nonisolated struct AppletGridSpan: LayoutValueKey {
    static let defaultValue = 1
}

/// Lays an applet grid's children out in the columns its script asked for. Every cell is as
/// wide as the columns it covers and as tall as the tallest cell in its row.
struct AppletGridLayout: Layout {
    var tracks: [AppletGrid.Track]
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let plan = plan(width: proposal.width, subviews: subviews)
        return CGSize(width: plan.width, height: plan.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let plan = plan(width: bounds.width, subviews: subviews)
        for (index, subview) in subviews.enumerated() {
            let frame = plan.frames[index]
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    private struct Plan {
        var width: CGFloat
        var height: CGFloat
        var frames: [CGRect]
    }

    private func plan(width: CGFloat?, subviews: Subviews) -> Plan {
        let cells = AppletGrid.cells(spans: subviews.map { $0[AppletGridSpan.self] }, columns: tracks.count)
        let widths: [CGFloat]
        if let width, width.isFinite {
            widths = AppletGrid.widths(tracks, spacing: spacing, in: width).map { CGFloat($0) }
        } else {
            widths = AppletGrid.widths(tracks, unit: naturalUnit(cells, subviews: subviews)).map { CGFloat($0) }
        }
        var starts: [CGFloat] = []
        var x: CGFloat = 0
        for column in widths {
            starts.append(x)
            x += column + spacing
        }
        let sizes = zip(cells, subviews).map { cell, subview in
            let width = widths[cell.column..<cell.column + cell.span].reduce(0, +) + spacing * CGFloat(cell.span - 1)
            return CGSize(width: width, height: subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
        }
        var heights = Array(repeating: CGFloat.zero, count: (cells.last?.row ?? -1) + 1)
        for (cell, size) in zip(cells, sizes) {
            heights[cell.row] = max(heights[cell.row], size.height)
        }
        var tops: [CGFloat] = []
        var y: CGFloat = 0
        for row in heights {
            tops.append(y)
            y += row + spacing
        }
        let frames = zip(cells, sizes).map { cell, size in
            CGRect(x: starts[cell.column], y: tops[cell.row], width: size.width, height: heights[cell.row])
        }
        return Plan(width: max(0, x - spacing), height: max(0, y - spacing), frames: frames)
    }

    /// With no width offered, a share is as wide as the widest single-column cell needs.
    private func naturalUnit(_ cells: [AppletGrid.Cell], subviews: Subviews) -> Double {
        var unit = 0.0
        for (cell, subview) in zip(cells, subviews) where cell.span == 1 {
            guard case .share(let share) = tracks[cell.column] else { continue }
            unit = max(unit, Double(subview.sizeThatFits(.unspecified).width) / share)
        }
        return unit
    }
}
