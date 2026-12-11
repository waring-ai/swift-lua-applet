import Foundation

/// Where content that leaves room over in its row sits: a grid's columns, or each line of a flow.
nonisolated enum AppletJustify: String, Sendable {
    case leading
    case center
    case trailing

    /// How far in from the leading edge content `content` wide starts in a row `width` wide. Content with no row
    /// to sit in, or wider than its row, starts at the edge.
    func indent(content: Double, in width: Double?) -> Double {
        guard let width, width.isFinite else { return 0 }
        let room = max(0, width - content)
        return switch self {
        case .leading: 0
        case .center: room / 2
        case .trailing: room
        }
    }
}
