import SwiftUI

/// Places measured labels over projected ticks and tests collisions in screen coordinates.
struct AppletChartProjectedLabels: Layout {
    let positions: [CGPoint]
    let size: CGSize
    let isVertical: Bool
    let avoidsCollisions: Bool
    let truncates: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var occupied: [CGRect] = []
        for (index, label) in subviews.enumerated() {
            let position = positions[index]
            let proposal = self.proposal(for: position, index: index)
            let measured = label.sizeThatFits(proposal)
            let width = isVertical ? measured.height : measured.width
            let height = isVertical ? measured.width : measured.height
            let frame = CGRect(x: position.x - width / 2, y: position.y - height / 2, width: width, height: height)
            if avoidsCollisions && occupied.contains(where: { $0.intersects(frame) }) {
                // Skipping placement would cause SwiftUI to place the view at the center.
                label.place(at: CGPoint(x: -width - height, y: -width - height), proposal: proposal)
            } else {
                if avoidsCollisions { occupied.append(frame.insetBy(dx: -2, dy: -2)) }
                label.place(
                    at: CGPoint(x: bounds.minX + position.x, y: bounds.minY + position.y),
                    anchor: .center,
                    proposal: proposal
                )
            }
        }
    }

    private func proposal(for position: CGPoint, index: Int) -> ProposedViewSize {
        guard truncates else { return .unspecified }
        let neighbors = [index - 1, index + 1].filter { positions.indices.contains($0) }
        let spacing = neighbors.map { neighbor in
            hypot(positions[neighbor].x - position.x, positions[neighbor].y - position.y)
        }
        guard let nearest = spacing.min() else { return .unspecified }
        return ProposedViewSize(width: max(1, nearest - 4), height: nil)
    }
}
