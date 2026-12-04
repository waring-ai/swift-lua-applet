import LuaMetal
import LuaSandbox
import Metal
import Testing
@testable import Applets

extension LiveCanvasTests {
    @Test(.enabled(if: MTLCreateSystemDefaultDevice()?.supportsRaytracing == true))
    func mirrorUsesNearestTriangleBehindCamera() throws {
        let lua = try LuaState()
        try lua.installModule("metal", open: luaopen_metal)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fixture = root.appending(path: "Packages/lua-metal/Tests/MirrorGallery.lua")
        let applet = try exampleSource(name: "MirrorGallery")
        try lua.run(applet + "\n" + String(contentsOf: fixture, encoding: .utf8), name: "mirror probe")
        try lua.call("checkTriangleInputs")
        let drawable = try target(width: 1, height: 1)

        func reflection(scene: Int) throws -> [UInt8] {
            try lua.withNativeState { state in
                let command = try encodeFrame(state, to: drawable) {
                    try lua.call("drawMirrorProbe", [.number(Double(scene)), .bool(true)])
                }
                command.commit()
                command.waitUntilCompleted()
                defer { lm_release_frame(state, command) }
                try #require(command.status == .completed)
            }
            let live = try pixels(drawable, width: 1, height: 1)
            let offscreen = try lua.call("mirrorProbeBytes", [.number(Double(scene))])
            #expect(offscreen == live.map { .integer(Int64($0)) })
            return live
        }

        let near = try reflection(scene: 1)
        #expect(try near == reflection(scene: 2))
        #expect(near[2] > near[1] && near[1] > near[0])
        let far = try reflection(scene: 3)
        #expect(Int(far[1]) > 2 * Int(far[2]) && Int(far[0]) > 2 * Int(far[2]))
        let wall = try reflection(scene: 4)
        #expect(wall[1] > wall[2] && Int(wall[1]) < 2 * Int(wall[2]))
        #expect([near, far, wall].allSatisfy { $0[3] == 255 })
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice()?.supportsRaytracing == true))
    func mirrorGalleryMovesWithCamera() async throws {
        let session = try await loadExample(name: "MirrorGallery")
        defer { session.stop() }
        let drawable = try target(width: 192, height: 128)
        func frame(at elapsed: Double) async throws -> [UInt8] {
            let error = await session.drawFrame(
                LiveCanvasFrame(target: drawable),
                id: "mirror",
                revision: session.frameRevision,
                elapsed: elapsed
            )
            try #require(error == nil, "\(error ?? "")")
            return try pixels(drawable, width: 192, height: 128)
        }
        let first = try await frame(at: 0)
        let second = try await frame(at: 2)
        // Inspect only the mirror interior so parallax in the gallery walls cannot pass this check.
        let interior = (45..<80).flatMap { y in (70..<120).map { x in (y * 192 + x) * 4 + 2 } }
        #expect(interior.filter { abs(Int(first[$0]) - Int(second[$0])) > 20 }.count > 100)
    }
}
