local standalone = metal == nil
if standalone then metal = require("metal") end

local width, height = 4, 2
local source = [=[
#include <metal_stdlib>
using namespace metal;
kernel void verify(const device uint *input [[buffer(0)]], texture2d<float, access::write> output [[texture(0)]],
                   uint2 pos [[thread_position_in_grid]]) {
    uint expected = pos.x < 2 ? 0x44444444 : 0x11223344;
    bool matchesInput = input[pos.y * 64 + pos.x] == expected;
    output.write(matchesInput ? float4(1, 0, 0, 1) : float4(0, 1, 0, 1), pos);
}
vertex float4 triangle(uint i [[vertex_id]]) {
    constexpr float2 corners[] = {float2(-1, -1), float2(3, -1), float2(-1, 3)};
    return float4(corners[i], 0, 1);
}
fragment float4 color(float4 position [[position]], texture2d<float> input [[texture(0)]]) {
    return input.read(uint2(position.xy));
}
]=]
local compute = metal.makeComputePipelineState(source, "verify")
local pipeline = metal.makeRenderPipelineState(source, "triangle", "color")
local input = metal.makeBuffer(string.pack("<I4", 0x11223344):rep(2))
local upload = metal.makeComputeBuffer(("\0"):rep(256 * height))
local readback = metal.makeComputeBuffer(("\0"):rep(256 * height))
local inputTexture = metal.makeRenderTexture(width, height, "bgra8Unorm")
local copiedTexture = metal.makeRenderTexture(width, height, "bgra8Unorm")
local output = metal.makeComputeTexture(width, height, "bgra8Unorm", ("\0"):rep(width * height * 4))
local rendered = metal.makeRenderTexture(width, height, "bgra8Unorm")
local final = metal.makeRenderTexture(width, height, "bgra8Unorm")
local uploadFence = metal.newFence()
local computeFence = metal.newFence()
local fence = metal.newFence()
local event = metal.newSharedEvent()

local function draw(encoder)
    encoder:waitForFence(computeFence)
    encoder:setFragmentTexture(0, output)
    encoder:drawPrimitives("triangle", 0, 3)
    encoder:updateFence(fence)
end

local function passes(command)
    command:blit(function(blit)
        blit:fillBuffer(upload, 0, 256 * height, 0x44)
        for row = 0, height - 1 do blit:copyBuffer(input, 0, upload, row * 256 + 8, 8) end
        blit:copyBufferToTexture(upload, inputTexture)
        blit:copyTexture(inputTexture, copiedTexture)
        blit:copyTextureToBuffer(copiedTexture, readback)
        blit:updateFence(uploadFence)
    end)
    metal.compute2D(compute, width, height, {[0] = readback}, {[0] = output},
                    {waitForFence = uploadFence, updateFence = computeFence})
    metal.renderInto(pipeline, rendered, draw, "clear")
    command:blit(function(blit)
        blit:waitForFence(fence)
        blit:copyTexture(rendered, final)
    end)
end

local function rejected(action, needle)
    local ok, err = pcall(action)
    assert(not ok and tostring(err):find(needle, 1, true), tostring(err))
end

function commandSubmissionOffscreen()
    local queue = metal.newCommandQueue()
    local command = queue:commandBuffer()
    local escaped
    command:encode(function(recording)
        passes(recording)
        recording:signalEvent(event, 1)
        recording:waitForEvent(event, 1)
        rejected(function() recording:waitForEvent(event, 2) end, "event wait requires")
        recording:blit(function(blit) escaped = blit end)
    end)
    rejected(function() escaped:fillBuffer(upload, 0, 4, 0) end, "encoder has ended")
    assert(command:status() == "notEnqueued")
    command:commit()
    local consumer = metal.newCommandQueue():commandBuffer()
    consumer:encode(function(recording) recording:waitForEvent(event, 1) end)
    consumer:commit()
    assert(consumer:waitUntilCompleted())
    assert(event:waitUntilSignaled(1, 1000))
    assert(command:waitUntilCompleted())
    assert(command:status() == "completed")
    assert(event:signaledValue() == 1)
    assert(final:readPixels() == string.char(0, 0, 255, 255):rep(width * height))
    rejected(function() command:commit() end, "expected an open")

    local bad = queue:commandBuffer()
    rejected(function()
        bad:encode(function(recording)
            pcall(function()
                recording:blit(function(blit) blit:waitForFence(fence) end)
            end)
        end)
    end, "Metal command recording failed")
    rejected(function() bad:commit() end, "expected an open")
    bad:discard()

    local dropped = queue:commandBuffer()
    dropped:encode(function(recording) recording:signalEvent(event, 2) end)
    dropped:discard()
    assert(dropped:status() == "discarded")
    assert(not event:waitUntilSignaled(2, 0))

    local descriptor = {type = "3d", width = 2, height = 2, depth = 3}
    local sourceVolume = metal.makeTextureDescriptor(descriptor)
    local middleVolume = metal.makeTextureDescriptor(descriptor)
    local resultVolume = metal.makeTextureDescriptor(descriptor)
    local colors = {string.char(0, 0, 255, 255), string.char(0, 255, 0, 255), string.char(255, 0, 0, 255)}
    local slabs = {}
    for z, color in ipairs(colors) do
        slabs[z] = (color:rep(2) .. ("\0"):rep(248)):rep(2)
    end
    local volumeInput = metal.makeBuffer(table.concat(slabs))
    local volumeBuffer = metal.makeComputeBuffer(("\0"):rep(256 + 2 * 768))
    local volume = queue:commandBuffer()
    volume:encode(function(recording)
        recording:blit(function(blit)
            blit:copyBufferToTexture(volumeInput, sourceVolume)
            blit:copyTexture(sourceVolume, middleVolume, {z = 1}, nil, 2, 2, 2)
            blit:copyTextureToBuffer(middleVolume, volumeBuffer, nil, 256, 256, 2, 2, 2, 768)
            blit:copyBufferToTexture(volumeBuffer, resultVolume, {z = 1}, 256, 256, 2, 2, 2, 768)
        end)
    end)
    volume:commit()
    assert(volume:waitUntilCompleted())
    assert(resultVolume:readPixels{z = 1, depth = 2} == colors[2]:rep(4) .. colors[3]:rep(4))
end

local oldFrame
function commandSubmissionFrame()
    local frame = metal.frameCommandBuffer()
    if oldFrame then
        rejected(function() oldFrame:blit(function() end) end, "outside its recording scope")
    end
    oldFrame = frame
    passes(frame)
    metal.present(pipeline, function(encoder)
        encoder:setFragmentTexture(0, final)
        encoder:drawPrimitives("triangle", 0, 3)
    end)
end

if standalone then
    commandSubmissionOffscreen()
    print("Command submission passed")
end
