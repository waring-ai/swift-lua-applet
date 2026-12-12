import Applets
import Foundation

struct GalleryExample: Identifiable {
    let url: URL
    let group: String

    var id: URL { url }

    var title: String {
        url.deletingPathExtension().lastPathComponent.replacingOccurrences(
            of: "([a-z])([A-Z])",
            with: "$1 $2",
            options: .regularExpression
        )
    }

    static let all: [GalleryExample] = [
        ("Applets", "Lua Applets"), ("Examples", "Metal"), ("Metal", "Metal")
    ].flatMap { directory, group in
        let urls = Bundle.module.urls(forResourcesWithExtension: "lua", subdirectory: directory) ?? []
        return urls.map { GalleryExample(url: $0, group: group) }
    }
    .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

    func makeSession(dataRoot: URL) throws -> AppletSession {
        let directory = dataRoot.appending(path: group).appending(path: url.deletingPathExtension().lastPathComponent)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return AppletSession(script: url, files: directory) { lua, _ in
            lua.register("title", in: "catalog") { _ in [.string("Observations")] }
        }
    }
}
