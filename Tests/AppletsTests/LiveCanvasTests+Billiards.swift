import LuaMetal
import LuaSandbox
import Metal
import Testing
@testable import Applets

extension LiveCanvasTests {
    @Test(.enabled(if: MTLCreateSystemDefaultDevice()?.supportsRaytracing == true))
    func proceduralBilliardsMatchesOffscreenAtBothPoses() async throws {
        let session = try await loadExample(name: "Billiards")
        defer { session.stop() }

        let reference = try LuaState()
        try reference.installModule("metal", open: luaopen_metal)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fixtureURL = root.appending(path: "Packages/lua-metal/Tests/Billiards.lua")
        let fixture = try String(contentsOf: fixtureURL, encoding: .utf8)
        try reference.run(exampleSource(name: "Billiards") + "\n" + fixture, name: "billiards")

        let size = 65
        let drawable = try target(width: size, height: size)
        for elapsed in [0.0, .pi] {
            let error = await session.drawFrame(
                LiveCanvasFrame(target: drawable),
                id: "billiards",
                revision: session.frameRevision,
                elapsed: elapsed
            )
            try #require(error == nil, "\(error ?? "")")
            let live = try pixels(drawable, width: size, height: size)
            let expected = try reference.call("billiardsHex", [.number(elapsed)])
            #expect(expected == [.string(live.map { String(format: "%02x", $0) }.joined())])

            let left = 4 * (32 * size + 16)
            let right = 4 * (32 * size + 48)
            let (ball, felt) = elapsed == 0 ? (left, right) : (right, left)
            #expect(live[ball + 2] > live[ball + 1])
            #expect(Int(live[felt + 1]) > 2 * Int(live[felt + 2]))
        }
    }
}
