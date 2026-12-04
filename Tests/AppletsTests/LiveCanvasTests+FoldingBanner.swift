import LuaMetal
import LuaSandbox
import Metal
import Testing
@testable import Applets

extension LiveCanvasTests {
    private func foldingBannerState() throws -> LuaState {
        let lua = try LuaState()
        try lua.installModule("metal", open: luaopen_metal)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fixture = root.appending(path: "Packages/lua-metal/Tests/FoldingBanner.lua")
        let applet = try exampleSource(name: "FoldingBanner")
        try lua.run(applet + "\n" + String(contentsOf: fixture, encoding: .utf8), name: "folding banner")
        return lua
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice()?.supportsRaytracing == true))
    func liftingBannerRevealsTileAndExtendsSceneBounds() async throws {
        let session = try await loadExample(name: "FoldingBanner")
        defer { session.stop() }
        let reference = try foldingBannerState()
        let size = 65
        let drawable = try target(width: size, height: size)

        for elapsed in [0.0, .pi] {
            let error = await session.drawFrame(
                LiveCanvasFrame(target: drawable),
                id: "folding-banner",
                revision: session.frameRevision,
                elapsed: elapsed
            )
            try #require(error == nil, "\(error ?? "")")
            let live = try pixels(drawable, width: size, height: size)
            let expected = try reference.call("bannerHex", [.number(elapsed), .integer(Int64(size))])
            #expect(expected == [.string(live.map { String(format: "%02x", $0) }.joined())])

            let tile = 4 * (44 * size + 25)
            let fold = 4 * (27 * size + 52)
            if elapsed == 0 {
                #expect(Int(live[tile + 1]) > 2 * Int(live[tile + 2]))
                #expect(abs(Int(live[fold + 2]) - Int(live[fold + 1])) < 12)
            } else {
                #expect(Double(live[tile + 2]) > 1.6 * Double(live[tile + 1]))
                #expect(Int(live[fold + 1]) > 2 * Int(live[fold + 2]))
            }
        }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice()?.supportsRaytracing == true))
    func discardedBannerUpdatePreservesSubmittedGeometry() throws {
        let lua = try foldingBannerState()
        let size = 65
        let raised = try target(width: size, height: size)
        let dropped = try target(width: size, height: size)
        let gate = try #require(raised.device.makeSharedEvent())
        try lua.withNativeState { state in
            let first = try encodeFrame(state, to: raised, waitingFor: gate) {
                try lua.call("bannerFrame", [.number(.pi)])
            }
            first.commit()
            defer {
                gate.signaledValue = 1
                first.waitUntilCompleted()
                lm_release_frame(state, first)
            }
            let discarded = try encodeFrame(state, to: dropped) {
                try lua.call("bannerFrame", [.number(0)])
            }
            lm_release_frame(state, discarded)
        }
        let submitted = try pixels(raised, width: size, height: size)
        let fold = 4 * (27 * size + 52)
        #expect(Int(submitted[fold + 1]) > 2 * Int(submitted[fold + 2]))
        let current = try lua.call("bannerHex", [.bool(false), .integer(Int64(size))])
        #expect(current == [.string(submitted.map { String(format: "%02x", $0) }.joined())])
    }
}
