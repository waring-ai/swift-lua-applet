if not metal.supportsRaytracing() then
    function render() return ui.text{"This banner requires a GPU with Metal ray tracing support."} end
    return
end

local function clothGrid()
    local triangles = {}
    local function point(i,j)
        return string.pack("<fff", -0.52+0.84*i/24, 0.65-1.23*j/24, 0.6)
    end
    for j = 0,23 do
        for i = 0,23 do
            local a,b,c,d = point(i,j),point(i+1,j),point(i+1,j+1),point(i,j+1)
            triangles[#triangles+1] = a..b..c..a..c..d
        end
    end
    return table.concat(triangles)
end
local restBytes = clothGrid()
local rest = metal.makeBuffer(restBytes)
local positions = metal.makeComputeBuffer(restBytes)
local vertexCount = #restBytes/12
local cloth = metal.makeTriangleAccelerationStructure(positions)
local function tilePoint(x,y) return string.pack("<fff",x,y,1.3) end
local a,b,c,d = tilePoint(-0.49,-0.55),tilePoint(0.31,-0.55),tilePoint(0.31,0.42),tilePoint(-0.49,0.42)
local tile = metal.makeTriangleAccelerationStructure(a..b..c..a..c..d)
local identity = string.pack("<ffffffffffff",1,0,0, 0,1,0, 0,0,1, 0,0,0)
local transforms = identity..identity
local scene = metal.makeInstanceAccelerationStructure({cloth,tile},transforms)

local source = [=[
#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace metal::raytracing;

kernel void liftBanner(device const packed_float3* rest [[buffer(0)]],
                       device packed_float3* positions [[buffer(1)]],
                       constant float& lift [[buffer(2)]], uint i [[thread_position_in_grid]]) {
    float3 p = rest[i];
    float drop = saturate((0.65-p.y)/1.23);
    float wave = sin(18*p.x+7*drop);
    p.x += lift*0.79*pow(drop,1.45);
    p.y += lift*drop*drop*(0.68+0.025*wave);
    p.z += drop*(0.045+0.21*lift)*wave;
    positions[i] = packed_float3(p);
}

float3 fabric(uint triangle, float2 bary) {
    // Triangle order supplies continuous material coordinates through the deformation.
    uint cell = triangle/2;
    float2 local = (triangle%2 == 0) ? float2(bary.x+bary.y,bary.y) : float2(bary.x,bary.x+bary.y);
    float2 uv = (float2(cell%24,cell/24)+local)/24;
    float edge = min(uv.x,1-uv.x);
    float band = 2.0-smoothstep(0.0,0.01,abs(edge-0.058))-smoothstep(0.0,0.008,abs(uv.y-0.94));
    float diamond = abs(fract(uv.x*4)-0.5)+abs(fract(uv.y*5)-0.5);
    float motif = 1.0-smoothstep(0.014,0.065,abs(diamond-0.44));
    float folds = 0.78+0.22*cos(15.12*uv.x+7*uv.y-9.36);
    return mix(float3(0.045,0.47,0.51),float3(0.23,0.80,0.78),saturate(band+motif))*folds;
}

kernel void mirror(instance_acceleration_structure scene [[buffer(0)]],
                   constant float& aspect [[buffer(1)]],
                   texture2d<float,access::write> image [[texture(0)]], uint2 pixel [[thread_position_in_grid]]) {
    float2 uv = (float2(pixel)+0.5)/float2(image.get_width(),image.get_height());
    float2 p = (2*uv-1)*float2(aspect,-1);
    float frame = length(max(abs(p)-float2(0.78,0.69),0.0))-0.11;
    float3 color = float3(0.19,0.14,0.11)*(0.88+0.12*cos(120*p.x));
    if (frame < 0.032) color = mix(float3(0.36,0.22,0.10),float3(0.97,0.79,0.46),
                                   saturate(1-abs(frame-0.014)*63));
    if (frame < 0) {
        // Orthographic camera faces the mirror at z = -1. Reflected rays travel along +Z.
        ray reflected(float3(p,-1),float3(0,0,1),0.001,8);
        intersector<triangle_data,instancing> tracer;
        tracer.assume_geometry_type(geometry_type::triangle);
        auto hit = tracer.intersect(reflected,scene,0xff);
        color = mix(float3(0.24,0.26,0.29),float3(0.65,0.66,0.65),0.5+0.52*p.y);
        if (hit.type == intersection_type::triangle) {
            if (hit.instance_id == 0) color = fabric(hit.primitive_id,hit.triangle_barycentric_coord);
            else {
                float2 grout = abs(fract((p+float2(0.49,0.55))*8)-0.5);
                float joint = smoothstep(0.45,0.49,max(grout.x,grout.y));
                color = mix(float3(0.84,0.36,0.16),float3(0.55,0.28,0.15),joint);
            }
        }
        float rod = length(float2(p.x-clamp(p.x,-0.58,0.38),p.y-0.66));
        if (rod < 0.018) color = float3(0.72,0.55,0.31)*(1.0-0.35*rod/0.018);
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
local deform = metal.makeComputePipelineState(source,"liftBanner")
local trace = metal.makeComputePipelineState(source,"mirror")
local display = metal.makeRenderPipelineState(source,"fullscreen","display")
local image, width, height
local function update(elapsed)
    local lift = (1-math.cos(elapsed))/2
    metal.compute(deform,vertexCount,{[0]=rest,[1]=positions,[2]=string.pack("<f",lift)})
    metal.refitTriangles(cloth)
    metal.refitInstances(scene,transforms)
end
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
    update(frame.elapsed)
    reflect(math.max(1,math.floor(320*math.min(1,aspect))), math.max(1,math.floor(320/math.max(1,aspect))),aspect)
    metal.present(display,draw)
end
function render()
    return ui.canvas{id="folding-banner",height=320,on_frame=animate}
end
