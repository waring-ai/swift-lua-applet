import SwiftUI

/// Geometry in projected coordinates, shared by drawing and hit testing.
struct AppletChart3DProjectedMark {
    struct Vertex {
        let unit: SIMD3<Double>
        let position: AppletChart3DProjection.Position
    }

    struct Hit: Equatable {
        let key: AppletValue
        let point: CGPoint
        let tooltip: String
    }

    let path: Path
    let depth: Double
    let color: Color
    var lineWidth: CGFloat?
    var point: CGPoint?
    var hitRadius: CGFloat = 0
    var key: AppletValue?
    var tooltip: String?
    var vertices: [Vertex] = []
    var surfaceID: String?
}

extension AppletChart3DProjectedMark {
    static func path(_ points: [CGPoint], closed: Bool = false) -> Path {
        Path { path in
            guard let first = points.first else { return }
            path.move(to: first)
            for point in points.dropFirst() { path.addLine(to: point) }
            if closed { path.closeSubpath() }
        }
    }

    static func disc(_ center: CGPoint, radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    static func hit(
        at location: CGPoint,
        marks: [Self],
        projection: AppletChart3DProjection
    ) -> Hit? {
        var directHit: Candidate?
        var nearest: Candidate?
        for mark in marks {
            guard let candidate = mark.candidate(at: location, projection: projection) else { continue }
            if candidate.isDirect {
                if candidate.depth >= (directHit?.depth ?? -.infinity) { directHit = candidate }
            } else if candidate.isNearer(than: nearest) {
                nearest = candidate
            }
        }
        return (directHit ?? nearest)?.hit
    }

    static func keys(in region: CGRect, marks: [Self]) -> [AppletValue] {
        var seen = Set<AppletValue>()
        return marks.compactMap { mark in
            guard let point = mark.point, region.contains(point), let key = mark.key,
                  seen.insert(key).inserted else { return nil }
            return key
        }
    }
}
