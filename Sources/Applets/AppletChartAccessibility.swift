import Charts
import SwiftUI

extension AppletNode {
    func accessibilityLabel(for point: AppletChartPoint?) -> String? {
        point?.accessibilityLabel ?? props["accessibility_label"]?.text
    }

    func accessibilityValue(for point: AppletChartPoint?) -> String? {
        point?.accessibilityValue ?? props["accessibility_value"]?.text
    }

    /// Native vector projections apply to every row. Mixed overrides fall back to individual
    /// marks so rows without an override retain the native descriptions.
    var hasUniformAccessibilityOverrides: Bool {
        let hasLabel = accessibilityLabel(for: points.first) != nil
        let hasValue = accessibilityValue(for: points.first) != nil
        return points.allSatisfy {
            (accessibilityLabel(for: $0) != nil) == hasLabel && (accessibilityValue(for: $0) != nil) == hasValue
        }
    }
}

extension ChartContent {
    @ChartContentBuilder
    func appletAccessibility(_ mark: AppletNode, point: AppletChartPoint? = nil) -> some ChartContent {
        if let label = mark.accessibilityLabel(for: point), let value = mark.accessibilityValue(for: point) {
            accessibilityLabel(label).accessibilityValue(value)
        } else if let label = mark.accessibilityLabel(for: point) {
            accessibilityLabel(label)
        } else if let value = mark.accessibilityValue(for: point) {
            accessibilityValue(value)
        } else {
            self
        }
    }
}
