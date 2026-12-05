import SwiftUI

struct AppletChartPresentationLabel: View {
    let label: AppletChartPresentation.Label
    var color: Color?
    var isCallout = false
    var truncates = false
    @Environment(\.appletTheme) private var theme

    var body: some View {
        let background = theme.appletColor(label.background) ?? (isCallout ? theme.panel : nil)
        HStack(spacing: 4) {
            if let symbol = label.symbol {
                Image(systemName: symbol).accessibilityHidden(label.text != nil)
            }
            if let text = label.text {
                Text(text)
            }
        }
        .font(.system(size: min(96, max(6, label.size ?? 11)), weight: weight))
        .foregroundStyle(theme.appletColor(label.color) ?? color ?? theme.ink2)
        .padding(.horizontal, background == nil ? 0 : 6)
        .padding(.vertical, background == nil ? 0 : 3)
        .background {
            if let background {
                RoundedRectangle(cornerRadius: 4).fill(background)
            }
        }
        .lineLimit(truncates ? 1 : nil)
        .fixedSize(horizontal: !truncates, vertical: true)
    }

    private var weight: Font.Weight {
        switch label.weight {
        case "bold": .bold
        case "medium": .medium
        case "semibold": .semibold
        default: .regular
        }
    }
}
