local source = [=[
#include <metal_stdlib>
using namespace metal;
vertex float4 cover(uint i [[vertex_id]]) {
    constexpr float2 corners[] = {float2(-1, -1), float2(3, -1), float2(-1, 3)};
    return float4(corners[i], 0, 1);
}
fragment float4 disc(float4 pixel [[position]], constant float4& brush [[buffer(0)]]) {
    float coverage = 1 - smoothstep(brush.z - 1, brush.z + 1, distance(pixel.xy, brush.xy));
    return float4(mix(float3(0.06, 0.1, 0.16), float3(0.2, 0.8, 0.9), coverage), 1);
}
]=]
local pipeline = metal.makeRenderPipelineState(source, "cover", "disc")
local x, y, previousTime
local radius = 20

local function draw(frame)
    local input = frame.input
    local dt = math.min(frame.elapsed - (previousTime or frame.elapsed), 0.1)
    previousTime = frame.elapsed
    x, y = x or frame.width / 2, y or frame.height / 2
    if input.captured then
        if input.buttons.down.left or input.buttons.pressed.left then x, y = input.x, input.y end
        local keys = input.keys.down
        local speed = (input.shift and 500 or 180) * dt
        x = x + ((keys.right and 1 or 0) - (keys.left and 1 or 0)) * speed
        y = y + ((keys.down and 1 or 0) - (keys.up and 1 or 0)) * speed
        radius = math.max(4, math.min(100, radius + input.scrollY))
    end
    x, y = math.max(0, math.min(frame.width, x)), math.max(0, math.min(frame.height, y))
    metal.present(pipeline, function(encoder)
        encoder:setFragmentBytes(0, string.pack("<ffff", x, y, radius, 0))
        encoder:drawPrimitives("triangle", 0, 3)
    end)
end

function render()
    return ui.vstack{
        ui.text{ "Drag or use the arrow keys to move the disc. Hold Shift to move faster. Scroll to resize." },
        ui.canvas{ id = "playground", height = 300, interactive = true, on_frame = draw }
    }
end
