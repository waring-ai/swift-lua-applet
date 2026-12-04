import LuaMetal
import LuaSandbox
import Metal
import Testing
@testable import Applets

extension LiveCanvasTests {
    private func kineticMirrorState() throws -> LuaState {
        let lua = try LuaState()
        try lua.installModule("metal", open: luaopen_metal)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fixture = root.appending(path: "Packages/lua-metal/Tests/KineticMirror.lua")
        let applet = try exampleSource(name: "KineticMirror")
        try lua.run(applet + "\n" + String(contentsOf: fixture, encoding: .utf8), name: "kinetic mirror")
        return lua
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice()?.supportsRaytracing == true))
    func movingRingsMatchOffscreenAtBothPoses() async throws {
        let session = try await loadExample(name: "KineticMirror")
        defer { session.stop() }
        let reference = try kineticMirrorState()
        let size = 65
        let drawable = try target(width: size, height: size)
        let center = 4 * (size * (size / 2) + size / 2)

        for elapsed in [0.0, .pi / 2] {
            let error = await session.drawFrame(
                LiveCanvasFrame(target: drawable),
                id: "kinetic-mirror",
                revision: session.frameRevision,
                elapsed: elapsed
            )
            try #require(error == nil, "\(error ?? "")")
            let live = try pixels(drawable, width: size, height: size)
            let expected = try reference.call("kineticHex", [.number(elapsed), .integer(Int64(size))])
            #expect(expected == [.string(live.map { String(format: "%02x", $0) }.joined())])
            let green = Int(live[center + 1])
            let red = Int(live[center + 2])
            #expect(elapsed == 0 ? red > green : green > 2 * red)
        }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice()?.supportsRaytracing == true))
    func refitsPreserveQueuedPosesAndDiscardUnsubmittedChanges() throws {
        let lua = try kineticMirrorState()
        let near = try target(width: 1, height: 1)
        let far = try target(width: 1, height: 1)
        let gate = try #require(near.device.makeSharedEvent())

        try lua.withNativeState { state in
            let first = try encodeFrame(state, to: near, waitingFor: gate) {
                try lua.call("kineticFrame", [.number(0)])
            }
            first.commit()
            defer {
                gate.signaledValue = 1
                first.waitUntilCompleted()
                lm_release_frame(state, first)
            }
            let second = try encodeFrame(state, to: far) {
                try lua.call("kineticFrame", [.number(.pi / 2)])
            }
            second.commit()
            gate.signaledValue = 1
            second.waitUntilCompleted()
            defer { lm_release_frame(state, second) }
            try #require(first.status == .completed && second.status == .completed)
            let dropped = try encodeFrame(state, to: far) {
                try lua.call("kineticFrame", [.number(0)])
            }
            lm_release_frame(state, dropped)
        }
        let nearPixel = try pixels(near, width: 1, height: 1)
        let farPixel = try pixels(far, width: 1, height: 1)
        #expect(nearPixel[2] > nearPixel[1])
        #expect(Int(farPixel[1]) > 2 * Int(farPixel[2]))
        let current = try lua.call("kineticHex", [.bool(false), .integer(1)])
        #expect(current == [.string(farPixel.map { String(format: "%02x", $0) }.joined())])
    }
}
