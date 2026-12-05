import CoreGraphics
import Foundation

/// Shared projection for rendering, anchored content, and screen-space selection.
nonisolated struct AppletChart3DProjection {
    struct Position {
        let point: CGPoint
        let depth: Double
        let perspective: Double
    }

    let domains: [ClosedRange<Double>]
    let scales: [AppletChartNumericScale]
    let size: CGSize
    let azimuth: Double
    let inclination: Double
    let isPerspective: Bool

    private let transformedDomains: [ClosedRange<Double>?]

    init(
        domains: [ClosedRange<Double>],
        scales: [AppletChartNumericScale],
        size: CGSize,
        azimuth: Double,
        inclination: Double,
        isPerspective: Bool
    ) {
        self.domains = domains
        self.scales = scales
        self.size = size
        self.azimuth = azimuth
        self.inclination = inclination
        self.isPerspective = isPerspective
        transformedDomains = zip(domains, scales).map { domain, scale in scale.transformed(domain) }
    }

    func unit(_ value: SIMD3<Double>) -> SIMD3<Double>? {
        let result = SIMD3(
            normalize(value.x, on: 0),
            normalize(value.y, on: 1),
            normalize(value.z, on: 2)
        )
        guard result.x.isFinite, result.y.isFinite, result.z.isFinite else { return nil }
        return result
    }

    func normalized(_ value: SIMD3<Double>) -> SIMD3<Double>? {
        guard let unit = unit(value), (0..<3).allSatisfy({ (-0.5...0.5).contains(unit[$0]) }) else {
            return nil
        }
        return unit
    }

    func project(_ unit: SIMD3<Double>) -> Position {
        let yaw = -azimuth.truncatingRemainder(dividingBy: 360) * .pi / 180
        let pitch = inclination.truncatingRemainder(dividingBy: 360) * .pi / 180
        let distance = 3.5
        let horizontal = cos(yaw) * unit.x - sin(yaw) * unit.z
        let lateralDepth = sin(yaw) * unit.x + cos(yaw) * unit.z
        let vertical = cos(pitch) * unit.y - sin(pitch) * lateralDepth
        let depth = sin(pitch) * unit.y + cos(pitch) * lateralDepth
        let perspective = isPerspective ? distance / (distance - depth) : 1
        let extent = max(0, min(size.width, size.height) - 48) / 1.65
        return Position(
            point: CGPoint(
                x: size.width / 2 + horizontal * extent * perspective,
                y: size.height / 2 - vertical * extent * perspective
            ),
            depth: depth,
            perspective: perspective
        )
    }

    func normalize(_ value: Double, on axis: Int) -> Double {
        let scale = scales[axis]
        guard let range = transformedDomains[axis] else { return .nan }
        let scaled = scale.transform(value)
        return (scaled - range.lowerBound) / (range.upperBound - range.lowerBound) - 0.5
    }

    func source(at position: Double, on axis: Int) -> Double {
        let domain = domains[axis]
        if position == -0.5 { return domain.lowerBound }
        if position == 0.5 { return domain.upperBound }
        let scale = scales[axis]
        guard let range = transformedDomains[axis] else { return .nan }
        return scale.inverse(range.lowerBound + (position + 0.5) * (range.upperBound - range.lowerBound))
    }
}
