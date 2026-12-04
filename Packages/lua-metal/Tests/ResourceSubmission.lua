local standalone = metal == nil
local metal = metal or require("metal")
local shader = [=[
#include <metal_stdlib>
using namespace metal;
struct Material {
    constant float4 *tint [[id(0)]];
    texture2d<float> image [[id(1)]];
    sampler filtering [[id(2)]];
};
float4 shade(constant Material& material) {
    return material.tint[0] * material.image.sample(material.filtering, float2(0.5),level(0));
}
kernel void surface(constant Material& material [[buffer(0)]],
                    texture2d<float,access::write> result [[texture(0)]], uint2 p [[thread_position_in_grid]]) {
    result.write(shade(material),p);
}
kernel void store(device float4 *data [[buffer(0)]], constant float4& param [[buffer(1)]]) {
    data[0] = param;
}
kernel void show(const device float4 *data [[buffer(0)]], texture2d<float,access::write> result [[texture(0)]]) {
    result.write(data[0],uint2(0));
}
vertex float4 cover(uint i [[vertex_id]]) {
    constexpr float2 corners[] = {float2(-1,-1),float2(3,-1),float2(-1,3)};
    return float4(corners[i],0,1);
}
fragment float4 paint(constant Material& material [[buffer(0)]]) { return shade(material); }
]=]
local compute = metal.makeComputePipelineState(shader,"surface")
local render = metal.makeRenderPipelineState(shader,"cover","paint")
local store = metal.makeComputePipelineState(shader,"store")
local show = metal.makeComputePipelineState(shader,"show")
local white,red,green = string.char(255,255,255,255),string.char(0,0,255,255),string.char(0,255,0,255)
local tint = metal.makeBuffer(string.pack("<ffff",1,0,0,1))
local image = metal.makeTexture(1,1,white)
local sampler = metal.makeSamplerState("nearest")
local members = {[0]=tint,[1]=image,[2]=sampler}
local computeArgs = metal.makeArgumentBuffer(compute,0,members)
local renderArgs = metal.makeArgumentBuffer(render,0,members,"fragment")
tint:write(0,string.pack("<ffff",0,1,0,1))
assert(not pcall(metal.makeArgumentBuffer,compute,0,{[0]=tint,[1]=image}))
local heap = metal.makeHeap(1024*1024)
local heapData = metal.makeHeapBuffer(heap,16)
local dest = metal.makeTextureDescriptor{width=1,height=1,heap=heap,shaderWrite=true}
assert(not pcall(metal.makeHeapBuffer,heap,4*1024*1024))
metal.compute(compute,1,{[0]=computeArgs},{[0]=dest})
assert(dest:readPixels()==red,"compute argument buffer should retain the original buffer version")
assert(metal.render(render,1,1,function(e)
    e:setFragmentArgumentBuffer(0,renderArgs)
    e:drawPrimitives("triangle",0,3)
end):readPixels()==red)
assert(not pcall(metal.compute,compute,1,{[0]=renderArgs},{[0]=dest}))
local argsWithDest = metal.makeArgumentBuffer(compute,0,{[0]=tint,[1]=dest,[2]=sampler})
assert(not pcall(metal.compute,compute,1,{[0]=argsWithDest},{[0]=dest}))
metal.compute(store,1,{[0]=heapData,[1]=string.pack("<ffff",0,1,0,1)})
metal.compute(show,1,{[0]=heapData},{[0]=dest})
assert(dest:readPixels()==green)
if metal.supportsMetal4() then
    local q = metal.makeMetal4CommandQueue()
    metal.submitMetal4(q,compute,1,1,1,{[0]=computeArgs},{[0]=dest})
    assert(dest:readPixels()==red,"Metal 4 argument table and residency")
    local toGreen = {store,1,1,1,{[0]=heapData,[1]=string.pack("<ffff",0,1,0,1)}}
    local draw = {show,1,1,1,{[0]=heapData},{[0]=dest}}
    assert(not pcall(metal.submitMetal4,q,{draw,{show,1,1,1,{}}}))
    assert(dest:readPixels()==red,"failed batches must discard earlier passes")
    metal.submitMetal4(q,{toGreen,draw})
    assert(dest:readPixels()==green,"Metal 4 heap data and texture output")
    if metal.supportsRaytracing() then
        local raySource = [=[
#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace metal::raytracing;

struct PlaneHit {
    bool accept [[accept_intersection]];
    float distance [[distance]];
};

[[intersection(bounding_box, triangle_data, instancing)]]
PlaneHit plane(float3 origin [[origin]], float3 direction [[direction]],
               float nearT [[min_distance]], float farT [[max_distance]]) {
    float distance = -origin.z / direction.z;
    return {distance >= nearT && distance <= farT, distance};
}

kernel void probe(instance_acceleration_structure scene [[buffer(0)]],
                  intersection_function_table<triangle_data, instancing> hits [[buffer(2)]],
                  texture2d<float, access::write> output [[texture(0)]],
                  uint2 pixel [[thread_position_in_grid]]) {
    intersector<triangle_data, instancing> tracer;
    ray camera(float3(2.0 * float(pixel.x) - 1.0, 0, 2), float3(0, 0, -1), 0.01, 8);
    auto hit = tracer.intersect(camera, scene, 0xff, hits);
    float4 color = float4(hit.type == intersection_type::triangle,
                          hit.type == intersection_type::bounding_box,
                          hit.type == intersection_type::none, 1);
    output.write(color, pixel);
}
]=]
        local triangle = metal.makeTriangleAccelerationStructure(
            string.pack("<fffffffff", -2,-1,0, 0,-1,0, -1,1,0)
        )
        local box = metal.makeBoundingBoxAccelerationStructure(
            string.pack("<ffffff", 0.5,-0.5,-0.1, 1.5,0.5,0.1)
        )
        local identity = string.pack("<ffffffffffff", 1,0,0, 0,1,0, 0,0,1, 0,0,0)
        local scene = metal.makeInstanceAccelerationStructure({triangle,box}, identity:rep(2))
        local probe = metal.makeComputePipelineState(raySource, "probe", "plane")
        local output = metal.makeTextureDescriptor{width=3,height=1,shaderWrite=true}
        local blue = string.char(255,0,0,255)
        local expected = red .. green .. blue
        metal.compute2D(probe,3,1,{[0]=scene},{[0]=output})
        local legacy = output:readPixels()
        assert(legacy==expected,"legacy ray probe should hit the triangle, then the procedural plane, then miss")
        output:writeRegion(0,0,3,1,white:rep(3))
        metal.submitMetal4(q,probe,3,1,1,{[0]=scene},{[0]=output})
        assert(output:readPixels()==legacy,"Metal 4 should match legacy for the mixed instanced scene")
        if standalone then print("Verified Metal 4 mixed instanced ray tracing") end
    end
    if standalone then print("Verified native Metal 4 queue submission") end
end
if standalone then print("Verified heap-backed resources and reflected argument buffers") end

-- The embedded host uses this after the CPU changes tint to green. Captured material stays red.
function resourceFrame()
    metal.present(render,function(encoder)
        encoder:setFragmentArgumentBuffer(0,renderArgs)
        encoder:drawPrimitives("triangle",0,3)
    end)
end
