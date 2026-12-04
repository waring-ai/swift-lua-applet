import LuaMetal
import LuaSandbox
import Metal
import Testing
@testable import Applets

extension LiveCanvasTests {
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func particleAppletAnimatesOnTheLiveCanvas() async throws {
        let session = try await loadExample(name: "Particles")
        defer { session.stop() }
        let drawable = try target(width: 128, height: 96)
        func draw(at elapsed: Double) async throws -> [UInt8] {
            let error = await session.drawFrame(
                LiveCanvasFrame(target: drawable),
                id: "particles",
                revision: session.frameRevision,
                elapsed: elapsed
            )
            try #require(error == nil, "\(error ?? "")")
            return try pixels(drawable, width: 128, height: 96)
        }

        let initial = try await draw(at: 0)
        let next = try await draw(at: 1.0 / 30)
        #expect(initial != next)
        #expect(stride(from: 0, to: next.count, by: 4).filter { next[$0] > 0 }.count > 1_000)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func computeAdvancesOnlySubmittedParticleFrames() throws {
        let lua = try LuaState()
        try lua.installModule("metal", open: luaopen_metal)
        try lua.run("""
            local source = [=[
            #include <metal_stdlib>
            using namespace metal;
            kernel void step(device float2* pos [[buffer(0)]], device const float2* velocity [[buffer(1)]],
                             constant float& dt [[buffer(2)]], uint i [[thread_position_in_grid]]) {
                pos[i] += velocity[i] * dt;
            }
            struct Instance { float2 pos [[attribute(0)]]; };
            struct Point { float4 position [[position]]; float size [[point_size]]; };
            vertex Point v(Instance p [[stage_in]]) {
                return {float4((p.pos + 0.5) * float2(0.125, -0.25) + float2(-1, 1), 0, 1), 1};
            }
            fragment float4 f() { return float4(1); }
            ]=]
            local render = metal.makeRenderPipelineState(source, "v", "f", {
                instanceLayout = {stride = 8, attributes = {{format = "float2"}}}
            })
            local pipeline = metal.makeComputePipelineState(source, "step")
            local positions = metal.makeComputeBuffer(string.pack("<ffff", 2, 1, 8, 6))
            local velocities = metal.makeBuffer(string.pack("<ffff", 1, 1, -2, 0))
            local args = {[0] = positions, [1] = velocities, [2] = string.pack("<f", 1)}
            function step() metal.compute(pipeline, 2, args) end
            function editVelocities() velocities:write(0, string.pack("<ffff", 2, 0, 0, -1)) end
            function discard() step() error("discard simulated frame") end
            local function draw(e)
                e:setVertexBuffer(1, positions)
                e:drawPrimitives("point", 0, 1, 2)
            end
            function present()
                metal.present(render, draw)
                assert(not pcall(step))
            end
            function exhaustPasses()
                for i = 1, 16 do step() end
                assert(not pcall(step))
                assert(not pcall(metal.present, render, draw))
            end
            function snapshot() scene = {image = metal.render(render, 16, 8, draw)} end
            function validate()
                assert(not pcall(metal.makeComputePipelineState, source, "v"))
                assert(not pcall(metal.compute, pipeline, 0, args))
                assert(not pcall(metal.compute, pipeline, 262145, args))
                assert(not pcall(metal.compute, pipeline, 3, args)) -- short records
                assert(not pcall(metal.compute, pipeline, 2, {[0]=velocities, [1]=velocities, [2]=args[2]}))
                assert(not pcall(metal.compute, pipeline, 2, {[0]=positions, [1]=velocities}))
                assert(not pcall(metal.compute, pipeline, 2, {[0]=positions, [1]=velocities, [2]="x"}))
                args[7] = positions
                assert(not pcall(step))
                args[7] = nil
                assert(not pcall(positions.write, positions, 0, "abcd"))
                metal.render(render, 16, 8, function(e)
                    assert(not pcall(step))
                    assert(not pcall(e.drawIndexedPrimitives, e, "point", 1, "uint16", positions))
                end)
            end
            """, name: "compute and instance ordering")
        try lua.call("validate")

        let first = try target(width: 16, height: 8)
        let second = try target(width: 16, height: 8)
        let gate = try #require(first.device.makeSharedEvent())
        try lua.withNativeState { state in
            let previous = try encodeFrame(state, to: first, waitingFor: gate) {
                try lua.call("step")
                try lua.call("present")
            }
            previous.commit()
            defer {
                gate.signaledValue = 1
                previous.waitUntilCompleted()
                lm_release_frame(state, previous)
            }

            // The first kernel must retain its old velocity records until the queue reaches it.
            try lua.call("editVelocities")
            #expect(throws: LuaError.self) {
                try encodeFrame(state, to: second) { try lua.call("discard") }
            }
            let full = try #require(lm_begin_frame(state, second))
            do {
                try lua.call("exhaustPasses")
            } catch {
                _ = lm_end_frame(state)
                lm_release_frame(state, full)
                throw error
            }
            #expect(!lm_end_frame(state))
            lm_release_frame(state, full)
            let next = try encodeFrame(state, to: second) {
                try lua.call("step")
                try lua.call("present")
            }
            next.commit()
            defer { lm_release_frame(state, next) }
            gate.signaledValue = 1
            next.waitUntilCompleted()
            try #require(next.status == .completed && previous.status == .completed)
        }

        func check(_ texture: MTLTexture, at points: [(Int, Int)]) throws {
            let actual = try pixels(texture, width: 16, height: 8)
            for y in 0..<8 {
                for x in 0..<16 {
                    let offset = (y * 16 + x) * 4
                    let white = points.contains { $0 == x && $1 == y }
                    let channel: UInt8 = white ? 255 : 0
                    #expect(actual[offset..<offset + 3].elementsEqual([channel, channel, channel]))
                }
            }
        }
        try check(first, at: [(3, 2), (6, 6)])
        try check(second, at: [(5, 2), (6, 5)])

        try lua.call("step")
        try lua.call("snapshot")
        let offscreen = try #require(lua.withNativeField(in: "scene", key: "image", lm_texture) ?? nil)
        try check(offscreen, at: [(7, 2), (6, 4)])
    }
}
