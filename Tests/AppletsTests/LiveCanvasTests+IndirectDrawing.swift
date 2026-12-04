import LuaMetal
import LuaSandbox
import Metal
import Testing
@testable import Applets

extension LiveCanvasTests {
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func indirectVisibilityMatchesDirectDrawsAndSurvivesDiscard() throws {
        let lua = try LuaState()
        try lua.installModule("metal", open: luaopen_metal)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fixture = root.appending(path: "Packages/lua-metal/Tests/IndirectDrawing.lua")
        try lua.run(String(contentsOf: fixture, encoding: .utf8), name: "indirect drawing")
        try lua.call("validateBounds")
        let drawable = try target(width: 16, height: 8)

        func frame(direct: Bool = false, populated: Bool = false, mode: Int? = nil) throws -> [UInt8] {
            try lua.withNativeState { state in
                let command = try encodeFrame(state, to: drawable) {
                    if let mode {
                        try lua.call("classify", [.number(Double(mode))])
                    }
                    try lua.call("drawFixture", [.bool(direct), .bool(populated), .bool(true)])
                }
                command.commit()
                command.waitUntilCompleted()
                defer { lm_release_frame(state, command) }
                try #require(command.status == .completed)
            }
            return try pixels(drawable, width: 16, height: 8)
        }

        let empty = try frame(direct: true)
        let visible = try frame(direct: true, populated: true)
        #expect(empty != visible)
        #expect(visible[(4 * 16 + 4) * 4] == 255)
        #expect(visible[(4 * 16 + 12) * 4] == 255)
        #expect(try frame() == empty)
        #expect(try frame(mode: 1) == visible)
        #expect(try frame(mode: 0) == empty)
        #expect(try frame(mode: 2) == visible)

        try lua.withNativeState { state in
            let discarded = try #require(lm_begin_frame(state, drawable))
            defer { lm_release_frame(state, discarded) }
            try lua.call("classify", [.number(0)])
            #expect(!lm_end_frame(state))
        }
        #expect(try frame() == visible)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func asteroidFieldMovesWithTheCamera() async throws {
        let session = try await loadExample(name: "AsteroidField")
        defer { session.stop() }
        let drawable = try target(width: 160, height: 96)
        func draw(at elapsed: Double) async throws -> [UInt8] {
            let error = await session.drawFrame(
                LiveCanvasFrame(target: drawable),
                id: "asteroids",
                revision: session.frameRevision,
                elapsed: elapsed
            )
            try #require(error == nil, "\(error ?? "")")
            return try pixels(drawable, width: 160, height: 96)
        }

        let first = try await draw(at: 0)
        let second = try await draw(at: 2)
        let reds = stride(from: 2, to: first.count, by: 4)
        #expect(reds.filter { first[$0] > 30 }.count > 100)
        #expect(reds.filter { first[$0] != second[$0] }.count > 100)
    }
}
