import Foundation
import LuaMetal
import LuaSandbox
import Metal
import Testing

extension LiveCanvasTests {
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func fullImageComputeClampsBothAxesAndAccountsForWholeCommands() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fixture = root.appending(path: "Packages/lua-metal/Tests/FullImageCompute.lua")
        let lua = try LuaState()
        try lua.installModule("metal", open: luaopen_metal)
        try lua.run(String(contentsOf: fixture, encoding: .utf8), name: "full-image compute dispatch")
        try lua.call("fullImageOffscreen")

        let drawable = try target(width: 17, height: 11)
        for _ in 0..<2 {
            try lua.withNativeState { state in
                let command = try encodeFrame(state, to: drawable) { try lua.call("fullImageFrame") }
                defer { lm_release_frame(state, command) }
                command.commit()
                command.waitUntilCompleted()
                try #require(command.status == .completed)
            }
            let image = try pixels(drawable, width: 17, height: 11)
            #expect(image == Array(repeating: [UInt8(0), 0, 255, 255], count: 17 * 11).flatMap { $0 })
        }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func indirectComputeUsesGPUCountsInOffscreenAndLiveFrames() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fixture = root.appending(path: "Packages/lua-metal/Tests/IndirectCompute.lua")
        let lua = try LuaState()
        try lua.installModule("metal", open: luaopen_metal)
        try lua.run(String(contentsOf: fixture, encoding: .utf8), name: "indirect compute dispatch")
        try lua.call("indirectComputeOffscreen")

        let width = 24
        let drawable = try target(width: width, height: 1)
        let red: [UInt8] = [0, 0, 255, 255]
        let black: [UInt8] = [0, 0, 0, 255]
        for (activeMask, activeThreads) in [(0, 0), (0x15, 12), (0x1f, 12), (0x12, 8), (0, 0)] {
            try lua.withNativeState { state in
                let frame = try encodeFrame(state, to: drawable) {
                    try lua.call("indirectComputeFrame", [.number(Double(activeMask))])
                }
                defer { lm_release_frame(state, frame) }
                frame.commit()
                frame.waitUntilCompleted()
                try #require(frame.status == .completed)
            }
            let expected = (0..<width).flatMap { $0 < activeThreads ? red : black }
            #expect(try pixels(drawable, width: width, height: 1) == expected)
        }
    }
}
