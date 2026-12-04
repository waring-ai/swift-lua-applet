-- Run directly in stock Lua, or append to the example in the embedded test.
local standalone = metal == nil
if standalone then
    metal = require("metal")
    if not metal.supportsRaytracing() then print("Metal ray tracing unavailable"); return end
    local path = arg[0]:gsub("Tests/KineticMirror.lua$", "Examples/KineticMirror.lua")
    local file = assert(io.open(path))
    local code = file:read("*a")
    file:close()
    local loadExample = assert(load(code .. "\nreturn scene,ring,pose,translate,reflect,draw,display,trace"))
    scene,ring,pose,translate,reflect,draw,display,trace = loadExample()
end

function kineticFrame(time)
    if time then metal.refitInstances(scene,pose(time)) end
    reflect(320,320,1)
    metal.present(display,draw)
end

function kineticPixels(time, size)
    if time then metal.refitInstances(scene,pose(time)) end
    reflect(320,320,1)
    return metal.render(display,size,size,draw):readPixels()
end

function kineticHex(time, size)
    local pixels = kineticPixels(time,size)
    return (pixels:gsub(".",function(c) return string.format("%02x",c:byte()) end))
end

local function checkInstanceInputs()
    local make = metal.makeInstanceAccelerationStructure
    local identity = translate(0,0,0)
    local bad = { "",identity:sub(2),translate(math.huge,0,0),translate(0/0,0,0),string.rep("\0",48) }
    for _, transform in ipairs(bad) do
        assert(not pcall(make,{ring},transform))
        assert(not pcall(metal.refitInstances,scene,identity..transform))
    end
    for _, meshes in ipairs({{}, {scene}, {ring,9}, {[2]=ring}, {ring,extra=ring}}) do
        assert(not pcall(make,meshes,identity))
    end
    assert(not pcall(metal.refitInstances,ring,identity))
    local target = metal.makeComputeTexture(1,1,"bgra8Unorm",string.rep("\0",4))
    assert(not pcall(metal.compute2D,trace,1,1,{[0]=ring,[1]=string.pack("<f",1)},{[0]=target}))
end

local function checkAffineInstances()
    -- A ray down +Z hits the second mesh only after its local YZ face rotates into XY.
    local pack = "<fffffffff"
    local away = metal.makeTriangleAccelerationStructure(string.pack(pack, 5,-1,0, 7,-1,0, 6,1,0))
    local upright = metal.makeTriangleAccelerationStructure(string.pack(pack, 0,-1,-1, 0,-1,1, 0,1,0))
    local offset = translate(0,0,2)
    local rotate = string.pack("<ffffffffffff", 0,0,-1, 0,1,0, 1,0,0, 0,0,2)
    local meshes = {away,upright,away}
    local testScene = metal.makeInstanceAccelerationStructure(meshes,offset..offset..offset)
    local kernel = metal.makeComputePipelineState([=[
        #include <metal_stdlib>
        #include <metal_raytracing>
        using namespace metal;
        using namespace metal::raytracing;
        kernel void probe(instance_acceleration_structure scene [[buffer(0)]],
                          texture2d<float,access::write> image [[texture(0)]]) {
            intersector<triangle_data,instancing> tracer;
            auto hit = tracer.intersect(ray(float3(0),float3(0,0,1),0.001,10.0),scene,0xff);
            float red = hit.type == intersection_type::triangle ? (hit.instance_id+1)/255.0 : 0.0;
            image.write(float4(red,0,0,1),uint2(0));
        }
    ]=],"probe")
    local output = metal.makeComputeTexture(1,1,"bgra8Unorm",string.rep("\0",4))
    local function hitID()
        metal.compute(kernel,1,{[0]=testScene},{[0]=output})
        return output:readPixels():byte(3)
    end
    assert(hitID() == 0)
    metal.refitInstances(testScene,offset..rotate..offset)
    assert(hitID() == 2, "expected the rotated second mesh")
    metal.refitInstances(testScene,offset..offset..translate(-6,0,1))
    assert(hitID() == 3, "expected the third instance of the first mesh")
end

if standalone then
    checkInstanceInputs()
    checkAffineInstances()
    local near = kineticPixels(0,1)
    local b,g,r,a = near:byte(1,4)
    assert(r > g and g > b and a == 255, "expected copper at the crossing")
    local far = kineticPixels(math.pi/2,1)
    b,g,r,a = far:byte(1,4)
    assert(g > r*2 and b > r*2 and a == 255, "expected teal after copper moves aside")
    assert(near == kineticPixels(0,1))

    local other = assert(package.loadlib(assert(package.searchpath("metal",package.cpath)),"luaopen_metal"))()
    assert(not pcall(other.makeInstanceAccelerationStructure,{ring},translate(0,0,0)))
    assert(not pcall(other.refitInstances,scene,pose(0)))
    local vertices = string.pack("<fffffffff", -1,-1,0, 1,-1,0, 0,1,0)
    local mesh = other.makeTriangleAccelerationStructure(vertices)
    local handles = {mesh,mesh}
    local retained = other.makeInstanceAccelerationStructure(handles,pose(0))
    handles[1],handles[2],mesh = nil,nil,nil
    collectgarbage()
    other.refitInstances(retained,pose(1))

    local held, page = {}, string.rep("\0",4096)
    for i = 1,7 do held[i] = other.makeBuffer(string.rep(page,1024)) end
    -- Fill the remaining quota, then free enough space for descriptor and scratch allocations.
    while true do
        local ok, buffer = pcall(other.makeBuffer,page)
        if not ok then break end
        held[#held+1] = buffer
    end
    local ok, err = pcall(other.refitInstances,retained,pose(0))
    assert(not ok and err:match("buffer limit"))
    held[1] = nil
    other.refitInstances(retained,pose(0))
    print("Kinetic mirror passed overlap, reveal, repeat pose, input, ownership, retention and refit-budget checks")
end
