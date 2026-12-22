-- Loaded by the live canvas tests as well as by the standalone Lua interpreter.
local standalone = metal == nil
if standalone then metal = require("metal") end
local source = [=[
#include <metal_stdlib>
using namespace metal;
vertex float4 plane(uint i [[vertex_id]], constant float& distance [[buffer(0)]]) {
    constexpr float2 corners[] = {float2(-1,-1), float2(3,-1), float2(-1,3)};
    return float4(corners[i], distance/8, 1);
}
struct Pair { float4 color [[color(0)]]; float4 surface [[color(1)]]; };
fragment Pair record(constant float& distance [[buffer(0)]]) {
    bool front = distance == 2;
    return {front ? float4(1,1,0,1) : float4(0,0,1,1),
            float4(front ? float3(0,0,-1) : float3(-1,0,0), distance)};
}
fragment float4 light(float4 position [[position]], texture2d<float> colors [[texture(0)]],
                      texture2d<float> surfaces [[texture(1)]], constant float& lampX [[buffer(0)]]) {
    uint2 pixel = uint2(position.xy);
    float4 surface = surfaces.read(pixel);
    float3 delta = float3(lampX-position.x, 5.5-position.y, 1.0-surface.w);
    float energy = max(dot(surface.xyz, normalize(delta)), 0.0) / (1.0 + dot(delta, delta));
    return float4(colors.read(pixel).rgb * (0.1 + 1.8*energy), 1);
}
]=]
local width, height = 17, 11
local color = metal.makeRenderTexture(width, height, "bgra8Unorm")
local surface = metal.makeRenderTexture(width, height, "rgba16Float")
local options = {colorFormats={"bgra8Unorm", "rgba16Float"}, depth="less"}
local pipeline = metal.makeRenderPipelineState(source, "plane", "record", options)
local other = metal.makeRenderPipelineState(source, "plane", "record", options)
local lighting = metal.makeRenderPipelineState(source, "plane", "light")
local noop = function() end

function recordGeometry(reverse)
    local targets = {color, surface}
    local result = metal.renderInto(pipeline, targets, function(e)
        targets[1], targets[2] = nil, nil
        local function layer(distance)
            local data = string.pack("<f", distance)
            e:setVertexBytes(0, data)
            e:setFragmentBytes(0, data)
            if distance == 2 then e:setScissorRect(0, 3, width, 5)
            else e:setScissorRect(0, 0, width, height) end
            e:drawPrimitives("triangle", 0, 3)
        end
        layer(reverse and 2 or 6)
        e:setRenderPipelineState(other)
        layer(reverse and 6 or 2)
    end, "clear")
    assert(result == targets)
end

local baselineColor, baselineSurface
function checkGeometry()
    local a, b = color:readPixels(), surface:readPixels()
    assert(#a == width*height*4 and #b == width*height*8)
    for y = 0, height-1 do
        local front = y >= 3 and y < 8
        local rgba = front and string.char(0,255,255,255) or string.char(255,0,0,255)
        -- IEEE binary16 encodings for the exact signed normals and camera depths.
        local normal = front and string.pack("<I2I2I2I2",0,0,0xbc00,0x4000)
                             or string.pack("<I2I2I2I2",0xbc00,0,0,0x4600)
        assert(a:sub(y*width*4+1, (y+1)*width*4) == rgba:rep(width))
        assert(b:sub(y*width*8+1, (y+1)*width*8) == normal:rep(width))
    end
    if baselineColor then assert(a == baselineColor and b == baselineSurface) end
    baselineColor, baselineSurface = a, b
end

function lightGeometry(left, live)
    local function draw(e)
        e:setVertexBytes(0, string.pack("<f", 0))
        e:setFragmentBytes(0, string.pack("<f", left and 4.5 or 12.5))
        e:setFragmentTexture(0, color)
        e:setFragmentTexture(1, surface)
        e:drawPrimitives("triangle", 0, 3)
    end
    if live then metal.present(lighting, draw)
    else return metal.render(lighting, width, height, draw):readPixels() end
end

function clearGeometry()
    metal.renderInto(pipeline, {color, surface}, noop, "clear")
end

-- Exercise live-frame ownership even when the caller clears its target list during encoding.
local weakTargets = setmetatable({}, {__mode="v"})
function clearTemporaryTargets()
    local targets = {metal.makeRenderTexture(width, height, "bgra8Unorm"),
                     metal.makeRenderTexture(width, height, "rgba16Float")}
    weakTargets[1], weakTargets[2] = targets[1], targets[2]
    metal.renderInto(pipeline, targets, function()
        targets[1], targets[2] = nil, nil
    end, "clear")
end

function checkTargetPins(pinned)
    -- A request for the whole 256 MiB texture budget triggers a full collection before it fails.
    assert(not pcall(metal.makeTextureDescriptor, {type="2dArray", width=2048, height=2048, arrayLength=16}))
    assert((weakTargets[1] ~= nil) == pinned and (weakTargets[2] ~= nil) == pinned)
end

function validateTargets()
    local small = metal.makeRenderTexture(width, height-1, "rgba16Float")
    local function rejects(targets) assert(not pcall(metal.renderInto, pipeline, targets, noop)) end
    rejects({color}); rejects({surface, color}); rejects({color, small})
    rejects({color, surface, color}); rejects({[1]=color, [3]=surface})
    assert(not pcall(metal.render, pipeline, width, height, noop))
    assert(not pcall(metal.makeRenderTexture, width, height, "rgba32Float"))
    local same = metal.makeRenderPipelineState(source, "plane", "record", {colorFormats={"bgra8Unorm","bgra8Unorm"}})
    assert(not pcall(metal.renderInto, same, {color, color}, noop))
    metal.renderInto(pipeline, {color, surface}, function(e)
        assert(not pcall(e.setRenderPipelineState, e, same))
        assert(not pcall(e.setRenderPipelineState, e, lighting))
        assert(not pcall(e.setVertexTexture, e, 0, surface))
        assert(not pcall(e.setFragmentTexture, e, 1, color))
    end)
    local texel = string.pack("<I2I2I2I2",0x3c00,0x4000,0x4200,0x4400)
    small:writeRegion(width-1, height-2, 1, 1, texel)
    assert(small:readPixels():sub(-8) == texel)
    assert(not pcall(small.writeRegion, small, 0, 0, 1, 1, "1234"))
end

if standalone then
    validateTargets()
    recordGeometry(false); checkGeometry()
    local left = lightGeometry(true)
    recordGeometry(true); checkGeometry()
    metal.renderInto(pipeline, {color, surface}, noop, "load")
    local right = lightGeometry(false)
    checkGeometry()
    for _, x in ipairs{4, 12} do
        local red = (5*width+x)*4 + 3
        assert(left:byte(red) == (x == 4 and 255 or 26))
        assert(right:byte(red) == (x == 12 and 255 or 26))
    end
end
