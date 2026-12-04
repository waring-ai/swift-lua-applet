-- Stock Lua loads the applet. The embedded test appends this fixture to its source.
local standalone = metal == nil
if standalone then
    metal = require("metal")
    if not metal.supportsRaytracing() then print("Metal ray tracing unavailable"); return end
    local path = arg[0]:gsub("Tests/Billiards.lua$", "Examples/Billiards.lua")
    local file = assert(io.open(path))
    local code = file:read("*a")
    file:close()
    source, scene, ball, trace, update, display, draw = assert(load(code ..
        "\nreturn source, scene, ball, trace, update, display, draw"))()
end

local probeSource = source .. [=[
kernel void probe(instance_acceleration_structure scene [[buffer(0)]], HitTable table [[buffer(2)]],
                  constant float2& xy [[buffer(1)]], texture2d<float, access::write> out [[texture(0)]]) {
    intersector<triangle_data,instancing> tracer;
    auto hit = tracer.intersect(ray(float3(xy,2),float3(0,0,-1),0.001,8),scene,0xff,table);
    uint t = uint(round(hit.distance * 8192.0));
    out.write(float4(float(hit.instance_id),float(t>>8),float(t&255),255)/255.0,uint2(0));
}
]=]
local probe = metal.makeComputePipelineState(probeSource,"probe","unitSphere")
local output = metal.makeComputeTexture(1,1,"bgra8Unorm",string.rep("\0",4))
local function checkRay(x,y,id,distance)
    metal.compute(probe,1,{[0]=scene,[1]=string.pack("<ff",x,y)},{[0]=output})
    local lo,hi,actual = output:readPixels():byte(1,3)
    assert(actual == id, "unexpected instance at probe ray")
    assert(math.abs((hi*256+lo)/8192-distance) < 0.0003,"unexpected intersection distance")
end

function billiardsPixels(time)
    update(time,65,65)
    local x = -0.5*math.cos(time)
    -- Same Y, both rays inside the box. Only the second crosses the sphere.
    checkRay(x+0.17,0.15,0,2)
    checkRay(x+0.15,0.15,1,2-0.22-math.sqrt(0.22^2-2*0.15^2))
    checkRay(-x,0,0,2)
    return metal.render(display,65,65,draw):readPixels()
end

function billiardsHex(time)
    return (billiardsPixels(time):gsub(".",function(c) return string.format("%02x",c:byte()) end))
end

if standalone then
    local first,second = billiardsPixels(0),billiardsPixels(math.pi)
    assert(first ~= second and first == billiardsPixels(0))
    if arg[1] then
        local file = assert(io.open(arg[1],"wb"))
        file:write(first,second)
        file:close()
    end
    local pack = string.pack
    assert(not pcall(metal.makeBoundingBoxAccelerationStructure,""))
    assert(not pcall(metal.makeBoundingBoxAccelerationStructure,pack("<ffffff",2,0,0,1,1,1)))
    assert(not pcall(metal.makeBoundingBoxAccelerationStructure,pack("<ffffff",0,0,0,1,1,0/0)))
    assert(not pcall(metal.refitTriangles,ball))
    assert(not pcall(metal.makeComputePipelineState,probeSource,"probe","absent"))
    assert(not pcall(metal.makeComputePipelineState,probeSource,"probe","probe"))
    assert(not pcall(metal.makeComputePipelineState,probeSource,"probe"))
    assert(not pcall(metal.compute,probe,1,{[0]=scene,[1]=pack("<ff",0,0),[2]=ball},{[0]=output}))
    -- Trace two primitives directly, with different centers selected by primitive_id.
    local directSource = [=[
        #include <metal_stdlib>
        #include <metal_raytracing>
        using namespace metal;
        using namespace metal::raytracing;
        struct Result { bool accept [[accept_intersection]]; float t [[distance]]; };
        [[intersection(bounding_box)]]
        Result disk(float3 origin [[origin]], float3 dir [[direction]], uint id [[primitive_id]],
                    float nearT [[min_distance]], float farT [[max_distance]]) {
            float t = -origin.z/dir.z;
            float2 p = (origin+t*dir).xy-float2(float(id)*3.0,0);
            return {t>=nearT && t<=farT && dot(p,p)<=1.0,t};
        }
        kernel void direct(primitive_acceleration_structure geometry [[buffer(0)]],
                           intersection_function_table<> table [[buffer(3)]],
                           texture2d<float, access::write> image [[texture(0)]]) {
            intersector<> tracer;
            auto hit = tracer.intersect(ray(float3(3,0,2),float3(0,0,-1),0.01,8),geometry,table);
            image.write(float4(hit.type==intersection_type::bounding_box && hit.primitive_id==1,0,0,1),uint2(0));
        }
    ]=]
    local bounds = pack("<ffffff",-1,-1,-0.01,1,1,0.01)..pack("<ffffff",2,-1,-0.01,4,1,0.01)
    local disks = metal.makeBoundingBoxAccelerationStructure(bounds)
    local direct = metal.makeComputePipelineState(directSource,"direct","disk")
    metal.compute(direct,1,{[0]=disks},{[0]=output})
    assert(output:readPixels():byte(3) == 255, "expected the second procedural primitive")
    local plain = metal.makeComputePipelineState([=[
        #include <metal_stdlib>
        #include <metal_raytracing>
        using namespace metal;
        using namespace metal::raytracing;
        kernel void plain(instance_acceleration_structure s [[buffer(0)]],
                          texture2d<float,access::write> image [[texture(0)]]) {
            intersector<triangle_data,instancing> tracer;
            auto hit = tracer.intersect(ray(float3(0,0,2),float3(0,0,-1),0.01,8),s,0xff);
            image.write(float4(hit.distance),uint2(0));
        }
    ]=],"plain")
    assert(not pcall(metal.compute,plain,1,{[0]=scene},{[0]=output}))
    local other = assert(package.loadlib(assert(package.searchpath("metal",package.cpath)),"luaopen_metal"))()
    assert(not pcall(other.makeInstanceAccelerationStructure,{ball},pack("<ffffffffffff",1,0,0,0,1,0,0,0,1,0,0,0)))
    print("Billiards passed mixed geometry, hit distances, silhouette, movement and validation checks")
end
