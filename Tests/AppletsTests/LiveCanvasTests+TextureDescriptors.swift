import Foundation
import LuaMetal
import LuaSandbox
import Metal
import Testing

extension LiveCanvasTests {
    /// The fixture also checks the 256 MiB texture budget.
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func textureDescriptorFixturePasses() throws {
        let root = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixture = root.appending(path: "Packages/lua-metal/Tests/TextureDescriptors.lua")
        let source = try String(contentsOf: fixture, encoding: .utf8)
            .replacing("local metal = require(\"metal\")\n", with: "\n")
        let lua = try LuaState()
        try lua.installModule("metal", open: luaopen_metal)
        try lua.run(source, name: "texture descriptors")
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func textureUploadsAndMipmapsFollowLiveFrameSubmission() throws {
        let lua = try LuaState()
        try lua.installModule("metal", open: luaopen_metal)
        try lua.run(
            """
            local source = [=[
            #include <metal_stdlib>
            using namespace metal;
            vertex float4 cover(uint index [[vertex_id]]) {
                const float2 positions[] = {float2(-1, -1), float2(3, -1), float2(-1, 3)};
                return float4(positions[index], 0, 1);
            }
            fragment float4 sampleMip(texture2d<float> mip [[texture(0)]], sampler s [[sampler(0)]]) {
                return mip.sample(s, float2(0.5));
            }
            ]=]
            local render = metal.makeRenderPipelineState(source, "cover", "sampleMip")
            local sampler = metal.makeSamplerState()
            local atlas = metal.makeTextureDescriptor{
                type = "2dArray", width = 4, height = 4, arrayLength = 2, mipmapLevelCount = 3,
            }
            local view = metal.makeTextureView(atlas, {type = "2d", baseSlice = 1, baseLevel = 2})
            local red = string.char(0, 0, 255, 255)
            local green = string.char(0, 255, 0, 255)
            local blue = string.char(255, 0, 0, 255)

            atlas:writeRegion(0, 0, 4, 4, red:rep(16))

            local function update(color)
                atlas:writeRegion(0, 0, 4, 4, color:rep(16), {slice = 1})
                atlas:generateMipmaps()
            end

            function present()
                metal.present(render, function(encoder)
                    encoder:setFragmentTexture(0, view)
                    encoder:setFragmentSamplerState(0, sampler)
                    encoder:drawPrimitives("triangle", 0, 3)
                end)
            end

            function updateAndPresent()
                update(green)
                assert(not pcall(view.readPixels, view))
                present()
            end

            function discard()
                update(blue)
                present()
                error("discard texture update")
            end

            function validate()
                assert(view:readPixels() == green)
                assert(atlas:readPixels{slice = 0, level = 2} == red)
            end
            """,
            name: "live texture descriptor ordering"
        )

        let drawable = try target(width: 1, height: 1)
        let discarded = try target(width: 1, height: 1)
        @MainActor
        func submit(_ function: String, state: OpaquePointer) throws {
            let frame = try encodeFrame(state, to: drawable) { try lua.call(function) }
            frame.commit()
            frame.waitUntilCompleted()
            defer { lm_release_frame(state, frame) }
            try #require(frame.status == .completed)
        }

        try lua.withNativeState { state in
            try submit("updateAndPresent", state: state)
            #expect(try pixels(drawable, width: 1, height: 1) == [0, 255, 0, 255])

            #expect(throws: LuaError.self) {
                try encodeFrame(state, to: discarded) { try lua.call("discard") }
            }
            try lua.call("validate")
            try submit("present", state: state)
            #expect(try pixels(drawable, width: 1, height: 1) == [0, 255, 0, 255])
        }
    }
}
