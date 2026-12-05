local standalone = metal == nil
if standalone then metal = require("metal") end

local source = [=[
#include <metal_stdlib>
using namespace metal;
kernel void idle() {}
kernel void produce(device uint *counts [[buffer(0)]], constant uint2& groups [[buffer(1)]]) {
    counts[1] = groups.x;
    counts[2] = groups.y;
}
kernel void mark(texture2d<float, access::write> output [[texture(0)]], uint2 p [[thread_position_in_grid]]) {
    output.write(float4(1,0,0,1),p);
}
vertex float4 triangle(uint i [[vertex_id]]) {
    constexpr float2 corners[] = {{-1,-1},{3,-1},{-1,3}};
    return float4(corners[i],0,1);
}
fragment float4 pixel(float4 p [[position]], texture2d<float> output [[texture(0)]]) {
    return output.read(uint2(p.xy));
}
]=]
local idle = metal.makeComputePipelineState(source,"idle")
local producer = metal.makeComputePipelineState(source,"produce")
local mark = metal.makeComputePipelineState(source,"mark")
local display = metal.makeRenderPipelineState(source,"triangle","pixel")
local counts = metal.makeComputeBuffer(string.rep("\0",12))
local width,height = 17,11
local blank = string.rep("\0",width*height*4)
local red = string.char(0,0,255,255)
local output = metal.makeComputeTexture(width,height,"bgra8Unorm",blank)
local binding = {[0]=output}

local function selectGroups(x,y)
    metal.compute(producer,1,{[0]=counts,[1]=string.pack("<I4I4",x,y)})
end

local function markGroups()
    metal.computeIndirect2D(mark,counts,{3,2},{4,3},{},binding,4)
end

local function expectImage(w,h)
    local row = red:rep(w)..string.rep("\0",(width-w)*4)
    assert(output:readPixels() == row:rep(h)..string.rep("\0",(height-h)*width*4))
end

local function overBudget(fn)
    local ok,err = pcall(fn)
    assert(not ok and tostring(err):find("thread budget",1,true),tostring(err))
end

function fullImageOffscreen()
    for _,v in ipairs({{0,7,0,0},{9,0,0,0},{1,0xffffffff,4,6},{0xffffffff,1,12,3},{3,2,12,6}}) do
        output:writeRegion(0,0,width,height,blank)
        selectGroups(v[1],v[2])
        markGroups()
        expectImage(v[3],v[4])
    end

    for _,offset in ipairs({-4,2,8,math.maxinteger}) do
        assert(not pcall(metal.computeIndirect2D,mark,counts,{1,1},{1,1},{},binding,offset))
    end
    for _,bad in ipairs({{0,1},{1,-1},{math.maxinteger,2},{1},{1,2,3}}) do
        assert(not pcall(metal.computeIndirect2D,mark,counts,bad,{1,1},{},binding))
        assert(not pcall(metal.computeIndirect2D,mark,counts,{1,1},bad,{},binding))
    end
    assert(not pcall(metal.computeIndirect2D,mark,counts,{5,1},{4,1},{},binding))
    assert(not pcall(metal.computeIndirect2D,mark,counts,{1,4},{1,3},{},binding))
    assert(not pcall(metal.computeIndirect2D,idle,counts,{257,256},{8,8},{}))
    assert(not pcall(metal.compute2D,idle,2048,2049,{}))

    -- Reserve the declared maximum even when the GPU selects an empty grid. A second
    -- encode scope on the same command sees the remaining budget down to the last thread.
    selectGroups(0,0)
    local queue = metal.newCommandQueue()
    local command = queue:commandBuffer()
    command:encode(function()
        metal.computeIndirect2D(idle,counts,{256,192},{8,8},{},nil,4)
    end)
    command:encode(function()
        overBudget(function() metal.compute2D(idle,1024,1025,{}) end)
        metal.compute2D(idle,1024,1024,{})
        overBudget(function() metal.compute(idle,1,{}) end)
    end)
    command:commit()
    assert(command:waitUntilCompleted())

    -- An uncaught failure invalidates the entire command, including an earlier write.
    output:writeRegion(0,0,width,height,blank)
    local failed = queue:commandBuffer()
    failed:encode(function() metal.compute2D(mark,width,height,{},binding) end)
    overBudget(function()
        failed:encode(function() metal.compute2D(idle,2048,2048,{}) end)
    end)
    assert(not pcall(function() failed:commit() end))
    expectImage(0,0)
end

function fullImageFrame()
    -- The empty indirect dispatch consumes its maximum, alongside the direct grids and producer.
    -- A rejected dispatch consumes no quota. The subsequent live frame starts with the entire budget again.
    metal.compute2D(idle,2048,2047,{})
    selectGroups(0,0)
    metal.computeIndirect2D(idle,counts,{2,2},{16,16},{},nil,4)
    overBudget(function() metal.compute2D(idle,32,32,{}) end)
    metal.compute2D(mark,width,height,{},binding)
    metal.present(display,function(e)
        e:setFragmentTexture(0,output)
        e:drawPrimitives("triangle",0,3)
    end)
end

if standalone then
    fullImageOffscreen()
    print("Full-image compute passed")
end
