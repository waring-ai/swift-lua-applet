import Charts
import Foundation

/// Numeric scale math shared by source-domain validation and secondary-axis projection.
nonisolated enum AppletChartNumericScale: Equatable {
    case linear
    case logarithmic
    case symmetricLog(Double)
    case squareRoot
    case power(Double)

    init(_ name: String?, exponent: Double?, slope: Double = 1) {
        switch name {
        case "log": self = .logarithmic
        case "symlog", "symmetricLog": self = .symmetricLog(slope)
        case "sqrt", "squareRoot": self = .squareRoot
        case "power": self = .power(exponent ?? .nan)
        default: self = .linear
        }
    }

    var native: ScaleType? {
        switch self {
        case .linear: nil
        case .logarithmic: .log
        case .symmetricLog(let slope): .symmetricLog(slopeAtZero: slope)
        case .squareRoot: .squareRoot
        case .power(let exponent): .power(exponent: exponent)
        }
    }

    var minimum: Double {
        switch self {
        case .linear, .symmetricLog: -.greatestFiniteMagnitude
        case .logarithmic: .leastNonzeroMagnitude
        case .squareRoot, .power: 0
        }
    }

    var fallbackDomain: ClosedRange<Double> { self == .logarithmic ? 1...10 : 0...1 }

    func transform(_ value: Double) -> Double {
        guard value >= minimum else { return .nan }
        switch self {
        case .linear: return value
        case .logarithmic: return log(value)
        case .symmetricLog(let slope): return copysign(log1p(abs(value) * slope), value)
        case .squareRoot: return sqrt(value)
        case .power(let exponent): return pow(value, exponent)
        }
    }

    func inverse(_ value: Double) -> Double {
        switch self {
        case .linear: value
        case .logarithmic: exp(value)
        case .symmetricLog(let slope): copysign(expm1(abs(value)) / slope, value)
        case .squareRoot: value >= 0 ? value * value : .nan
        case .power(let exponent): value >= 0 ? pow(value, 1 / exponent) : .nan
        }
    }

    func transformed(_ domain: ClosedRange<Double>) -> ClosedRange<Double>? {
        let lower = transform(domain.lowerBound)
        let upper = transform(domain.upperBound)
        guard lower < upper, (upper - lower).isFinite else { return nil }
        return lower...upper
    }
}
