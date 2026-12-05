import SwiftUI

extension AppletChart3DProjectedMark {
    struct Candidate {
        let hit: Hit
        let distance: CGFloat
        let depth: Double
        let isDirect: Bool

        func isNearer(than other: Self?) -> Bool {
            guard let other else { return true }
            return distance < other.distance || (distance == other.distance && depth >= other.depth)
        }
    }

    func candidate(at location: CGPoint, projection: AppletChart3DProjection) -> Candidate? {
        if let point, let key {
            let distance = hypot(location.x - point.x, location.y - point.y)
            let isDirect = path.contains(location)
            guard isDirect || distance <= hitRadius else { return nil }
            return Candidate(
                hit: Hit(key: key, point: point, tooltip: tooltip ?? key.text),
                distance: distance,
                depth: depth,
                isDirect: isDirect
            )
        }
        if let lineWidth {
            return lineCandidate(at: location, width: lineWidth)
        }
        return faceCandidate(at: location, projection: projection)
    }

    private func lineCandidate(at location: CGPoint, width: CGFloat) -> Candidate? {
        guard let key, vertices.count == 2 else { return nil }
        let start = vertices[0].position.point
        let end = vertices[1].position.point
        let dx = end.x - start.x
        let dy = end.y - start.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 1e-10 else { return nil }
        let offset = (location.x - start.x) * dx + (location.y - start.y) * dy
        let fraction = min(1, max(0, offset / lengthSquared))
        let center = CGPoint(x: start.x + fraction * dx, y: start.y + fraction * dy)
        let distance = hypot(location.x - center.x, location.y - center.y)
        guard distance <= hitRadius else { return nil }
        let intersection = interpolate(vertices, weights: [1 - fraction, fraction])
        return Candidate(
            hit: Hit(key: key, point: center, tooltip: tooltip ?? key.text),
            distance: distance,
            depth: intersection.depth,
            isDirect: distance <= width / 2
        )
    }

    private func faceCandidate(at location: CGPoint, projection: AppletChart3DProjection) -> Candidate? {
        guard key != nil || surfaceID != nil, vertices.count >= 3 else { return nil }
        let bounds = path.boundingRect.insetBy(dx: -1e-8, dy: -1e-8)
        guard bounds.contains(location) else { return nil }
        let origin = vertices[0]
        for index in 1..<(vertices.count - 1) {
            let edge = vertices[index]
            let tip = vertices[index + 1]
            let triangle = [origin, edge, tip]
            guard let weights = triangleWeights(at: location, triangle: triangle) else { continue }
            let intersection = interpolate(triangle, weights: weights)
            let hit: Hit
            if let surfaceID {
                let position = (0..<3).map { axis in
                    projection.source(at: min(0.5, max(-0.5, intersection.unit[axis])), on: axis)
                }
                guard position.allSatisfy(\.isFinite) else { return nil }
                let locationKey = AppletValue.chartPoint(
                    mark: surfaceID,
                    row: 0,
                    x: .number(position[0]),
                    y: .number(position[1]),
                    z: .number(position[2])
                )
                let coordinates = position.map { $0.formatted(.number.precision(.significantDigits(6))) }
                hit = Hit(key: locationKey, point: location, tooltip: coordinates.joined(separator: ", "))
            } else if let key {
                hit = Hit(key: key, point: location, tooltip: tooltip ?? key.text)
            } else {
                return nil
            }
            return Candidate(hit: hit, distance: 0, depth: intersection.depth, isDirect: true)
        }
        return nil
    }

    private func triangleWeights(at location: CGPoint, triangle: [Vertex]) -> [Double]? {
        let a = triangle[0].position.point
        let b = triangle[1].position.point
        let c = triangle[2].position.point
        let determinant = (b.y - c.y) * (a.x - c.x) + (c.x - b.x) * (a.y - c.y)
        guard abs(determinant) > 1e-10 else { return nil }
        let first = ((b.y - c.y) * (location.x - c.x) + (c.x - b.x) * (location.y - c.y)) / determinant
        let second = ((c.y - a.y) * (location.x - c.x) + (a.x - c.x) * (location.y - c.y)) / determinant
        let third = 1 - first - second
        guard min(first, second, third) >= -1e-10 else { return nil }
        return [first, second, third]
    }

    private func interpolate(_ vertices: [Vertex], weights: [Double]) -> (unit: SIMD3<Double>, depth: Double) {
        var total = 0.0
        var unit = SIMD3<Double>.zero
        var depth = 0.0
        for (vertex, weight) in zip(vertices, weights) {
            // Correct screen-space weights for the perspective divide before recovering chart values.
            let weightedPerspective = weight * vertex.position.perspective
            total += weightedPerspective
            unit += weightedPerspective * vertex.unit
            depth += weightedPerspective * vertex.position.depth
        }
        return (unit / total, depth / total)
    }
}
