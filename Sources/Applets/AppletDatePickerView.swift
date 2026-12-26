import SwiftUI

/// `ui.datepicker`: a date, a time of day or both, bounded by `min` and `max`. Its value is ISO 8601 text in
/// local time, as `AppletDateValue` reads and writes it.
struct AppletDatePickerView: View {
    let node: AppletNode
    let session: AppletSession

    var body: some View {
        bounded
            .modifier(AppletDatePickerStyle(name: node.string("style")))
            .modifier(AppletHiddenLabel(isHidden: label.isEmpty))
            .fixedSize()
            .accessibilityLabel(label.isEmpty ? node.id : label)
    }

    private var label: String { node.string("label") ?? "" }

    private var components: AppletDateValue.Components { AppletDateValue.Components(node) }

    private var displayed: DatePickerComponents {
        switch components {
        case .date: .date
        case .time: .hourAndMinute
        case .datetime: [.date, .hourAndMinute]
        }
    }

    private var low: Date? { AppletDateValue.date(from: node.string("min")) }

    private var high: Date? { AppletDateValue.date(from: node.string("max")) }

    @ViewBuilder private var bounded: some View {
        switch (low, high) {
        case let (low?, high?):
            DatePicker(label, selection: selection, in: low...max(low, high), displayedComponents: displayed)
        case let (low?, nil):
            DatePicker(label, selection: selection, in: low..., displayedComponents: displayed)
        case let (nil, high?):
            DatePicker(label, selection: selection, in: ...high, displayedComponents: displayed)
        case (nil, nil):
            DatePicker(label, selection: selection, displayedComponents: displayed)
        }
    }

    private var selection: Binding<Date> {
        Binding(
            get: { AppletDateValue.date(from: session.value(for: node).string) ?? start },
            set: { session.setValue(.string(AppletDateValue.text(for: $0, components)), for: node) }
        )
    }

    /// What the picker shows while it holds nothing: now, to the minute, within its bounds.
    private var start: Date {
        let now = Date()
        let minute = now.addingTimeInterval(-now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60))
        if let low, minute < low { return low }
        if let high, minute > high { return high }
        return minute
    }
}

private struct AppletDatePickerStyle: ViewModifier {
    let name: String?

    @ViewBuilder func body(content: Content) -> some View {
        switch name {
        #if os(macOS)
        case "field": content.datePickerStyle(.field)
        #endif
        case "graphical": content.datePickerStyle(.graphical)
        default: content.datePickerStyle(.compact)
        }
    }
}
