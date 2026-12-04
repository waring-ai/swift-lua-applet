-- Live tests append this fixture to the mountain applet to share its actual mesh shader.
local terrainSource = source
local standalone = metal == nil
if standalone then
    metal = require("metal")
    if not metal.supportsMeshShaders() then print("Mesh shaders unavailable"); return end
    local path = arg[0]:gsub("Tests/MeshTerrain.lua$", "Examples/MountainTerrain.lua")
    local file = assert(io.open(path))
    local applet = file:read("*a")
    file:close()
    terrainSource = assert(load(applet .. "\nreturn source"))()
end

local maskShader = [=[
fragment float4 patchColor(Surface s [[stage_in]]) {
    return s.detail > 0.5 ? float4(1,0,0,1) : float4(0,0,1,1);
}
]=]
local patch = metal.makeMeshPipelineState(terrainSource .. maskShader,"terrain","patchColor",{depth="less"})
-- The indexed reference uses a uniform four-by-four grid all the way across both patches.
local vertexSource = terrainSource .. [=[
struct Sample { float2 xz [[attribute(0)]]; float tileX [[attribute(1)]]; };
vertex Surface indexed(Sample v [[stage_in]],constant Frame& f [[buffer(1)]]) {
    float3 p = float3(v.xz.x,heightAt(v.xz),v.xz.y);
    bool fine = distance(float2(v.tileX+4,12),f.camera.xz)<f.camera.w;
    return {project(p,f),p,float(fine)};
}
]=] .. maskShader
local reference = metal.makeRenderPipelineState(vertexSource,"indexed","patchColor",{
    depth="less", vertexLayout={stride=12,attributes={{format="float2"},{format="float",offset=8}}}
})

local positions, indices = {}, {}
for tile = 0,1 do
    local x = 8+tile*8
    for j = 0,4 do
        for i = 0,4 do positions[#positions+1]=string.pack("<fff",x+i*2,8+j*2,x) end
    end
    for j = 0,3 do
        for i = 0,3 do
            local a = tile*25+j*5+i
            indices[#indices+1]=string.pack("<I2I2I2I2I2I2",a,a+1,a+6,a,a+6,a+5)
        end
    end
end
local vertices = metal.makeBuffer(table.concat(positions))
local elements = metal.makeBuffer(table.concat(indices))
local function uniforms(x)
    return string.pack("<ffffffffffffffffffffi4i4i4i4", x,38,12,4, 1,0,0,0, 0,0,1,0, 0,-1,0,0,
        2.4,3.8,0,0, 1,1,2,0)
end

function terrainMask(indexed,x,live)
    local f = uniforms(x)
    local function draw(e)
        if indexed then
            e:setVertexBuffer(0,vertices)
            e:setVertexBytes(1,f)
            e:drawIndexedPrimitives("triangle",192,"uint16",elements)
        else
            e:setMeshBuffer(0,metal.makeBuffer(f))
            e:drawMeshThreadgroups(2,32)
        end
    end
    local pipeline = indexed and reference or patch
    if live then metal.present(pipeline,draw)
    else return metal.render(pipeline,96,64,draw):readPixels() end
end

local function checkMeshTextureBindings()
    local shader = [=[
    #include <metal_stdlib>
    using namespace metal;
    struct V { float4 position [[position]]; float4 color; };
    [[mesh]] void fill(mesh<V,void,3,1,topology::triangle> result, texture2d<float> tex [[texture(2)]],
                       sampler nearest [[sampler(3)]]) {
        constexpr float2 corners[] = {{-1,-1},{3,-1},{-1,3}};
        float4 color = tex.sample(nearest,float2(0.5),level(0));
        for (uint i=0; i<3; ++i) {
            result.set_vertex(i,V{float4(corners[i],0,1),color});
            result.set_index(i,i);
        }
        result.set_primitive_count(1);
    }
    fragment float4 pass(V v [[stage_in]]) { return v.color; }
    ]=]
    local pipeline = metal.makeMeshPipelineState(shader,"fill","pass")
    local pixel = string.char(17,89,235,255)
    local texture = metal.makeTexture(1,1,pixel)
    local sampler = metal.makeSamplerState("nearest")
    local result = metal.render(pipeline,2,2,function(e)
        assert(not pcall(e.drawMeshThreadgroups,e,1,1))
        e:setMeshTexture(2,texture)
        assert(not pcall(e.drawMeshThreadgroups,e,1,1))
        e:setMeshSamplerState(3,sampler)
        e:drawMeshThreadgroups(1,1)
    end)
    assert(result:readPixels() == pixel:rep(4))
end

function checkMeshLimits()
    checkMeshTextureBindings()
    assert(not pcall(metal.makeMeshPipelineState,vertexSource,"indexed","patchColor"))
    metal.render(reference,1,1,function(e)
        e:setVertexBytes(0,uniforms(15))
        assert(not pcall(e.drawMeshThreadgroups,e,1,32))
        e:setRenderPipelineState(patch)
        assert(not pcall(e.drawMeshThreadgroups,e,1,32)) -- vertex bytes cannot fill a mesh slot
        e:setMeshBytes(0,"1234")
        assert(not pcall(e.drawMeshThreadgroups,e,1,32))
        -- All patches are outside the view. Their worst-case cost still applies.
        local offscreen = uniforms(10000)
        e:setMeshBytes(0,offscreen)
        assert(not pcall(e.drawPrimitives,e,"triangle",0,3))
        for _,n in ipairs({0,-1,171,0x7fffffffffffffff}) do assert(not pcall(e.drawMeshThreadgroups,e,n,32)) end
        for _,n in ipairs({0,-1,65536}) do assert(not pcall(e.drawMeshThreadgroups,e,1,n)) end
        e:drawMeshThreadgroups(170,32)
        assert(not pcall(e.drawMeshThreadgroups,e,1,32))
    end)
end

if standalone then
    checkMeshLimits()
    for _,x in ipairs({15,17}) do
        local mask = terrainMask(false,x,false)
        assert(mask == terrainMask(true,x,false),"mesh and indexed terrain coverage differ")
        local west,east = (32*96+36)*4+1,(32*96+60)*4+1
        assert(mask:byte(west+(x==15 and 2 or 0))==255 and mask:byte(east+(x==15 and 0 or 2))==255)
    end
end
