import Foundation
import LuaMetal
import LuaSandbox
import Metal
import Testing

extension LiveCanvasTests {
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func commandSubmissionPreservesOffscreenAndLivePassOrdering() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let script = root.appending(path: "Packages/lua-metal/Tests/CommandSubmission.lua")
        let lua = try LuaState()
        try lua.installModule("metal", open: luaopen_metal)
        try lua.run(String(contentsOf: script, encoding: .utf8), name: "command submission and synchronization")
        try lua.call("commandSubmissionOffscreen")

        let drawable = try target(width: 4, height: 2)
        let pixel: [UInt8] = [0, 0, 255, 255]
        let expected = Array(repeating: pixel, count: 8).flatMap { $0 }
        try lua.withNativeState { state in
            for _ in 0..<2 {
                let frame = try encodeFrame(state, to: drawable) { try lua.call("commandSubmissionFrame") }
                frame.commit()
                frame.waitUntilCompleted()
                defer { lm_release_frame(state, frame) }
                try #require(frame.status == .completed)
                #expect(try pixels(drawable, width: 4, height: 2) == expected)
            }
        }
    }
}
