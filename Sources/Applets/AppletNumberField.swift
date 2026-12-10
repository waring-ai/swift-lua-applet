import SwiftUI

/// A text field that holds a number. What the person types reaches the script as they type whenever it reads as a
/// number in range; when they press Return or leave the field, text that is no number goes back to the last
/// number and one out of range moves to the nearest end.
struct AppletNumberField: View {
    let node: AppletNode
    let session: AppletSession
    let prompt: Text?
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(node.string("label") ?? "", text: $text, prompt: prompt)
            .focused($isFocused)
            .modifier(AppletFocusTrigger(node: node, session: session, isFocused: $isFocused))
            .onAppear { text = shown }
            // Set by the script or by a clear button. While the person types, their text stays as it is unless it
            // now reads as another number, or none, so finishing does not write the old number back.
            .onChange(of: session.value(for: node)) {
                if !isFocused || AppletNumberEntry.number(from: text) != session.value(for: node).number {
                    text = shown
                }
            }
            .onChange(of: text) { take(text) }
            .onChange(of: isFocused) {
                if !isFocused { finish() }
            }
            .onSubmit {
                finish()
                session.submit(node)
            }
    }

    private var shown: String {
        session.value(for: node).number.map(AppletValue.format) ?? ""
    }

    /// Keeps a number in range as it is typed, and an emptied field as nothing.
    private func take(_ typed: String) {
        if typed.trimmingCharacters(in: .whitespaces).isEmpty {
            session.setValue(.null, for: node)
        } else if let number = AppletNumberEntry.number(from: typed),
                  AppletNumberEntry.clamped(number, for: node) == number {
            session.setValue(.number(number), for: node)
        }
    }

    private func finish() {
        if let number = AppletNumberEntry.number(from: text) {
            session.setValue(.number(AppletNumberEntry.clamped(number, for: node)), for: node)
        } else if text.trimmingCharacters(in: .whitespaces).isEmpty {
            session.setValue(.null, for: node)
        }
        text = shown
    }
}
