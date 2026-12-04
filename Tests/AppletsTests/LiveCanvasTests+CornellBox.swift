import LuaMetal
import LuaSandbox
import Metal
import Testing
@testable import Applets

extension LiveCanvasTests {
    private func cornellReference() throws -> LuaState {
        let lua = try LuaState()
        try lua.installModule("metal", open: luaopen_metal)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appending(path: "Packages/lua-metal/Tests/CornellBox.lua")
        let fixture = try String(contentsOf: url, encoding: .utf8)
        try lua.run(exampleSource(name: "CornellBox") + "\n" + fixture, name: "Cornell box")
        return lua
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice()?.supportsRaytracing == true))
    func cornellCanvasConvergesAndControlsRestartSampling() async throws {
        let session = try await loadExample(name: "CornellBox")
        defer { session.stop() }
        let reference = try cornellReference()
        let size = 48
        let drawable = try target(width: size, height: size)

        func frame() async throws {
            let error = await session.drawFrame(
                LiveCanvasFrame(target: drawable),
                id: "cornell-box",
                revision: session.frameRevision,
                elapsed: 0
            )
            try #require(error == nil, "\(error ?? "")")
        }

        for _ in 1...64 { try await frame() }
        let converged = try pixels(drawable, width: size, height: size)
        let expected = try reference.call("cornellHex", [.integer(48), .integer(4), .integer(64)])
        #expect(expected == [.string(converged.map { String(format: "%02x", $0) }.joined())])
        if let file = ProcessInfo.processInfo.environment["LUA_METAL_CORNELL_REFERENCE"] {
            let stock = try Data(contentsOf: URL(fileURLWithPath: file))
            #expect(Data(converged) == stock)
        }

        // Compare each control's first frame to sample one in an independent Lua state.
        for (button, settings) in [("camera", 5), ("light", 7), ("bounce", 3)] {
            await session.send(AppletEvent(elementID: button, name: "tap"))
            try await frame()
            let output = try pixels(drawable, width: size, height: size)
            let fresh = try cornellReference()
            let first = try fresh.call("cornellHex", [.integer(48), .integer(Int64(settings)), .integer(1)])
            #expect(first == [.string(output.map { String(format: "%02x", $0) }.joined())])
        }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice()?.supportsRaytracing == true))
    func discardedCornellFramesPreserveHistoryAndSampleNumber() throws {
        let lua = try cornellReference()
        let expected = try cornellReference().call("cornellHex", [.integer(48), .integer(4), .integer(2)])
        let target = try target(width: 48, height: 48)
        let gate = try #require(target.device.makeSharedEvent())
        try lua.withNativeState { state in
            let first = try encodeFrame(state, to: target, waitingFor: gate) {
                try lua.call("cornellFrame", [.integer(48), .integer(4)])
            }
            first.commit()
            defer {
                gate.signaledValue = 1
                first.waitUntilCompleted()
                lm_release_frame(state, first)
            }
            // Drop both an ordinary sample and a resized frame with a different camera.
            for (size, settings) in [(48, 4), (32, 5)] {
                let dropped = try encodeFrame(state, to: target) {
                    try lua.call("cornellFrame", [.integer(Int64(size)), .integer(Int64(settings))])
                }
                lm_release_frame(state, dropped)
            }
        }
        let actual = try lua.call("cornellHex", [.integer(48), .integer(4), .integer(1)])
        #expect(actual == expected)
    }
}
