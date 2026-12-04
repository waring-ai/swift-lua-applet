if not metal.supportsRaytracing() then
    function render() return ui.text{"Billiards requires Metal ray tracing."} end
    return
end

-- Every ball shares one local unit sphere. Instance transforms supply radius and position.
local ball = metal.makeBoundingBoxAccelerationStructure(string.pack("<ffffff",-1,-1,-1,1,1,1))
local function corner(x,y) return string.pack("<fff",x,y,0) end
local a,b,c,d = corner(-3,-2),corner(3,-2),corner(3,2),corner(-3,2)
local tableTop = metal.makeTriangleAccelerationStructure(a..b..c..a..c..d)
local function transform(x,y,r)
    return string.pack("<ffffffffffff",r,0,0, 0,r,0, 0,0,r, x,y,r)
end
local function pose(time)
    local x = -0.5*math.cos(time)
    return string.pack("<ffffffffffff",1,0,0, 0,1,0, 0,0,1, 0,0,0)
        ..transform(x,0,0.22)..transform(0.35,0.46,0.17)..transform(0.64,-0.41,0.17)
end
local scene = metal.makeInstanceAccelerationStructure({tableTop,ball,ball,ball},pose(0))

local source = [=[
#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace metal::raytracing;

struct SphereHit {
    bool accept [[accept_intersection]];
    float distance [[distance]];
};
[[intersection(bounding_box, triangle_data, instancing)]]
SphereHit unitSphere(float3 origin [[origin]], float3 dir [[direction]],
                     float nearT [[min_distance]], float farT [[max_distance]]) {
    // The local ray direction carries the inverse instance scale.
    float a = dot(dir,dir), b = dot(origin,dir), c = dot(origin,origin)-1.0;
    float disc = b*b-a*c;
    if (disc < 0.0) return {false,0};
    float root = sqrt(disc);
    float t = (-b-root)/a;
    if (t < nearT) t = (-b+root)/a;
    return {t >= nearT && t <= farT,t};
}

using HitTable = intersection_function_table<triangle_data,instancing>;
kernel void billiards(instance_acceleration_structure scene [[buffer(0)]], HitTable table [[buffer(2)]],
                      constant float2& view [[buffer(1)]], texture2d<float,access::write> image [[texture(0)]],
                      uint2 pixel [[thread_position_in_grid]]) {
    float2 uv = (float2(pixel)+0.5)/float2(image.get_width(),image.get_height());
    float2 p = (uv*2.0-1.0)*float2(view.x,-1.0);
    intersector<triangle_data,instancing> tracer;
    ray camera(float3(p,2),float3(0,0,-1),0.001,8);
    auto hit = tracer.intersect(camera,scene,0xff,table);
    float3 light = normalize(float3(-0.55,0.65,1.0));
    float3 color = float3(0.075,0.054,0.039);
    if (hit.type == intersection_type::bounding_box) {
        float3 position = camera.origin+camera.direction*hit.distance;
        float3 center = hit.instance_id == 1 ? float3(view.y,0,0.22) :
                        hit.instance_id == 2 ? float3(0.35,0.46,0.17) : float3(0.64,-0.41,0.17);
        float3 n = normalize(position-center);
        float3 paint = hit.instance_id == 1 ? float3(0.94,0.40,0.075) :
                       hit.instance_id == 2 ? float3(0.06,0.14,0.32) : float3(0.96,0.91,0.74);
        if (hit.instance_id == 1 && abs(n.y+0.22*n.x)>0.56) paint = float3(0.95,0.89,0.74);
        float shine = pow(saturate(dot(n,normalize(light+float3(0,0,1)))),48.0);
        color = paint*(0.39+0.60*saturate(dot(n,light)))+shine*0.68;
    } else if (hit.type == intersection_type::triangle) {
        float rail = max(abs(p.x)-1.12,abs(p.y)-0.78);
        float weave = sin(740*p.x)*sin(670*p.y);
        color = float3(0.075,0.40,0.31)*(0.94+0.045*weave-0.08*dot(uv-0.5,uv-0.5));
        if (rail>0) color = rail<0.055 ? float3(0.045,0.25,0.20) :
                            float3(0.33,0.17,0.08)*(0.94+0.06*cos(p.x*99.0+p.y*17.0));
        float pocket = min(length(abs(p)-float2(1.11,0.77)),length(float2(p.x,abs(p.y)-0.80)));
        if (pocket<0.092) color = float3(0.04,0.048,0.044);
        ray shadow(float3(p,0.001),light,0.001,4);
        if (tracer.intersect(shadow,scene,0xff,table).type == intersection_type::bounding_box) color *= 0.55;
    }
    image.write(float4(color,1),pixel);
}
struct Vertex { float4 position [[position]]; float2 uv; };
vertex Vertex fullscreen(uint i [[vertex_id]]) {
    constexpr float2 corners[] = {float2(-1,-1),float2(3,-1),float2(-1,3)};
    float2 p = corners[i];
    return {float4(p,0,1),p*float2(0.5,-0.5)+0.5};
}
fragment float4 display(Vertex v [[stage_in]],texture2d<float> image [[texture(0)]]) {
    constexpr sampler s(filter::linear,address::clamp_to_edge);
    return image.sample(s,v.uv);
}
]=]
local trace = metal.makeComputePipelineState(source,"billiards","unitSphere")
local display = metal.makeRenderPipelineState(source,"fullscreen","display")
local image, width, height
local function update(time,w,h)
    local aspect = w/math.max(1,h)
    local scale = math.min(1,512/math.max(w,h))
    w,h = math.max(1,math.floor(w*scale)),math.max(1,math.floor(h*scale))
    if w ~= width or h ~= height then
        image = metal.makeComputeTexture(w,h,"bgra8Unorm",string.rep("\0",w*h*4))
        width,height = w,h
    end
    metal.refitInstances(scene,pose(time))
    metal.compute2D(trace,w,h,{[0]=scene,[1]=string.pack("<ff",aspect,-0.5*math.cos(time))},{[0]=image})
end
local function draw(encoder)
    encoder:setFragmentTexture(0,image)
    encoder:drawPrimitives("triangle",0,3)
end
function render()
    return ui.canvas{id="billiards",height=320,on_frame=function(frame)
        update(frame.elapsed,frame.width,frame.height)
        metal.present(display,draw)
    end}
end
