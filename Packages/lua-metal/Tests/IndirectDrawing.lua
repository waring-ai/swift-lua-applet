local standalone = metal == nil
if standalone then metal = require("metal") end

local source = [=[
#include <metal_stdlib>
using namespace metal;
kernel void selectVisible(device const float* positions [[buffer(0)]], device float* visible [[buffer(1)]],
                          device uint* counts [[buffer(2)]], constant uint& mode [[buffer(3)]]) {
    uint count = 0;
    for (uint i = 0; i < 4; ++i) {
        float x = positions[i];
        if (abs(x) < 1 && mode != 0) visible[count++] = x;
    }
    counts[0] = 0;
    counts[1] = mode == 2 ? 0xffffffffu : count;
}
struct V { float2 p [[attribute(0)]]; float x [[attribute(1)]]; };
vertex float4 project(V v [[stage_in]]) { return float4(v.p + float2(v.x,0),0,1); }
fragment float4 white() { return float4(1); }
]=]
local cull = metal.makeComputePipelineState(source, "selectVisible")
local pipe = metal.makeRenderPipelineState(source, "project", "white", {
    vertexLayout = {stride=8, attributes={{format="float2"}}},
    instanceLayout = {stride=4, attributes={{format="float"}}}
})
local mesh = metal.makeBuffer(string.pack("<ffffffff", 99,99, -0.24,-0.5, 0.24,-0.5, 0,0.65))
local candidates = metal.makeBuffer(string.pack("<ffff", 2,-0.5,-2,0.5))
local expected = metal.makeBuffer(string.pack("<ff", -0.5,0.5))
local visible = metal.makeComputeBuffer(string.rep("\0",8))
local counts = metal.makeComputeBuffer(string.rep("\0",8))
local draw = metal.makeIndirectDraw(1,3,2)
local function bind(e, instances)
    e:setVertexBuffer(0, mesh)
    e:setVertexBuffer(1, instances)
end

function classify(mode)
    metal.compute(cull, 1, {[0]=candidates, [1]=visible, [2]=counts, [3]=string.pack("<I4",mode)})
    metal.updateIndirectDraw(draw, counts, 4)
end

function drawFixture(direct, populated, live)
    local function encode(e)
        bind(e, direct and expected or visible)
        if not direct then e:drawPrimitivesIndirect("triangle", draw)
        elseif populated then e:drawPrimitives("triangle", 1, 3, 2) end
    end
    if live then metal.present(pipe, encode)
    else return metal.render(pipe,16,8,encode):readPixels() end
end

function validateBounds()
    assert(not pcall(metal.makeIndirectDraw,0,65535,5))
    assert(not pcall(metal.makeIndirectDraw,0,0,1))
    for _, offset in ipairs({-4,2,8}) do assert(not pcall(metal.updateIndirectDraw,draw,counts,offset)) end
    assert(not pcall(metal.updateIndirectDraw,draw,expected))
    assert(not pcall(metal.updateIndirectDraw,draw,metal.makeComputeBuffer("abc")))
    metal.render(pipe,16,8,function(e)
        bind(e, expected)
        assert(not pcall(metal.updateIndirectDraw,draw,counts))
        assert(not pcall(e.drawPrimitivesIndirect,e,"triangle",metal.makeIndirectDraw(2,3,2)))
        assert(not pcall(e.drawPrimitivesIndirect,e,"triangle",metal.makeIndirectDraw(1,3,3)))
    end)
    local plain = metal.makeRenderPipelineState([=[
        #include <metal_stdlib>
        using namespace metal;
        vertex float4 v(uint i [[vertex_id]]) { return float4(0); }
        fragment float4 f() { return float4(1); }
    ]=],"v","f")
    local full = metal.makeIndirectDraw(0,1,262144)
    metal.render(plain,1,1,function(e)
        e:drawPrimitivesIndirect("point",full)
        assert(not pcall(e.drawPrimitives,e,"point",0,1))
    end)
end

if standalone then
    validateBounds()
    local empty, pair = drawFixture(true,false,false), drawFixture(true,true,false)
    assert(drawFixture(false,false,false) == empty)
    assert(pair:byte((4*16+4)*4+1) == 255 and pair:byte((4*16+12)*4+1) == 255 and empty ~= pair)
    for _, mode in ipairs({1,0,2,0}) do
        classify(mode)
        assert(drawFixture(false,false,false) == (mode == 0 and empty or pair))
    end
end
