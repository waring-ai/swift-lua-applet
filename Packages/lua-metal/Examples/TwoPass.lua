-- Two by two BGRA pixels in Metal row order. The first is half-transparent red.
local sprite = metal.makeTexture(2, 2, string.char(
    0, 0, 255, 128,    0, 0, 0, 0,
    0, 255, 0, 255,    0, 0, 255, 255
))
local blue = string.char(255, 0, 0, 255)
local background = metal.makeTexture(1, 1, blue)
local composite = metal.makeTexture(2, 2, string.rep(blue, 4))
local shader = [=[
#include <metal_stdlib>
using namespace metal;
struct Vertex {
    float4 position [[position]];
    float2 uv;
};
vertex Vertex fullscreen(uint id [[vertex_id]]) {
    constexpr float2 corners[] = {float2(-1, -1), float2(3, -1), float2(-1, 3)};
    float2 p = corners[id];
    return {float4(p, 0, 1), p * float2(0.5, -0.5) + 0.5};
}
fragment float4 spriteColor(Vertex in [[stage_in]], texture2d<float> image [[texture(0)]],
                            sampler filtering [[sampler(0)]]) {
    return image.sample(filtering, in.uv);
}
fragment float4 animateColor(Vertex in [[stage_in]], texture2d<float> image [[texture(0)]],
                             sampler filtering [[sampler(0)]], constant float& phase [[buffer(0)]]) {
    float4 color = image.sample(filtering, in.uv);
    return mix(color.grba, color, phase);
}
]=]

local blend = metal.makeRenderPipelineState(shader, "fullscreen", "spriteColor", "alpha")
local filter = metal.makeRenderPipelineState(shader, "fullscreen", "animateColor")
local nearest = metal.makeSamplerState("nearest")
local linear = metal.makeSamplerState("linear")

local function compose()
    metal.renderInto(blend, composite, function(encoder)
        encoder:setFragmentTexture(0, background)
        encoder:setFragmentSamplerState(0, nearest)
        encoder:drawPrimitives("triangle", 0, 3)
        encoder:setFragmentTexture(0, sprite)
        encoder:drawPrimitives("triangle", 0, 3)
    end, "clear")
end

local function drawFiltered(encoder, elapsed)
    encoder:setFragmentTexture(0, composite)
    encoder:setFragmentSamplerState(0, linear)
    encoder:setFragmentBytes(0, string.pack("f", (1 - math.cos(elapsed)) / 2))
    encoder:drawPrimitives("triangle", 0, 3)
end

local function drawFrame(frame)
    compose()
    metal.present(filter, function(encoder) drawFiltered(encoder, frame.elapsed) end)
end

function render()
    return ui.canvas{ id = "sprite", on_frame = drawFrame, height = 192 }
end
