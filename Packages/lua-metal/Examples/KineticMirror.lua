if not metal.supportsRaytracing() then
    function render() return ui.text{"This mirror requires a GPU with Metal ray tracing support."} end
    return
end

-- One torus in local coordinates. Each instance has its own translation and material.
local segments, sides = 48, 12
local function vertex(i, j)
    local u, v = 2*math.pi*i/segments, 2*math.pi*j/sides
    local r = 0.65 + 0.12*math.cos(v)
    return string.pack("<fff", r*math.cos(u), r*math.sin(u), 0.12*math.sin(v))
end
local function makeRing()
    local triangles = {}
    for i = 0, segments-1 do
        for j = 0, sides-1 do
            local a, b = vertex(i,j), vertex(i+1,j)
            local c, d = vertex(i+1,j+1), vertex(i,j+1)
            triangles[#triangles+1] = a..b..c..a..c..d
        end
    end
    return metal.makeTriangleAccelerationStructure(table.concat(triangles))
end
local function translate(x,y,z)
    return string.pack("<ffffffffffff", 1,0,0, 0,1,0, 0,0,1, x,y,z)
end
local function pose(time)
    local swing = math.sin(time)
    return translate(-0.65+0.78*swing,0,0.7)..translate(0.65,0.18*swing,1.4)
end
local ring = makeRing()
local scene = metal.makeInstanceAccelerationStructure({ring, ring}, pose(0))

local source = [=[
#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace metal::raytracing;

kernel void reflectRings(instance_acceleration_structure sculpture [[buffer(0)]],
                         constant float& aspect [[buffer(1)]],
                         texture2d<float, access::write> image [[texture(0)]],
                         uint2 pixel [[thread_position_in_grid]]) {
    float2 uv = (float2(pixel)+0.5)/float2(image.get_width(),image.get_height());
    float2 wall = (2.0*uv-1.0)*float2(aspect,-1.0);
    float edge = length(max(abs(wall)-float2(0.70,0.54),0.0))-0.21;
    float3 color = float3(0.25,0.19,0.16)*(0.9+0.1*cos(wall.x*110.0));
    if (edge < 0.032) color = mix(float3(0.38,0.24,0.12),float3(0.95,0.82,0.56),
                                  saturate(1.0-abs(edge-0.017)*55.0));
    if (edge < 0.0) {
        float3 incident = normalize(float3(wall*0.68,-1.0));
        ray bounce(float3(wall*0.68,-1.0),reflect(incident,float3(0,0,1)),0.001,12.0);
        intersector<triangle_data,instancing> tracer;
        tracer.assume_geometry_type(geometry_type::triangle);
        auto hit = tracer.intersect(bounce,sculpture,0xff);
        color = mix(float3(0.14,0.22,0.24),float3(0.76,0.83,0.79),0.5+0.48*wall.y);
        if (hit.type == intersection_type::triangle) {
            // Recover the faceted torus normal from its local triangle. Translations preserve normals.
            uint quad = hit.primitive_id / 2;
            float u = (float(quad/12)+0.5)*(2*M_PI_F/48);
            float v = (float(quad%12)+0.5)*(2*M_PI_F/12);
            float3 n = float3(cos(u)*cos(v),sin(u)*cos(v),sin(v));
            float3 key = normalize(float3(-0.44,0.72,-0.83));
            float3 metalColor = hit.instance_id == 0 ? float3(0.94,0.46,0.18) : float3(0.10,0.64,0.62);
            float shine = pow(saturate(dot(n,normalize(key-bounce.direction))),24.0);
            color = metalColor*(0.39+0.61*saturate(dot(n,key))) + 0.46*shine;
        }
    }
    image.write(float4(color,1),pixel);
}
struct Vertex { float4 position [[position]]; float2 uv; };
vertex Vertex fullscreen(uint i [[vertex_id]]) {
    constexpr float2 corners[] = {float2(-1,-1),float2(3,-1),float2(-1,3)};
    float2 p = corners[i];
    return {float4(p,0,1),p*float2(0.5,-0.5)+0.5};
}
fragment float4 display(Vertex v [[stage_in]], texture2d<float> image [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    return image.sample(s,v.uv);
}
]=]
local trace = metal.makeComputePipelineState(source,"reflectRings")
local display = metal.makeRenderPipelineState(source,"fullscreen","display")
local image, width, height
local function reflect(w,h,aspect)
    if w ~= width or h ~= height then
        image = metal.makeComputeTexture(w,h,"bgra8Unorm",string.rep("\0",w*h*4))
        width, height = w, h
    end
    metal.compute2D(trace,w,h,{[0]=scene,[1]=string.pack("<f",aspect)},{[0]=image})
end
local function draw(e)
    e:setFragmentTexture(0,image)
    e:drawPrimitives("triangle",0,3)
end
local function animate(frame)
    local aspect = frame.width/math.max(1,frame.height)
    local w = math.max(1,math.floor(320*math.min(1,aspect)))
    local h = math.max(1,math.floor(320/math.max(1,aspect)))
    metal.refitInstances(scene,pose(frame.elapsed))
    reflect(w,h,aspect)
    metal.present(display,draw)
end
function render()
    return ui.canvas{id="kinetic-mirror",height=320,on_frame=animate}
end
