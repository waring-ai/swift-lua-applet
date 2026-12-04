local shader = [=[
#include <metal_stdlib>
using namespace metal;
vertex float4 position(uint i [[vertex_id]]) {
    constexpr float2 corners[] = {float2(-1,-1), float2(3,-1), float2(-1,3)};
    return float4(corners[i], 0, 1);
}
fragment float4 color(constant float4& tint [[buffer(0)]]) { return tint; }
]=]
local pipeline = metal.makeRenderPipelineState(shader, "position", "color")
local tint = metal.makeBuffer(string.pack("ffff", 1, 0, 0, 1))
function render()
    return ui.canvas{ id = "scene", on_frame = function(frame)
        -- frame.elapsed is seconds since this surface was created.
        -- frame.width and frame.height are the current drawable dimensions in pixels.
        metal.present(pipeline, function(encoder)
            encoder:setFragmentBuffer(0, tint)
            encoder:drawPrimitives("triangle", 0, 3)
        end)
    end }
end
