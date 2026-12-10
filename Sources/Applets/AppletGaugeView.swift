import SwiftUI

/// `ui.gauge`: a value within a range, as a bar or a ring.
struct AppletGaugeView: View {
    let node: AppletNode

    var body: some View {
        let range = Self.range(of: node)
        let value = min(max(node.number("value") ?? range.lowerBound, range.lowerBound), range.upperBound)
        let gauge = Gauge(value: value, in: range) {
            Text(node.string("label") ?? "")
        } currentValueLabel: {
            if let current = node.props["current_value_label"] { Text(current.text) }
        } minimumValueLabel: {
            if let low = node.props["min_label"] { Text(low.text) }
        } maximumValueLabel: {
            if let high = node.props["max_label"] { Text(high.text) }
        }
        switch node.string("style") {
        case "linear": gauge.gaugeStyle(.linearCapacity)
        case "circular": gauge.gaugeStyle(.accessoryCircularCapacity)
        case "accessory": gauge.gaugeStyle(.accessoryCircular)
        default: gauge
        }
    }

    /// `min` to `max`, 0 to 1 when the script gives neither; a range that is empty or backwards gets a span of one.
    static func range(of node: AppletNode) -> ClosedRange<Double> {
        let low = node.number("min").flatMap { $0.isFinite ? $0 : nil } ?? 0
        let high = node.number("max").flatMap { $0.isFinite ? $0 : nil } ?? 1
        return high > low ? low...high : low...(low + 1)
    }
}
