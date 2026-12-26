import SwiftUI

/// Tabs along the top, or a sidebar down the side. Either way one of the element's tabs shows
/// at a time, and which one is the element's value. A sidebar becomes a tab bar where the width is
/// compact, as on an iPhone, since the two would not fit beside each other.
struct AppletTabsView: View {
    let node: AppletNode
    let session: AppletSession
    /// Whether the element has a height of its own to fill. What it shows then scrolls inside
    /// it while the tab bar or the sidebar stays put, unless the tab says `scroll = false`.
    let fills: Bool
    @Environment(\.appletTheme) private var theme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var tabs: [AppletNode] { node.tabs }

    private var selected: AppletNode? {
        let value = session.value(for: node)
        return tabs.first { $0.tabKey == value } ?? tabs.first
    }

    var body: some View {
        if node.kind == .sidebar, horizontalSizeClass != .compact {
            HStack(alignment: .top, spacing: 0) {
                sidebar
                    .frame(width: min(max(node.number("sidebar_width") ?? 180, 80), 400))
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(theme.field)
                Rectangle().fill(theme.line).frame(width: 0.5)
                pane(inset: EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 0))
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if node.string("style") == "segmented" { segments } else { bar }
                // A sidebar's tabs count on the room it keeps around them, so they do not touch the screen's edges.
                let side: CGFloat = node.kind == .sidebar ? 16 : 0
                pane(inset: EdgeInsets(top: 12, leading: side, bottom: side, trailing: side))
            }
        }
    }

    // MARK: - What the selected tab shows

    /// The selected tab's content, set off from the bar or the sidebar unless the tab pads
    /// itself.
    @ViewBuilder private func pane(inset: EdgeInsets) -> some View {
        if let selected {
            let content = AppletNodeView(node: selected, session: session)
                .padding(selected.props.keys.contains { $0.hasPrefix("padding") } ? EdgeInsets() : inset)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            if fills, selected.props["scroll"] == .bool(false) {
                // The tab's own split views and scroll views do the scrolling, in all the room it has.
                content.frame(maxHeight: .infinity, alignment: .topLeading)
            } else if fills {
                // A new tab starts at its top.
                ScrollView(.vertical) { content }.id(selected.id)
                    .modifier(AppletScrollReader(scope: nil, session: session))
            } else {
                content
            }
        }
    }

    private func select(_ tab: AppletNode) {
        session.setValue(tab.tabKey, for: node)
    }

    // MARK: - Tab bar

    #if os(macOS)
    private static let barPadding: CGFloat = 4
    #else
    /// Tall enough for a finger.
    private static let barPadding: CGFloat = 10
    #endif

    private var bar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(tabs) { tab in
                    let isSelected = tab.id == selected?.id
                    Button { select(tab) } label: {
                        AppletTabLabel(tab: tab)
                            .padding(.horizontal, 10).padding(.top, Self.barPadding).padding(.bottom, Self.barPadding + 4)
                            .overlay(alignment: .bottom) {
                                Rectangle().fill(isSelected ? theme.accent : .clear).frame(height: 2)
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(isSelected ? theme.ink : theme.ink2)
                    .disabled(tab.flag("disabled"))
                    .opacity(tab.flag("disabled") ? 0.45 : 1)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(theme.line).frame(height: 0.5) }
    }

    private var segments: some View {
        Picker("", selection: Binding(get: { selected?.tabKey ?? .null }, set: { session.setValue($0, for: node) })) {
            ForEach(tabs) { Text($0.string("label") ?? "").tag($0.tabKey) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    // MARK: - Sidebar

    @ViewBuilder private var sidebar: some View {
        if fills {
            ScrollView(.vertical) { items }
        } else {
            items
        }
    }

    private var items: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                let isSelected = tab.id == selected?.id
                // A run of tabs that share a group sits under the group's name.
                if let group = tab.string("group"), index == 0 || tabs[index - 1].string("group") != group {
                    Text(group).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(theme.ink3).textCase(.uppercase)
                        .padding(.horizontal, 8).padding(.top, index == 0 ? 2 : 10).padding(.bottom, 2)
                }
                Button { select(tab) } label: {
                    AppletTabLabel(tab: tab, fillsWidth: true)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6).fill(isSelected ? theme.accent.opacity(0.16) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(isSelected ? theme.ink : theme.ink2)
                .disabled(tab.flag("disabled"))
                .opacity(tab.flag("disabled") ? 0.45 : 1)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(8)
    }
}

/// A tab's name as its bar or sidebar shows it: an optional symbol, the title, and an optional
/// count or word beside it.
private struct AppletTabLabel: View {
    let tab: AppletNode
    var fillsWidth = false
    @Environment(\.appletTheme) private var theme

    var body: some View {
        HStack(spacing: 6) {
            if let symbol = tab.string("symbol") {
                Image(systemName: symbol).font(.system(size: 11.5)).frame(width: fillsWidth ? 16 : nil)
            }
            Text(tab.string("label") ?? "").font(.system(size: 12.5, weight: .medium)).lineLimit(1)
            if fillsWidth { Spacer(minLength: 4) }
            if let badge = tab.props["badge"]?.text {
                Text(badge).font(.system(size: 10, weight: .semibold)).foregroundStyle(theme.ink2)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(theme.ink3.opacity(0.22)))
            }
        }
    }
}
