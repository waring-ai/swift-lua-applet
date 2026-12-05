import Charts
import SwiftUI

struct AppletChartLegend: ViewModifier {
    let node: AppletNode
    let seriesColors: [String: Color]
    let session: AppletSession
    @Environment(\.appletTheme) private var theme

    func body(content: Content) -> some View {
        if node.string("legend") == "hidden" || node.chartPresentation.legendEntries?.isEmpty == true {
            content.chartLegend(.hidden)
        } else if let entries = node.chartPresentation.legendEntries {
            customLegend(entries, content: content.chartLegend(.hidden))
        } else {
            content.appletChartLegend(node.string("legend"))
        }
    }

    private func customLegend<Plot: View>(
        _ entries: [AppletChartPresentation.LegendEntry],
        content: Plot
    ) -> some View {
        let placement = node.string("legend")
        let isSide = placement == "leading" || placement == "trailing"
        let precedesPlot = placement == "top" || placement == "leading"
        let layout = isSide
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 8))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
        let items = isSide
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            if !precedesPlot { content }
            items {
                ForEach(entries.indices, id: \.self) { index in
                    entry(entries[index])
                }
            }
            if precedesPlot { content }
        }
    }

    @ViewBuilder
    private func entry(_ entry: AppletChartPresentation.LegendEntry) -> some View {
        if let content = entry.content {
            AppletNodeView(node: content, session: session)
        } else if let label = entry.label {
            swatch(entry, label: label)
        }
    }

    private func swatch(_ entry: AppletChartPresentation.LegendEntry, label: String) -> some View {
        let color = theme.appletColor(entry.color) ?? seriesColors[entry.series ?? label] ?? theme.ink3
        return HStack(spacing: 4) {
            if let symbol = entry.symbol {
                Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
            } else {
                Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
            }
            Text(label).foregroundStyle(theme.ink2)
        }
        .font(.system(size: 11))
    }
}
