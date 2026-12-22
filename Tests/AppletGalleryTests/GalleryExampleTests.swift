import Foundation
import Metal
import Testing
@testable import AppletGallery

@Test func bundledExamplesLoad() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }

    let examples = GalleryExample.all
    #expect(examples.contains { $0.title == "Sales Chart" })
    #expect(examples.contains { $0.title == "Harbour Light" })
    let checkout = URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let originals = try FileManager.default.contentsOfDirectory(
        atPath: checkout.appending(path: "Packages/lua-metal/Examples").path
    ).filter { $0.hasSuffix(".lua") }
    let bundled = examples.filter { $0.url.deletingLastPathComponent().lastPathComponent == "Examples" }
    #expect(Set(bundled.map { $0.url.lastPathComponent }) == Set(originals))

    for example in examples {
        if example.group == "Metal" && MTLCreateSystemDefaultDevice() == nil { continue }
        let session = try example.makeSession(dataRoot: root)
        await session.ensureLoaded()
        #expect(session.hasInterface, "\(example.title): \(session.problem?.message ?? "Missing interface")")
        #expect(session.problem == nil, "\(example.title): \(session.problem?.message ?? "")")
    }
}
