local metal = require("metal")

local red = string.char(0, 0, 255, 255)
local green = string.char(0, 255, 0, 255)
local blue = string.char(255, 0, 0, 255)
local white = string.char(255, 255, 255, 255)
local function reject(fn, message)
    local ok, err = pcall(fn)
    assert(not ok and tostring(err):find(message, 1, true), tostring(err))
end

reject(function()
    metal.makeTextureDescriptor{type = "cube", width = 4, height = 2}
end, "square")
reject(function()
    metal.makeTextureDescriptor{width = 4, height = 4, mipmapLevelCount = 4}
end, "mipmapLevelCount")
reject(function()
    metal.makeTextureDescriptor{type = "2dArray", width = 2048, height = 2048, arrayLength = 17}
end, "texture limit")
do
    -- 128 MiB fits the 256 MiB texture budget. Another 144 MiB beside it does not.
    local half = metal.makeTextureDescriptor{type = "2dArray", width = 2048, height = 2048, arrayLength = 8}
    reject(function()
        metal.makeTextureDescriptor{type = "2dArray", width = 2048, height = 2048, arrayLength = 9}
    end, "texture limit")
    assert(half)
end

local mipped = metal.makeTextureDescriptor{width = 4, height = 4, mipmapLevelCount = 3, renderTarget = true}
mipped:writeRegion(0, 0, 4, 4, red:rep(16))
mipped:generateMipmaps()
assert(mipped:readPixels{level = 1} == red:rep(4))
local mipView = metal.makeTextureView(mipped, {baseLevel = 2})
assert(mipView:readPixels() == red)
local mipTail = metal.makeTextureView(mipped, {baseLevel = 1})
mipTail:writeRegion(0, 0, 2, 2, blue:rep(4))
mipTail:generateMipmaps()
assert(mipped:readPixels{level = 2} == blue)
local nestedTip = metal.makeTextureView(mipTail, {baseLevel = 1})
assert(nestedTip:readPixels() == blue)
mipped:generateMipmaps()
mipView:writeRegion(0, 0, 1, 1, white)
assert(mipped:readPixels{level = 2} == white)
reject(function() mipped:readPixels{level = 3} end, "level")

local layers = metal.makeTextureDescriptor{type = "2dArray", width = 2, height = 2, arrayLength = 3}
layers:writeRegion(0, 0, 2, 2, green:rep(4), {slice = 1})
layers:writeRegion(0, 0, 2, 2, blue:rep(4), {slice = 2})
local layerView = metal.makeTextureView(layers, {type = "2d", baseSlice = 1})
assert(layerView:readPixels() == green:rep(4))
reject(function() layers:readPixels{slice = 3} end, "slice")

local cube = metal.makeTextureDescriptor{type = "cube", width = 2, mipmapLevelCount = 2}
for face = 0, 5 do
    cube:writeRegion(0, 0, 2, 2, (face == 0 and blue or white):rep(4), {slice = face})
end
metal.generateMipmaps(cube)
assert(cube:readPixels{level = 1, slice = 0} == blue)
assert(cube:readPixels{level = 1, slice = 5} == white)
local cubeView = metal.makeTextureView(cube, {type = "2d", baseLevel = 1, baseSlice = 5})
assert(cubeView:readPixels() == white)

local volume = metal.makeTextureDescriptor{type = "3d", width = 2, height = 2, depth = 2, mipmapLevelCount = 2}
volume:writeRegion(0, 0, 2, 2, white:rep(8))
volume:generateMipmaps()
assert(volume:readPixels{level = 1} == white)
volume:writeRegion(0, 0, 2, 2, green:rep(4), {z = 1})
assert(volume:readPixels() == white:rep(4) .. green:rep(4))
assert(volume:readPixels{z = 1, depth = 1} == green:rep(4))
local volumeView = metal.makeTextureView(volume, {baseLevel = 1})
assert(volumeView:readPixels() == white)
reject(function() volume:writeRegion(0, 0, 2, 2, white:rep(4)) end, "packed texture bytes")

local source = [=[
#include <metal_stdlib>
using namespace metal;
vertex float4 cover(uint index [[vertex_id]]) {
    const float2 positions[] = {float2(-1, -1), float2(3, -1), float2(-1, 3)};
    return float4(positions[index], 0, 1);
}
fragment float4 sampleAll(texture2d<float> mip [[texture(0)]],
                          texture2d_array<float> layers [[texture(1)]],
                          texturecube<float> cube [[texture(2)]],
                          texture3d<float> volume [[texture(3)]],
                          sampler s [[sampler(0)]]) {
    const float2 uv = float2(0.25);
    float4 a = mip.sample(s, uv, level(1));
    float4 b = layers.sample(s, uv, 1);
    float4 c = cube.sample(s, float3(1, 0, 0), level(1));
    float4 d = volume.sample(s, float3(0.25, 0.25, 0.25));
    return float4(a.r, b.g, c.b, d.r);
}
]=]
local sample = metal.makeRenderPipelineState(source, "cover", "sampleAll")
local sampler = metal.makeSamplerState("nearest", "clampToEdge", "never", "nearest")
local function draw(encoding, array)
    encoding:setFragmentTexture(0, mipped)
    encoding:setFragmentTexture(1, array)
    encoding:setFragmentTexture(2, cube)
    encoding:setFragmentTexture(3, volume)
    encoding:setFragmentSamplerState(0, sampler)
    encoding:drawPrimitives("triangle", 0, 3)
end
assert(metal.render(sample, 1, 1, function(encoding) draw(encoding, layers) end):readPixels() == white)
reject(function()
    metal.render(sample, 1, 1, function(encoding) draw(encoding, layerView) end)
end, "dimensionality mismatch")
reject(function()
    metal.renderInto(sample, mipView, function(encoding) draw(encoding, layers) end)
end, "cannot sample")

local computeSource = [=[
#include <metal_stdlib>
using namespace metal;
kernel void copyLayer(texture2d_array<float, access::read> layers [[texture(0)]],
                      texture2d<float, access::write> output [[texture(1)]],
                      uint2 position [[thread_position_in_grid]]) {
    output.write(layers.read(position, 2), position);
}
]=]
local kernel = metal.makeComputePipelineState(computeSource, "copyLayer")
local output = metal.makeTextureDescriptor{width = 2, height = 2, shaderWrite = true}
metal.compute2D(kernel, 2, 2, {}, {[0] = layers, [1] = output})
assert(output:readPixels() == blue:rep(4))
