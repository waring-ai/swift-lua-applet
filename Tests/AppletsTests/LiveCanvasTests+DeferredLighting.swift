import LuaMetal
import LuaSandbox
import Metal
import Testing
@testable import Applets

extension LiveCanvasTests {
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func deferredGeometrySurvivesRelightingAndDiscard() throws {
        let lua = try LuaState()
        try lua.installModule("metal", open: luaopen_metal)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fixture = root.appending(path: "Packages/lua-metal/Tests/DeferredLighting.lua")
        try lua.run(String(contentsOf: fixture, encoding: .utf8), name: "deferred lighting")
        try lua.call("validateTargets")
        let drawable = try target(width: 17, height: 11)

        func frame(reverse: Bool?, lampOnLeft: Bool) throws -> [UInt8] {
            try lua.withNativeState { state in
                let command = try encodeFrame(state, to: drawable) {
                    if let reverse {
                        try lua.call("recordGeometry", [.bool(reverse)])
                    }
                    try lua.call("lightGeometry", [.bool(lampOnLeft), .bool(true)])
                }
                command.commit()
                command.waitUntilCompleted()
                defer { lm_release_frame(state, command) }
                try #require(command.status == .completed)
            }
            try lua.call("checkGeometry")
            return try pixels(drawable, width: 17, height: 11)
        }

        let left = try frame(reverse: false, lampOnLeft: true)
        let reordered = try frame(reverse: true, lampOnLeft: true)
        #expect(left == reordered)
        let right = try frame(reverse: nil, lampOnLeft: false)
        let west = (5 * 17 + 4) * 4 + 2
        let east = (5 * 17 + 12) * 4 + 2
        #expect(left[west] == 255 && left[east] == 26)
        #expect(right[west] == 26 && right[east] == 255)

        try lua.withNativeState { state in
            let discarded = try #require(lm_begin_frame(state, drawable))
            defer { lm_release_frame(state, discarded) }
            try lua.call("clearGeometry")
            try lua.call("clearTemporaryTargets")
            #expect(!lm_end_frame(state))
            try lua.call("checkTargetPins", [.bool(true)])
        }
        try lua.call("checkTargetPins", [.bool(false)])
        try lua.call("checkGeometry")
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func deferredColumnAppletExchangesWarmAndCoolLights() async throws {
        let session = try await loadExample(name: "DeferredLighting")
        defer { session.stop() }
        let size = 160
        let drawable = try target(width: size, height: size)
        func draw(at elapsed: Double) async throws -> [UInt8] {
            let error = await session.drawFrame(
                LiveCanvasFrame(target: drawable),
                id: "deferred",
                revision: session.frameRevision,
                elapsed: elapsed
            )
            try #require(error == nil, "\(error ?? "")")
            return try pixels(drawable, width: size, height: size)
        }

        let first = try await draw(at: 0)
        let second = try await draw(at: .pi / 0.6)
        // The camera projects the two world-space light positions onto opposite sides of the scene.
        let east = (85 * size + 105) * 4
        let west = (67 * size + 54) * 4
        #expect(first[east + 2] > second[east + 2])
        #expect(first[west] > second[west])
        #expect(first[east] < second[east])
        #expect(first[west + 2] < second[west + 2])
    }
}
