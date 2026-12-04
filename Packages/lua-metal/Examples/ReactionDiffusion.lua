-- Gray–Scott reaction–diffusion. Red and green hold the concentrations of A and B.
local source = [=[
#include <metal_stdlib>
using namespace metal;

kernel void react(texture2d<float, access::read> src [[texture(0)]],
                  texture2d<float, access::write> dst [[texture(1)]],
                  constant float2& rates [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
    uint2 end = uint2(src.get_width(), src.get_height()) - 1;
    uint left = p.x == 0 ? 0 : p.x - 1;
    uint up = p.y == 0 ? 0 : p.y - 1;
    float2 c = src.read(p).rg;
    float2 neighbors = src.read(uint2(left, p.y)).rg + src.read(uint2(min(p.x + 1, end.x), p.y)).rg
                     + src.read(uint2(p.x, up)).rg + src.read(uint2(p.x, min(p.y + 1, end.y))).rg;
    float reaction = c.x * c.y * c.y;
    float2 change = float2(0.20, 0.10) * (neighbors - 4.0 * c)
                  + float2(rates.x * (1.0 - c.x) - reaction, reaction - (rates.x + rates.y) * c.y);
    dst.write(float4(saturate(c + change), 0, 1), p);
}

struct Vertex { float4 position [[position]]; float2 uv; };
vertex Vertex fullscreen(uint i [[vertex_id]]) {
    constexpr float2 corners[] = {float2(-1,-1), float2(3,-1), float2(-1,3)};
    float2 p = corners[i];
    return {float4(p, 0, 1), p * float2(0.5, -0.5) + 0.5};
}
fragment float4 pigment(Vertex v [[stage_in]], texture2d<float> field [[texture(0)]],
                        constant float2& aspect [[buffer(0)]]) {
    constexpr sampler filtering(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (v.uv - 0.5) * aspect + 0.5;
    float3 ink = float3(0.025, 0.065, 0.13);
    if (any(uv < 0.0) || any(uv > 1.0)) return float4(ink, 1);
    float b = field.sample(filtering, uv).g;
    float3 base = mix(ink, float3(0.16, 0.84, 0.75), smoothstep(0.015, 0.27, b));
    return float4(mix(base, float3(1.0, 0.81, 0.43), smoothstep(0.27, 0.52, b)), 1);
}
]=]

local reaction = metal.makeComputePipelineState(source, "react")
local display = metal.makeRenderPipelineState(source, "fullscreen", "pigment")
local size = 256
-- IEEE binary16 bit patterns for (1, 0) and (0.5, 1).
local base = string.pack("<I2I2", 0x3c00, 0)
local seed = string.pack("<I2I2", 0x3800, 0x3c00)
local function seedField()
    local rows = {}
    local emptyRow = string.rep(base, size)
    for y = 1, size do rows[y] = emptyRow end
    -- Different spacings break the symmetry of the small colonies.
    for row = 0, 4 do
        for col = 0, 5 do
            local x = 25 + 38 * col + (row * 7 + col * 3) % 13
            local y = 31 + 43 * row + (col * 5 + row * 3) % 17
            local width, height = 5 + (row + col) % 8, 6 + (col * 3) % 9
            local stripe = string.rep(seed, width)
            for i = y + 1, y + height do
                rows[i] = rows[i]:sub(1, x * 4) .. stripe .. rows[i]:sub((x + width) * 4 + 1)
            end
        end
    end
    return table.concat(rows)
end
local field = metal.makeComputeTexture(size, size, "rg16Float", seedField())
local scratch = metal.makeComputeTexture(size, size, "rg16Float", string.rep(base, size * size))
local rates = {[0] = string.pack("<ff", 0.029, 0.057)}

local function step(width, height, from, to)
    metal.compute2D(reaction, width, height, rates, {[0] = from, [1] = to})
end

local function animate(frame)
    for pair = 1, 2 do
        step(size, size, field, scratch)
        step(size, size, scratch, field)
    end
    metal.present(display, function(e)
        e:setFragmentTexture(0, field)
        e:setFragmentBytes(0, string.pack("<ff", math.max(1, frame.width / frame.height),
            math.max(1, frame.height / frame.width)))
        e:drawPrimitives("triangle", 0, 3)
    end)
end

function render()
    return ui.canvas{ id = "reaction", height = 320, on_frame = animate }
end
