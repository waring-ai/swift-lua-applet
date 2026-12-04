-- Two by two BGRA pixels in Metal row order. The first is half-transparent red.
local sprite = metal.makeTexture(2, 2, string.char(
    0, 0, 255, 128,    0, 0, 0, 0,
    0, 255, 0, 255,    0, 0, 255, 255
))
local blue = string.char(255, 0, 0, 255)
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
fragment float4 swapRedGreen(Vertex in [[stage_in]], texture2d<float> image [[texture(0)]],
                             sampler filtering [[sampler(0)]]) {
    return image.sample(filtering, in.uv).grba;
}
]=]

local blend = metal.makeRenderPipelineState(shader, "fullscreen", "spriteColor", "alpha")
local filter = metal.makeRenderPipelineState(shader, "fullscreen", "swapRedGreen")
local nearest = metal.makeSamplerState("nearest")
local linear = metal.makeSamplerState("linear")

metal.renderInto(blend, composite, function(encoder)
    encoder:setFragmentTexture(0, sprite)
    encoder:setFragmentSamplerState(0, nearest)
    encoder:drawPrimitives("triangle", 0, 3)
end)

local result = metal.render(filter, 64, 64, function(encoder)
    encoder:setFragmentTexture(0, composite)
    encoder:setFragmentSamplerState(0, linear)
    encoder:drawPrimitives("triangle", 0, 3)
end)

function render()
    return ui.canvas{ texture = result, height = 192 }
end
