import Applets
import SwiftUI

struct GalleryDetail: View {
    let example: GalleryExample
    @State private var showsSource = false
    @State private var source = ""
    @State private var session: AppletSession?
    @State private var error: String?

    var body: some View {
        Group {
            if let error {
                ContentUnavailableView("Couldn’t open example", systemImage: "exclamationmark.triangle",
                                       description: Text(error))
            } else if showsSource {
                ScrollView([.vertical, .horizontal]) {
                    Text(verbatim: source)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .padding()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if let session {
                AppletView(session: session)
            } else {
                ProgressView()
            }
        }
        .toolbar {
            Picker("Display", selection: $showsSource) {
                Text("Live").tag(false)
                Text("Source").tag(true)
            }
            .pickerStyle(.segmented)
        }
        .task {
            do {
                source = try String(contentsOf: example.url, encoding: .utf8)
                session = try example.makeSession(dataRoot: URL.applicationSupportDirectory.appending(path: "AppletGallery"))
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
