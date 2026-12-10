import Foundation

/// A message a handler raised with `ui.alert`, shown over the applet until the person dismisses it.
nonisolated struct AppletAlert: Hashable, Sendable {
    static let maxTitleLength = 200
    static let maxMessageLength = 2_000

    var title: String
    var message: String?

    init(title: String, message: String? = nil) {
        self.title = String(title.prefix(Self.maxTitleLength))
        self.message = message.map { String($0.prefix(Self.maxMessageLength)) }
    }
}
