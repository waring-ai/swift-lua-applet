import LuaMetal
import LuaSandbox
import Metal
import Testing
@testable import Applets

extension LiveCanvasTests {
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func movingLightSwapsTheTwoPredictedFloorShadows() async throws {
        let session = try await loadExample(name: "ShadowGarden")
        defer { session.stop() }
        let size = 180
        let drawable = try target(width: size, height: size)

        func draw(at elapsed: Double) async throws -> [UInt8] {
            let error = await session.drawFrame(
                LiveCanvasFrame(target: drawable),
                id: "shadows",
                revision: session.frameRevision,
                elapsed: elapsed
            )
            try #require(error == nil, "\(error ?? "")")
            return try pixels(drawable, width: size, height: size)
        }

        // At y=0 the center cube projects onto x=±1.2, z=0.18 at opposite light angles.
        // The camera spans 9 world units across the square target.
        let row = Int((1 - 0.18 / 4.5) * Double(size) / 2)
        func blue(_ image: [UInt8], at x: Double) -> UInt8 {
            let column = Int((1 + x / 4.5) * Double(size) / 2)
            return image[4 * (row * size + column)]
        }

        let east = try await draw(at: 0)
        let west = try await draw(at: .pi / 0.6)
        #expect(blue(east, at: 1.15) < 65)
        #expect(blue(east, at: -1.15) > 110)
        #expect(blue(west, at: 1.15) > 110)
        #expect(blue(west, at: -1.15) < 65)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func shadowMapSurvivesDiscardAndRejectsMismatchedBindings() throws {
        let lua = try LuaState()
        try lua.installModule("metal", open: luaopen_metal)
        let example = try exampleSource(name: "ShadowGarden")
        let probes = """

            local view = string.pack("<ffff", 1, 1, 1.2, 0.18)
            local target = metal.makeTexture(96, 96, string.rep("\\0", 96*96*4))
            local function receivers(e)
                e:setFragmentBytes(2, view)
                e:setFragmentSamplerState(0, compare)
                e:setFragmentTexture(0, map)
                draw(e, view, floor, 1)
            end
            function verify()
                assert(not pcall(metal.makeDepthTexture, 2049, 1))
                assert(not pcall(metal.renderInto, camera, map, receivers))
                assert(not pcall(metal.render, caster, 8, 8, function() end))
                assert(not pcall(metal.renderDepth, camera, map, receivers))
                assert(not pcall(metal.renderDepth, caster, target, receivers))
                assert(metal.renderDepth(caster, map, function(e)
                    assert(not pcall(e.setRenderPipelineState, e, camera))
                    assert(not pcall(e.setVertexTexture, e, 0, map))
                    draw(e, view, cubes, #records)
                end) == map)
                metal.renderInto(camera, target, receivers, "clear")
                baseline = target:readPixels()
                metal.render(camera, 8, 8, function(e)
                    assert(not pcall(e.setRenderPipelineState, e, caster))
                    e:setFragmentTexture(0, target)
                    e:setFragmentSamplerState(0, compare)
                    e:setFragmentBytes(2, view)
                    local ok, err = pcall(draw, e, view, floor, 1)
                    assert(not ok and err:find("depth/color type mismatch", 1, true))
                end)
            end
            function clearMap() metal.renderDepth(caster, map, function() end) end
            function discardClear() clearMap() error("discard the cleared shadow map") end
            function compareMap(unchanged)
                metal.renderInto(camera, target, receivers, "clear")
                assert((target:readPixels() == baseline) == unchanged)
            end
            """
        try lua.run(example + "\n" + probes, name: "shadow map ownership")
        try lua.call("verify")
        let drawable = try target(width: 96, height: 96)
        lua.withNativeState { state -> Void in
            #expect(throws: LuaError.self) {
                try encodeFrame(state, to: drawable) { try lua.call("discardClear") }
            }
        }
        try lua.run("compareMap(true); clearMap(); compareMap(false)", name: "compare shadow map")
    }
}
