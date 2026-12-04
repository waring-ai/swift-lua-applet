-- 16,384 particles share one GPU buffer between simulation and instanced drawing.
local particleCount = 16384
local source = [=[
#include <metal_stdlib>
using namespace metal;

struct Particle { float2 position; float2 velocity; };

kernel void advance(device Particle* particles [[buffer(0)]], constant float4& step [[buffer(1)]],
                    uint i [[thread_position_in_grid]]) {
    Particle p = particles[i];
    float2 delta = step.xy - p.position;
    float2 orbit = float2(-delta.y, delta.x);
    float2 force = (0.30 * delta + 0.075 * orbit) / (0.12 + dot(delta, delta));
    p.velocity += (force - 0.16 * p.velocity - 0.35 * p.position) * step.z;
    p.position += p.velocity * step.z;
    particles[i] = p;
}

struct Instance { float2 position [[attribute(0)]]; float2 velocity [[attribute(1)]]; };
struct Star { float4 position [[position]]; float size [[point_size]]; float3 color; };

vertex Star project(Instance p [[stage_in]], constant float2& aspect [[buffer(2)]]) {
    float speed = saturate(2.2 * length(p.velocity));
    return {float4(p.position * aspect, 0, 1), 2.0 + speed,
            mix(float3(0.15, 0.72, 0.94), float3(1.0, 0.65, 0.24), speed)};
}

fragment float4 glow(Star star [[stage_in]], float2 coord [[point_coord]]) {
    float opacity = 0.52 * saturate(1.0 - 4.0 * dot(coord - 0.5, coord - 0.5));
    return float4(star.color, opacity);
}
]=]

local simulate = metal.makeComputePipelineState(source, "advance")
local draw = metal.makeRenderPipelineState(source, "project", "glow", {
    blend = "alpha",
    instanceLayout = {slot = 1, stride = 16, attributes = {
        {format = "float2"}, {format = "float2", offset = 8}
    }}
})

local function seed()
    local records = {}
    for i = 1, particleCount do
        local radius = 0.82 * math.sqrt(i / particleCount)
        local angle = i * 2.39996323
        local x, y = radius * math.cos(angle), radius * math.sin(angle)
        records[i] = string.pack("<ffff", x, y, -0.37 * y, 0.37 * x)
    end
    return metal.makeComputeBuffer(table.concat(records))
end

local particles = seed()
local previousTime
local function animate(frame)
    local time = frame.elapsed
    local dt = previousTime and math.min(1 / 20, math.max(0, time - previousTime)) or 0
    previousTime = time
    local step = string.pack("<ffff", 0.38 * math.cos(0.8 * time), 0.31 * math.sin(1.3 * time), dt, 0)
    metal.compute(simulate, particleCount, {[0] = particles, [1] = step})
    metal.present(draw, function(e)
        e:setVertexBuffer(1, particles)
        e:setVertexBytes(2, string.pack("<ff", math.min(1, frame.height / frame.width),
            math.min(1, frame.width / frame.height)))
        e:drawPrimitives("point", 0, 1, particleCount)
    end)
end

function render()
    return ui.canvas{ id = "particles", height = 320, on_frame = animate }
end
