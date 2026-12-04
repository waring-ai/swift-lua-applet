local metal = require("metal")
assert(metal.supportsTextureSampleCount(1) and not metal.supportsTextureSampleCount(3))

local source = [=[
#include <metal_stdlib>
using namespace metal;

kernel void volume(device float *out [[buffer(0)]],
                   threadgroup float *scratch [[threadgroup(0)]],
                   uint3 gid [[thread_position_in_grid]],
                   uint local [[thread_index_in_threadgroup]],
                   uint3 groupSize [[threads_per_threadgroup]]) {
    uint index = gid.x + 4 * (gid.y + 4 * gid.z);
    scratch[local] = all(groupSize == uint3(2, 2, 2)) ? index / 32.0f : 0.0f;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    out[index] = scratch[local];
}

vertex float4 cover(uint index [[vertex_id]]) {
    float2 positions[] = {float2(-1, -1), float2(3, -1), float2(-1, 3)};
    return float4(positions[index], 0, 1);
}

vertex float4 edge(uint index [[vertex_id]]) {
    float2 positions[] = {float2(-0.9, -0.8), float2(0.9, -0.8), float2(-0.1, 0.84)};
    return float4(positions[index], 0, 1);
}

vertex float4 mask(uint index [[vertex_id]]) {
    float2 positions[] = {float2(-1, -1), float2(0, -1), float2(-1, 1), float2(0, 1)};
    return float4(positions[index], 0, 1);
}

struct Values { float samples[32]; };
fragment float4 visualize(float4 p [[position]], constant Values &values [[buffer(0)]]) {
    float level = values.samples[uint(p.x) + 8 * uint(p.y)];
    return float4(level, 0, 0, 1);
}
fragment float4 white() { return float4(1); }
fragment float4 green() { return float4(0, 1, 0, 1); }
struct TextureArguments { texture2d<float> image [[id(0)]]; };
fragment float4 sampleArgument(constant TextureArguments &args [[buffer(0)]]) {
    return args.image.read(uint2(0));
}
]=]

local compute = metal.makeComputePipelineState(source, "volume")
local values = metal.makeComputeBuffer(string.rep("\0", 128))
local options = {threadsPerThreadgroup = {2, 2, 2}, threadgroupMemory = {[0] = 32}}
local buffers = {[0] = values}
assert(not pcall(metal.compute3D, compute, 4, 4, 2, buffers))
assert(not pcall(metal.compute3D, compute, 4, 4, 2, buffers, nil,
                 {threadsPerThreadgroup = {1024, 1024, 1024}, threadgroupMemory = {[0] = 32}}))
assert(not pcall(metal.compute3D, compute, 4, 4, 2, buffers, nil,
                 {threadsPerThreadgroup = {2, 2, 2}, threadgroupMemory = {[0] = 31}}))
assert(not pcall(metal.compute3D, compute, 4, 4, 2, buffers, nil,
                 {threadsPerThreadgroup = {2, 2, 2}, threadgroupMemory = {[0] = 1048576}}))
assert(not pcall(metal.compute3D, compute, 64, 64, 65, buffers, nil, options))
assert(not pcall(metal.compute3D, compute, 4, 4, 3, buffers, nil, options))
metal.compute3D(compute, 4, 4, 2, buffers, nil, options)

local visualize = metal.makeRenderPipelineState(source, "cover", "visualize")
local displayed = metal.render(visualize, 8, 4, function(encoder)
    encoder:setFragmentBuffer(0, values)
    encoder:drawPrimitives("triangle", 0, 3)
end):readPixels()
for i = 0, 31 do
    assert(math.abs(displayed:byte(4 * i + 3) - 255 * i / 32) < 1)
end

local function triangle(encoder)
    encoder:drawPrimitives("triangle", 0, 3)
end
local edge = metal.makeRenderPipelineState(source, "edge", "white")
local culled = metal.makeRenderPipelineState(source, "edge", "white", {
    cullMode = "back", frontFacingWinding = "clockwise"
})
local front = metal.render(culled, 16, 16, triangle):readPixels()
local back = metal.render(culled, 16, 16, function(encoder)
    encoder:setFrontFacingWinding("counterClockwise")
    triangle(encoder)
end):readPixels()
local coverage = metal.render(edge, 16, 16, triangle):readPixels()
local empty = metal.render(edge, 16, 16, function() end):readPixels()
assert(front ~= back)
assert(front == coverage or back == coverage)
assert(front == empty or back == empty)
assert(metal.render(culled, 16, 16, function(encoder)
    encoder:setCullMode("none")
    triangle(encoder)
end):readPixels() == coverage)

local msaa = metal.makeRenderPipelineState(source, "edge", "white", {sampleCount = 4})
local multisample = metal.makeRenderTexture(16, 16, "bgra8Unorm", 4)
local resolve = metal.makeRenderTexture(16, 16, "bgra8Unorm")
local automatic = metal.render(msaa, 16, 16, triangle):readPixels()
local intermediate = false
for i = 1, #automatic, 4 do
    local level = automatic:byte(i)
    if level > 0 and level < 255 then intermediate = true end
end
assert(intermediate and automatic ~= coverage)
assert(not pcall(metal.renderInto, edge, multisample, triangle, "clear"))
assert(not pcall(metal.renderInto, msaa, multisample, triangle, {loadAction = "clear", resolve = multisample}))
local badSize = metal.makeRenderTexture(8, 8, "bgra8Unorm")
assert(not pcall(metal.renderInto, msaa, multisample, triangle, {loadAction = "clear", resolve = badSize}))
metal.renderInto(msaa, multisample, function(encoder)
    assert(not pcall(encoder.setRenderPipelineState, encoder, edge))
    assert(not pcall(encoder.setFragmentTexture, encoder, 0, resolve))
    triangle(encoder)
end, {loadAction = "clear", resolve = resolve})
assert(resolve:readPixels() == automatic)

local rgba = metal.makeRenderTexture(16, 16, "rgba16Float")
assert(not pcall(metal.renderInto, msaa, multisample, triangle, {loadAction = "clear", resolve = rgba}))
local usingArgs = metal.makeRenderPipelineState(source, "edge", "sampleArgument", {sampleCount = 4})
local resolvingArgs = metal.makeArgumentBuffer(usingArgs, 0, {[0] = resolve}, "fragment")
metal.renderInto(usingArgs, multisample, function(encoder)
    assert(not pcall(encoder.setFragmentArgumentBuffer, encoder, 0, resolvingArgs))
end, {loadAction = "clear", resolve = resolve})

local write = metal.makeRenderPipelineState(source, "mask", "white", {
    depth = "lessEqual", stencil = {compare = "always", pass = "replace"}
})
local test = metal.makeRenderPipelineState(source, "cover", "green", {
    depth = "lessEqual", stencil = {compare = "equal", writeMask = 0}
})
local stencil = metal.render(write, 16, 16, function(encoder)
    encoder:setStencilReferenceValue(7)
    encoder:drawPrimitives("triangleStrip", 0, 4)
    encoder:setRenderPipelineState(test)
    triangle(encoder)
end):readPixels()
local left = 4 * (8 * 16 + 4)
local right = 4 * (8 * 16 + 12)
assert(stencil:sub(left + 1, left + 4) == string.char(0, 255, 0, 255))
assert(stencil:sub(right + 1, right + 4) == empty:sub(right + 1, right + 4))

local stencilClear = metal.makeRenderTexture(16, 16, "bgra8Unorm")
metal.renderInto(test, stencilClear, function(encoder)
    encoder:setStencilReferenceValue(11)
    triangle(encoder)
end, {loadAction = "clear", stencilClearValue = 11})
assert(stencilClear:readPixels():sub(right + 1, right + 4) == string.char(0, 255, 0, 255))

local depth = metal.makeDepthPipelineState(source, "edge", {sampleCount = 4})
metal.renderDepth(depth, metal.makeDepthTexture(16, 16, 4), triangle)
