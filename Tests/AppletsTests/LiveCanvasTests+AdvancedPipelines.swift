import LuaMetal
import LuaSandbox
import Metal
import Testing
@testable import Applets

extension LiveCanvasTests {
    @Test(.enabled(if: MTLCreateSystemDefaultDevice()?.supportsTextureSampleCount(4) == true))
    func multisamplePresentationMatchesOffscreenResolve() throws {
        let width = 16
        let height = 16
        let lua = try LuaState()
        try lua.installModule("metal", open: luaopen_metal)
        try lua.run("""
            local source = [=[
            #include <metal_stdlib>
            using namespace metal;
            vertex float4 edge(uint i [[vertex_id]]) {
                constexpr float2 corners[] = {float2(-0.9, -0.8), float2(0.9, -0.8), float2(-0.1, 0.84)};
                return float4(corners[i], 0, 1);
            }
            fragment float4 white() { return float4(1); }
            ]=]
            local pipeline = metal.makeRenderPipelineState(source, "edge", "white", {
                sampleCount = 4, depth = "less", stencil = {compare = "equal"}
            })
            local function draw(encoder)
                encoder:setStencilReferenceValue(0)
                encoder:drawPrimitives("triangle", 0, 3)
            end
            scene = {image = metal.render(pipeline, \(width), \(height), draw)}
            function live()
                metal.present(pipeline, draw)
            end
            """, name: "multisample presentation")
        let offscreen = try #require(lua.withNativeField(in: "scene", key: "image", lm_texture) ?? nil)
        let expected = try pixels(offscreen, width: width, height: height)
        #expect(stride(from: 0, to: expected.count, by: 4).contains { expected[$0] > 0 && expected[$0] < 255 })

        let drawable = try target(width: width, height: height)
        try lua.withNativeState { state in
            let command = try encodeFrame(state, to: drawable) { try lua.call("live") }
            defer { lm_release_frame(state, command) }
            command.commit()
            command.waitUntilCompleted()
            try #require(command.status == .completed)
        }
        let presented = try pixels(drawable, width: width, height: height)
        #expect(presented == expected)
    }
}
