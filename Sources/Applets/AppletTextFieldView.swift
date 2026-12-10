import SwiftUI

/// `ui.textfield`: a line of text, hidden as it is typed with `secure = true`, or a number with
/// `format = "number"`, in a rounded border, plain, or drawn as a search field with `style`.
struct AppletTextFieldView: View {
    let node: AppletNode
    let session: AppletSession

    var body: some View {
        switch node.string("style") {
        case "plain":
            field.textFieldStyle(.plain)
        case "search":
            AppletSearchFieldFrame(isEmpty: isEmpty, clear: clear) {
                field.textFieldStyle(.plain)
            }
        default:
            field.textFieldStyle(.roundedBorder)
        }
    }

    private var label: String { node.string("label") ?? "" }

    private var prompt: Text? { node.string("placeholder").map { Text($0) } }

    @ViewBuilder private var field: some View {
        Group {
            if node.string("format") == "number" {
                AppletNumberField(node: node, session: session, prompt: prompt)
            } else if node.flag("secure") {
                SecureField(label, text: text, prompt: prompt)
                    .onSubmit { session.submit(node) }
                    .modifier(AppletFocus(node: node, session: session))
            } else {
                TextField(label, text: text, prompt: prompt)
                    .onSubmit { session.submit(node) }
                    .modifier(AppletFocus(node: node, session: session))
            }
        }
        .labelsHidden()
        .accessibilityLabel(label.isEmpty ? node.string("placeholder") ?? node.id : label)
    }

    private var text: Binding<String> {
        Binding(get: { session.value(for: node).string ?? "" }, set: { session.setValue(.string($0), for: node) })
    }

    private var isEmpty: Bool {
        switch session.value(for: node) {
        case .null: true
        case .string(let text): text.isEmpty
        default: false
        }
    }

    private func clear() {
        session.setValue(node.string("format") == "number" ? .null : .string(""), for: node)
    }
}

/// A search field's look around a plain field: a magnifying glass before it and, while it holds something, a
/// button after it that empties it.
private struct AppletSearchFieldFrame<Field: View>: View {
    let isEmpty: Bool
    let clear: () -> Void
    @ViewBuilder let field: Field
    @Environment(\.appletTheme) private var theme

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(theme.ink3)
                .accessibilityHidden(true)
            field
            if !isEmpty {
                Button(action: clear) {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.ink3)
                .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 7).fill(theme.field))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(theme.line, lineWidth: 0.5))
    }
}
