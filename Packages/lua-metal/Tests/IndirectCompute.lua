local standalone = metal == nil
if standalone then metal = require("metal") end

local width, maxGroups, threadsPerGroup = 24, 3, 4
local source = [=[
#include <metal_stdlib>
using namespace metal;

kernel void countActive(device uint *counts [[buffer(0)]], constant uint& activeMask [[buffer(1)]]) {
    counts[0] = 0;
    counts[1] = activeMask == 0xffffffffu ? activeMask : popcount(activeMask);
}

kernel void clearOutput(texture2d<float, access::write> output [[texture(0)]],
                        uint index [[thread_position_in_grid]]) {
    output.write(float4(0, 0, 0, 1), uint2(index, 0));
}

kernel void markDispatched(texture2d<float, access::write> output [[texture(0)]],
                           uint index [[thread_position_in_grid]],
                           uint group [[threadgroup_position_in_grid]],
                           uint lane [[thread_position_in_threadgroup]],
                           uint groupWidth [[threads_per_threadgroup]]) {
    if (index >= output.get_width()) return;
    bool correctGroup = groupWidth == 4 && group == index / 4 && lane == index % 4;
    output.write(correctGroup ? float4(1, 0, 0, 1) : float4(0, 1, 0, 1), uint2(index, 0));
}

vertex float4 triangle(uint index [[vertex_id]]) {
    constexpr float2 corners[] = {float2(-1, -1), float2(3, -1), float2(-1, 3)};
    return float4(corners[index], 0, 1);
}

fragment float4 visualize(float4 position [[position]], texture2d<float> output [[texture(0)]]) {
    return output.read(uint2(position.xy));
}
]=]
local countActive = metal.makeComputePipelineState(source, "countActive")
local clearOutput = metal.makeComputePipelineState(source, "clearOutput")
local markDispatched = metal.makeComputePipelineState(source, "markDispatched")
local presentOutput = metal.makeRenderPipelineState(source, "triangle", "visualize")
local counts = metal.makeComputeBuffer(("\0"):rep(8))
-- Space beyond the maximum grid keeps a missing clamp observable without an out-of-bounds write.
local output = metal.makeComputeTexture(width, 1, "bgra8Unorm", ("\0"):rep(width * 4))

local function dispatch(activeMask, byteOffset)
    metal.compute(clearOutput, width, {}, {[0] = output})
    metal.compute(countActive, 1, {[0] = counts, [1] = string.pack("<I4", activeMask)})
    metal.computeIndirect(markDispatched, counts, maxGroups, threadsPerGroup, {}, {[0] = output}, byteOffset)
end

local function expectOutput(groups)
    local red = string.char(0, 0, 255, 255)
    local black = string.char(0, 0, 0, 255)
    local activeThreads = groups * threadsPerGroup
    assert(output:readPixels() == red:rep(activeThreads) .. black:rep(width - activeThreads),
           "incorrect indirect dispatch output for " .. groups .. " groups")
end

local function validateBounds()
    local tinyBuffer = metal.makeComputeBuffer("abc")
    local readOnlyBuffer = metal.makeBuffer(("\0"):rep(8))
    local smallWidth = maxGroups * threadsPerGroup - 1
    local smallOutput = metal.makeComputeTexture(smallWidth, 1, "bgra8Unorm", ("\0"):rep(smallWidth * 4))
    local textures = {[0] = output}
    for _, offset in ipairs({-4, 2, 8, math.maxinteger}) do
        assert(not pcall(metal.computeIndirect, markDispatched, counts, maxGroups, threadsPerGroup, {}, textures, offset))
    end
    for _, buffer in ipairs({tinyBuffer, readOnlyBuffer}) do
        assert(not pcall(metal.computeIndirect, markDispatched, buffer, maxGroups, threadsPerGroup, {}, textures))
    end
    for _, groups in ipairs({-1, 0, math.maxinteger}) do
        assert(not pcall(metal.computeIndirect, markDispatched, counts, groups, threadsPerGroup, {}, textures))
    end
    for _, threads in ipairs({-1, 0, 65536}) do
        assert(not pcall(metal.computeIndirect, markDispatched, counts, maxGroups, threads, {}, textures))
    end
    assert(not pcall(metal.computeIndirect, markDispatched, counts, maxGroups, threadsPerGroup, {},
                     {[0] = smallOutput}, 4))
end

function indirectComputeOffscreen()
    validateBounds()
    local cases = {{0, 0}, {0x15, 3}, {0x12, 2}, {0x1f, 3}, {0, 0}, {0xffffffff, 3}}
    for _, test in ipairs(cases) do
        local activeMask, expectedGroups = table.unpack(test)
        dispatch(activeMask, 4)
        expectOutput(expectedGroups)
    end

    local queue = metal.newCommandQueue()
    for _, test in ipairs(cases) do
        local activeMask, expectedGroups = table.unpack(test)
        local command = queue:commandBuffer()
        command:encode(function() dispatch(activeMask, 4) end)
        command:commit()
        assert(command:waitUntilCompleted())
        expectOutput(expectedGroups)
    end
    dispatch(0x15)
    expectOutput(0)

    -- Reserving the two indirect passes must be atomic when only one pass remains.
    local budget = queue:commandBuffer()
    budget:encode(function()
        for i = 1, 15 do
            metal.compute(countActive, 1, {[0] = counts, [1] = string.pack("<I4", 7)})
        end
        local ok, err = pcall(metal.computeIndirect, markDispatched, counts, maxGroups, threadsPerGroup,
                              {}, {[0] = output}, 4)
        assert(not ok and tostring(err):find("pass limit", 1, true))
        metal.compute(clearOutput, width, {}, {[0] = output})
    end)
    budget:commit()
    assert(budget:waitUntilCompleted())
    expectOutput(0)
end

function indirectComputeFrame(activeMask)
    dispatch(activeMask, 4)
    metal.present(presentOutput, function(encoder)
        encoder:setFragmentTexture(0, output)
        encoder:drawPrimitives("triangle", 0, 3)
    end)
end

if standalone then
    indirectComputeOffscreen()
    print("Indirect compute dispatch passed")
end
