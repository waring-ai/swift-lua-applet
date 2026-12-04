import SwiftUI

struct GalleryView: View {
    private let examples = GalleryExample.all
    @State private var selection = GalleryExample.all.first { $0.title == "Sales Chart" }?.id

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(["Lua Applets", "Metal"], id: \.self) { group in
                    Section(group) {
                        ForEach(examples.filter { $0.group == group }) { example in
                            Text(example.title).tag(example.id)
                        }
                    }
                }
            }
            .navigationTitle("Examples")
            .navigationSplitViewColumnWidth(min: 170, ideal: 215)
        } detail: {
            if let example = examples.first(where: { $0.id == selection }) {
                GalleryDetail(example: example)
                    .id(example.id)
                    .navigationTitle(example.title)
            } else {
                ContentUnavailableView("Select an example", systemImage: "sidebar.left")
            }
        }
        .frame(minWidth: 700, minHeight: 420)
    }
}
