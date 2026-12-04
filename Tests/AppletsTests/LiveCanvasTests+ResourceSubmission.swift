import LuaMetal
import LuaSandbox
import Metal
import Testing

extension LiveCanvasTests {
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func heapAndArgumentBufferResourcesReachTheLiveCanvas() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fixture = root.appending(path: "Packages/lua-metal/Tests/ResourceSubmission.lua")
        let lua = try LuaState()
        try lua.installModule("metal", open: luaopen_metal)
        try lua.run(String(contentsOf: fixture, encoding: .utf8), name: "resource submission")

        let drawable = try target(width: 4, height: 2)
        try lua.withNativeState { state in
            let command = try encodeFrame(state, to: drawable) { try lua.call("resourceFrame") }
            defer { lm_release_frame(state, command) }
            command.commit()
            command.waitUntilCompleted()
            try #require(command.status == .completed)
        }

        let red: [UInt8] = [0, 0, 255, 255]
        #expect(try pixels(drawable, width: 4, height: 2) == Array(repeating: red, count: 8).flatMap { $0 })
    }
}
