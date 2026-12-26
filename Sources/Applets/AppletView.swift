import SwiftUI

/// A running applet: its interface, the script's error if it has one, and what it printed.
public struct AppletView: View {
    private let session: AppletSession
    private let countsAsOnScreen: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.hostAppletTheme) private var hostTheme
    @State private var isShowingLog = false

    /// Pass false for `countsAsOnScreen` when the person does not see the view, such as one drawn only to be captured
    /// as an image. It then leaves the session's `isOnScreen` and its timers as they are.
    public init(session: AppletSession, countsAsOnScreen: Bool = true) {
        self.session = session
        self.countsAsOnScreen = countsAsOnScreen
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let problem = session.problem {
                AppletProblemBanner(problem: problem, showsInterface: session.hasInterface)
                Rectangle().fill(theme.hair).frame(height: 0.5)
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .modifier(AppletDialogs(session: session))
            if !session.log.isEmpty {
                Rectangle().fill(theme.hair).frame(height: 0.5)
                log(session.log)
            }
        }
        .environment(\.appletTheme, theme)
        .task { await session.ensureLoaded() }
        // An applet off screen keeps its timers but does not tick, so a hidden panel does not poll.
        .onAppear { if countsAsOnScreen { session.viewAppeared() } }
        .onDisappear { if countsAsOnScreen { session.viewDisappeared() } }
        // Given another session, the view leaves the old one and appears for the new one.
        .id(ObjectIdentifier(session))
    }

    private var theme: AppletTheme {
        hostTheme ?? AppletTheme(isDark: colorScheme == .dark)
    }

    @ViewBuilder private var content: some View {
        if let tree = session.tree {
            AppletSurface(tree: tree, session: session)
                // A failed render leaves the last good interface up, visibly out of date.
                .opacity(session.problem?.kind == .render ? 0.5 : 1)
        } else if session.isStarting {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView(
                "The applet is not running",
                systemImage: "exclamationmark.triangle",
                description: Text("Its script failed. It runs again when the script is changed.")
            )
        }
    }

    private func log(_ lines: [AppletLogLine]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { isShowingLog.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: isShowingLog ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
                    Text("Log · \(lines.count) line\(lines.count == 1 ? "" : "s")").font(.system(size: 11, weight: .medium))
                    Spacer()
                }
                .foregroundStyle(theme.ink2).padding(.horizontal, 14).padding(.vertical, 7).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Applet log")
            if isShowingLog {
                ScrollView {
                    Text(lines.map(\.text).joined(separator: "\n"))
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.ink2)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14).padding(.bottom, 10).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
            }
        }
        .background(theme.field)
    }
}

private struct AppletProblemBanner: View {
    let problem: AppletProblem
    /// Whether an interface is on screen below. After a failed render it is the last one the
    /// script drew; a script that has never rendered has none.
    var showsInterface: Bool
    @Environment(\.appletTheme) private var theme

    private var title: String {
        switch problem.kind {
        case .load: "The script failed to load"
        case .render: showsInterface ? "render() failed; this is the last interface it drew" : "render() failed"
        case .handler: "A handler failed"
        case .stopped: "The script was stopped"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme.warn)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(theme.ink)
                Text(problem.message).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(theme.ink2)
                    .textSelection(.enabled).lineLimit(6)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.warnBg)
    }
}

/// The applet's interface, top-leading in whatever room it is given. It scrolls unless the
/// script's own root is a scroll view or fills the pane.
struct AppletSurface: View {
    let tree: AppletNode
    let session: AppletSession

    var body: some View {
        if tree.kind == .scroll {
            AppletNodeView(node: tree, session: session)
        } else if Self.fillsPane(tree) {
            AppletNodeView(node: tree, session: session, fills: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ScrollView(.vertical) {
                AppletNodeView(node: tree, session: session)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .modifier(AppletScrollReader(scope: nil, session: session))
        }
    }

    /// Tabs, a sidebar and split views keep their bars and dividers in place and scroll what they show. A stack
    /// with `scroll = false` stays put too, so a header above them stays in view.
    static func fillsPane(_ node: AppletNode) -> Bool {
        switch node.kind {
        case .tabs, .sidebar, .hsplit, .vsplit: true
        default: node.props["scroll"] == .bool(false)
        }
    }
}

/// One element of an applet, drawn with the SwiftUI control it names. Controls read and write
/// the session's values directly, so typing never waits on the script.
struct AppletNodeView: View {
    let node: AppletNode
    let session: AppletSession
    /// Whether the element is the applet's whole interface, with the pane's height to fill.
    var fills = false
    /// Whether the element is a grid cell or a split view's pane, which takes all the room it is given.
    var stretches = false
    @Environment(\.appletTheme) private var theme
    @Environment(\.controlSize) private var controlSize

    var body: some View {
        if !node.flag("hidden") {
            element.modifier(AppletChrome(node: node, stretches: stretches))
                .modifier(AppletContextMenu(items: node.contextMenu, session: session))
                .modifier(AppletInteraction(node: node, session: session))
        }
    }

    private var label: String { node.string("label") ?? "" }

    private var children: some View {
        ForEach(node.children) { AppletNodeView(node: $0, session: session) }
    }

    @ViewBuilder private var element: some View {
        switch node.kind {
        case .vstack:
            AppletStack(axis: .vertical, isLazy: node.flag("lazy"), alignment: alignment, spacing: spacing) { children }
        case .hstack:
            AppletStack(axis: .horizontal, isLazy: node.flag("lazy"), alignment: alignment, spacing: spacing) { children }
        case .zstack:
            ZStack(alignment: alignment) { children }
        case .scroll:
            ScrollView(node.string("axis") == "horizontal" ? .horizontal : .vertical) {
                if node.string("axis") == "horizontal" {
                    AppletStack(axis: .horizontal, isLazy: node.flag("lazy"), alignment: .top, spacing: spacing) { children }
                } else {
                    AppletStack(axis: .vertical, isLazy: node.flag("lazy"), alignment: .leading, spacing: spacing) { children }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            // Anchored to its end, it starts there and stays there as content arrives, while the person has not
            // scrolled away.
            .defaultScrollAnchor(scrollAnchor, for: .initialOffset)
            .defaultScrollAnchor(scrollAnchor, for: .sizeChanges)
            .modifier(AppletScrollReader(scope: node.id, session: session))
        case .hsplit:
            AppletSplitView(axis: .horizontal) { panes }
        case .vsplit:
            AppletSplitView(axis: .vertical) { panes }
        case .grid:
            // The runtime has already refused settings the grid cannot use.
            AppletGridLayout(
                columns: (try? AppletGrid.columns(of: node)) ?? .tracks([.share(1)]),
                justify: (try? AppletGrid.justify(of: node)) ?? .leading,
                spacing: spacing ?? 8
            ) {
                ForEach(node.children) { child in
                    AppletNodeView(node: child, session: session, stretches: true)
                        .layoutValue(key: AppletGridSpan.self, value: AppletGrid.span(of: child))
                }
            }
        case .flow:
            AppletFlowLayout(
                spacing: spacing ?? 8,
                lineSpacing: node.number("line_spacing").map { CGFloat($0) } ?? spacing ?? 8,
                justify: AppletJustify(rawValue: node.string("align") ?? "") ?? .leading
            ) { children }
        case .section:
            VStack(alignment: .leading, spacing: 8) {
                if let title = node.string("title") ?? node.string("label") {
                    Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.ink3).textCase(.uppercase)
                }
                // Offered more height than it needs, as in a grid row, the box takes it.
                VStack(alignment: .leading, spacing: spacing ?? 8) { children }
                    .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(theme.field))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.line, lineWidth: 0.5))
            }
        case .tabs, .sidebar:
            AppletTabsView(
                node: node,
                session: session,
                fills: fills || node.number("height") != nil || node.string("max_height") == "fill"
            )
        case .tab:
            VStack(alignment: .leading, spacing: spacing ?? 8) { children }
        case .disclosure:
            AppletDisclosureView(node: node, session: session)
        case .table:
            AppletTableView(node: node, session: session)
        case .column:
            // Drawn by the table that holds it.
            EmptyView()
        case .spacer:
            Spacer(minLength: node.number("min").map { CGFloat($0) })
        case .divider:
            Divider()
        case .text:
            AppletTextView(node: node)
        case .lines:
            AppletLinesView(node: node)
        case .canvas2d:
            if let drawing = node.drawing {
                AppletCanvas2DView(drawing: drawing)
                    .modifier(AppletCanvasHeight(node: node))
                    .accessibilityLabel(node.string("label") ?? "Drawing")
            }
        case .canvas:
            Group {
                if node.handlers.contains("frame") {
                    if let runtime = session.runtime {
                        LiveCanvasSurface(
                            session: session,
                            canvasID: node.id,
                            revision: session.frameRevision,
                            interactive: node.flag("interactive")
                        )
                        .id(ObjectIdentifier(runtime))
                        .id(node.id)
                        .overlay(alignment: .bottomTrailing) {
                            if node.flag("interactive") {
                                Text(InteractiveMetalView.hint)
                                    .font(.caption)
                                    .padding(5)
                                    .foregroundStyle(.white)
                                    .background(.black.opacity(0.7), in: .rect(cornerRadius: 4))
                                    .padding(6)
                                    .allowsHitTesting(false)
                            }
                        }
                    }
                } else if let image = node.canvasImage {
                    Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fit)
                } else {
                    AppletCanvasView(node: node)
                }
            }
                .modifier(AppletCanvasHeight(node: node))
        case .image:
            AppletSymbolView(node: node)
        case .progress:
            AppletProgressView(node: node)
        case .gauge:
            AppletGaugeView(node: node)
        case .shape:
            AppletShapeView(node: node)
        case .badge:
            let tint = theme.appletColor(node.string("color")) ?? theme.accent
            Text(label).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(tint)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Capsule().fill(tint.opacity(0.14)))
        case .button:
            button.modifier(AppletKeyboardShortcut(node: node))
        case .menu:
            AppletMenuView(node: node, session: session)
        case .popover:
            AppletPopoverView(node: node, session: session)
        case .textfield:
            AppletTextFieldView(node: node, session: session)
        case .texteditor:
            TextEditor(text: textBinding)
                .font(.system(size: 12.5))
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: node.number("min_height") ?? 80)
                .modifier(AppletFocus(node: node, session: session))
                .background(RoundedRectangle(cornerRadius: 6).fill(theme.field))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(theme.line, lineWidth: 0.5))
                .accessibilityLabel(label.isEmpty ? node.id : label)
        case .toggle:
            Toggle(label, isOn: Binding(
                get: { session.value(for: node).bool ?? false },
                set: { session.setValue(.bool($0), for: node) }
            ))
            .modifier(AppletToggleStyle(name: node.string("style")))
        case .picker:
            picker
        case .slider:
            slider
        case .stepper:
            Stepper(value: numberBinding, in: range, step: step ?? 1) {
                Text(label.isEmpty ? AppletValue.format(numberBinding.wrappedValue) : "\(label): \(AppletValue.format(numberBinding.wrappedValue))")
            }
        case .datepicker:
            AppletDatePickerView(node: node, session: session)
        case .colorpicker:
            AppletColorPickerView(node: node, session: session)
        case .controlgroup:
            AppletControlGroupView(node: node, session: session)
        case .form:
            AppletFormView(node: node, session: session)
        case .labeled:
            AppletLabeledView(node: node, session: session)
        case .groupbox:
            AppletGroupBoxView(node: node, session: session)
        case .chart:
            AppletChartView(node: node, session: session)
        case .bar, .line, .area, .point, .rule, .sector, .rectangle, .surface:
            // Marks are drawn by the chart that holds them; the script cannot place one elsewhere.
            EmptyView()
        }
    }

    // MARK: - Elements with variants

    @ViewBuilder private var button: some View {
        let action = { session.tap(node) }
        let content = AppletButtonLabel(title: label, symbol: node.string("symbol"))
        switch node.string("style") {
        case "prominent": Button(action: action) { content }.buttonStyle(.borderedProminent).tint(theme.accent)
        case "plain": Button(action: action) { content }.buttonStyle(.plain)
        case "destructive": Button(role: .destructive, action: action) { content }.buttonStyle(.bordered).tint(theme.bad)
        default: Button(action: action) { content }.buttonStyle(.bordered)
        }
    }

    @ViewBuilder private var picker: some View {
        let selection = Binding(get: { session.value(for: node) }, set: { session.setValue($0, for: node) })
        let choices = Picker(label, selection: selection) {
            ForEach(node.options, id: \.self) { Text($0.label).tag($0.value) }
        }
        switch node.string("style") {
        case "segmented": choices.pickerStyle(.segmented).labelsHidden()
        #if os(macOS)
        case "radio": choices.pickerStyle(.radioGroup)
        #else
        case "radio": choices.pickerStyle(.inline)
        #endif
        case "inline": choices.pickerStyle(.inline)
        default: choices.pickerStyle(.menu)
        }
    }

    @ViewBuilder private var slider: some View {
        #if os(macOS)
        track
        #else
        // iOS reads a slider's label out but does not draw it.
        if label.isEmpty { track } else { LabeledContent { track } label: { Text(label).accessibilityHidden(true) } }
        #endif
    }

    @ViewBuilder private var track: some View {
        if let step, step > 0 {
            Slider(value: numberBinding, in: range, step: step) { Text(label) }
        } else {
            Slider(value: numberBinding, in: range) { Text(label) }
        }
    }

    // MARK: - Values and layout settings

    private var textBinding: Binding<String> {
        Binding(get: { session.value(for: node).string ?? "" }, set: { session.setValue(.string($0), for: node) })
    }

    private var numberBinding: Binding<Double> {
        Binding(
            get: { min(max(session.value(for: node).number ?? range.lowerBound, range.lowerBound), range.upperBound) },
            set: { session.setValue(.number($0), for: node) }
        )
    }

    /// A slider needs a real span; a stepper with no bounds counts freely.
    private var range: ClosedRange<Double> {
        let unbounded = node.kind == .stepper
        let low = node.number("min") ?? (unbounded ? -1_000_000_000 : 0)
        let high = node.number("max") ?? (unbounded ? 1_000_000_000 : 1)
        return high > low ? low...high : low...(low + 1)
    }

    private var step: Double? { node.number("step").flatMap { $0 > 0 ? $0 : nil } }

    /// A split view's panes, each as big as the divider leaves it, filling it as the root would.
    private var panes: some View {
        ForEach(node.children) { AppletNodeView(node: $0, session: session, fills: true, stretches: true) }
    }

    private var scrollAnchor: UnitPoint? {
        switch node.string("anchor") {
        case "bottom": .bottom
        case "trailing": .trailing
        default: nil
        }
    }

    private var spacing: CGFloat? { node.number("spacing").map { CGFloat($0) } }

    private var alignment: Alignment {
        switch node.string("align") {
        case "leading": node.kind == .hstack ? .center : .leading
        case "trailing": node.kind == .hstack ? .center : .trailing
        case "top": node.kind == .vstack ? .center : .top
        case "bottom": node.kind == .vstack ? .center : .bottom
        case "center": .center
        default: node.kind == .vstack ? .leading : .center
        }
    }
}

struct AppletButtonLabel: View {
    let title: String
    let symbol: String?

    var body: some View {
        if let symbol, !title.isEmpty {
            Label(title, systemImage: symbol)
        } else if let symbol {
            Image(systemName: symbol)
        } else {
            Text(title)
        }
    }
}

/// `selectable` on text: the person can select and copy it.
struct AppletSelectable: ViewModifier {
    let enabled: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.textSelection(.enabled) } else { content }
    }
}

/// The settings every element takes: size, padding, colours, border, opacity, whether it is
/// enabled, and its tooltip. Padding is inside the background and the border, as in a card.
private struct AppletChrome: ViewModifier {
    let node: AppletNode
    /// A grid cell is as wide as its columns and as tall as its row unless the script limits it.
    var stretches = false
    @Environment(\.appletTheme) private var theme

    func body(content: Content) -> some View {
        content
            .modifier(AppletTint(color: color("color")))
            .padding(insets)
            .frame(width: length("width"), height: length("height"), alignment: alignment)
            .frame(minWidth: length("min_width"), idealWidth: length("ideal_width"), maxWidth: limit("max_width"),
                   minHeight: length("min_height"), idealHeight: length("ideal_height"), maxHeight: limit("max_height"),
                   alignment: alignment)
            .modifier(AppletClip(radius: length("corner_radius") ?? 0))
            .background { surface }
            .overlay { border }
            .opacity(min(max(node.number("opacity") ?? 1, 0), 1))
            .disabled(node.flag("disabled"))
            .modifier(AppletControlSize(name: node.string("control_size")))
            .modifier(AppletHelp(text: node.string("help")))
            .accessibilityIdentifier("applet-" + node.id)
    }

    @ViewBuilder private var surface: some View {
        if let fill = AppletFill.background(of: node, theme: theme) {
            let shape = RoundedRectangle(cornerRadius: length("corner_radius") ?? 0).fill(fill.style)
            // The shadow is the surface's own, so the text on it casts none.
            if let depth = length("shadow").map({ min($0, 40) }), depth > 0 {
                shape.shadow(color: .black.opacity(theme.isDark ? 0.45 : 0.16), radius: depth, y: depth / 3)
            } else {
                shape
            }
        }
    }

    @ViewBuilder private var border: some View {
        if let stroke = color("border") {
            RoundedRectangle(cornerRadius: length("corner_radius") ?? 0)
                .strokeBorder(stroke, lineWidth: min(max(length("border_width") ?? 1, 0.5), 20))
        }
    }

    /// Each side takes its own setting, then its axis's, then `padding`.
    private var insets: EdgeInsets {
        func side(_ name: String, _ axis: String) -> CGFloat {
            length("padding_" + name) ?? length("padding_" + axis) ?? length("padding") ?? 0
        }
        return EdgeInsets(top: side("top", "y"), leading: side("leading", "x"), bottom: side("bottom", "y"), trailing: side("trailing", "x"))
    }

    private func length(_ key: String) -> CGFloat? {
        node.number(key).flatMap { $0.isFinite ? CGFloat(max(0, $0)) : nil }
    }

    private func limit(_ key: String) -> CGFloat? {
        if node.string(key) == "fill" { return .infinity }
        return length(key) ?? (stretches ? .infinity : nil)
    }

    /// Where the element sits when it has more room than it needs: at the leading edge, and
    /// at the top for a container or the middle for anything else, unless `align` says.
    private var alignment: Alignment {
        let middle = node.kind.isContainer ? VerticalAlignment.top : .center
        return switch node.string("align") {
        case "center": .center
        case "trailing": Alignment(horizontal: .trailing, vertical: middle)
        case "top": .topLeading
        case "bottom": .bottomLeading
        default: Alignment(horizontal: .leading, vertical: middle)
        }
    }

    private func color(_ key: String) -> Color? {
        theme.appletColor(node.string(key))
    }
}

/// Rounded corners cut what is inside them too, so a child's own background cannot poke out.
private struct AppletClip: ViewModifier {
    let radius: CGFloat

    @ViewBuilder func body(content: Content) -> some View {
        if radius > 0 { content.clipShape(RoundedRectangle(cornerRadius: radius)) } else { content }
    }
}

/// The element's colour, for its text and symbols and for the controls that draw with a tint, such as a progress bar.
private struct AppletTint: ViewModifier {
    let color: Color?

    @ViewBuilder func body(content: Content) -> some View {
        if let color { content.foregroundStyle(color).tint(color) } else { content }
    }
}

/// `control_size` on an element, which the controls inside it take too.
private struct AppletControlSize: ViewModifier {
    let name: String?

    @ViewBuilder func body(content: Content) -> some View {
        switch name {
        case "mini": content.controlSize(.mini)
        case "small": content.controlSize(.small)
        case "regular": content.controlSize(.regular)
        case "large": content.controlSize(.large)
        default: content
        }
    }
}

private struct AppletHelp: ViewModifier {
    let text: String?

    @ViewBuilder func body(content: Content) -> some View {
        if let text { content.help(text) } else { content }
    }
}
