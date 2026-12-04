if not metal.supportsRaytracing() then
    function render() return ui.text{"This gallery requires a GPU with Metal ray tracing support."} end
    return
end

-- Three interlocking, faceted metal rings stand behind the camera. One texel per
-- triangle supplies its world normal and material using the Metal primitive ID.
local triangles, surfaces = {}, {}
local function triangle(a, b, c, material)
    local ux, uy, uz = b[1]-a[1], b[2]-a[2], b[3]-a[3]
    local vx, vy, vz = c[1]-a[1], c[2]-a[2], c[3]-a[3]
    local x, y, z = uy*vz-uz*vy, uz*vx-ux*vz, ux*vy-uy*vx
    local length = math.sqrt(x*x+y*y+z*z)
    local function channel(v) return math.floor(127.5 + 127.5*v/length + 0.5) end
    surfaces[#surfaces+1] = string.char(channel(z), channel(y), channel(x), material)
    triangles[#triangles+1] = string.pack("<fffffffff", a[1],a[2],a[3], b[1],b[2],b[3], c[1],c[2],c[3])
end

local function ring(cx, cy, tilt, roll, material)
    local function vertex(i, j)
        local u, v = i * 2*math.pi/24, j * 2*math.pi/8
        local r = 0.98 + 0.16*math.cos(v)
        local x, y, z = r*math.cos(u)*math.cos(tilt), r*math.sin(u), 0.16*math.sin(v)
        local depth = r*math.cos(u)*math.sin(tilt) + z*math.cos(tilt)
        x = x - z*math.sin(tilt)
        return {cx+x*math.cos(roll)-y*math.sin(roll), cy+x*math.sin(roll)+y*math.cos(roll), 2.0+depth}
    end
    for i = 0,23 do
        for j = 0,7 do
            local a,b,c,d = vertex(i,j),vertex(i+1,j),vertex(i+1,j+1),vertex(i,j+1)
            triangle(a,b,c,material)
            triangle(a,c,d,material)
        end
    end
end
ring(-0.45,0.12,0.68,-0.48,1)
ring(0.52,0.10,-0.7,0.55,2)
ring(0,-0.18,1.1,1.17,3)
local scene = metal.makeTriangleAccelerationStructure(table.concat(triangles))
local normals = metal.makeTexture(96, #surfaces/96, table.concat(surfaces))

local source = [=[
#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace metal::raytracing;

float arch(float2 p, float radius) {
    return max(length(float2(p.x, max(p.y-0.18, 0.0))) - radius, -0.99-p.y);
}

float3 reflectedRoom(float3 direction) {
    float light = smoothstep(-0.22, 0.48, direction.y);
    float3 plaster = mix(float3(0.21,0.32,0.33), float3(0.78,0.86,0.80), light);
    float ribs = smoothstep(0.016,0.035,abs(fract(direction.x*5.0+0.5)-0.5));
    return plaster * mix(0.76,1.0,ribs);
}

kernel void gallery(primitive_acceleration_structure sculpture [[buffer(0)]],
                    constant float2& view [[buffer(1)]],
                    texture2d<float, access::write> image [[texture(0)]],
                    texture2d<float, access::read> surfaces [[texture(1)]],
                    uint2 pixel [[thread_position_in_grid]]) {
    float2 uv = (float2(pixel)+0.5)/float2(image.get_width(),image.get_height());
    float2 screen = (uv - 0.5)*float2(2.0*view.y,-2.0);
    float3 eye = float3(view.x,0.08,0.0);
    float3 forward = normalize(float3(0,0,-2)-eye);
    float3 right = normalize(cross(forward,float3(0,1,0)));
    float3 incident = normalize(forward + 0.68*(right*screen.x + cross(right,forward)*screen.y));
    float3 wall = eye + incident*((-2.0-eye.z)/incident.z);
    float edge = arch(wall.xy,0.82);
    float3 color;
    if (wall.y < -1.12) {
        float3 floorPoint = eye + incident*((-1.12-eye.y)/incident.y);
        float2 tile = abs(fract(floorPoint.xz*1.7)-0.5);
        float seam = smoothstep(0.462,0.49,max(tile.x,tile.y));
        color = mix(float3(0.49,0.39,0.31),float3(0.31,0.26,0.23),seam);
    } else {
        float rib = 0.5+0.5*cos(wall.x*52.0);
        color = float3(0.72,0.55,0.42)*(0.88+0.12*rib)*(0.82+0.18*saturate(wall.y+0.8));
    }
    if (edge < 0.055 && wall.y >= -1.12) {
        if (edge > 0) {
            float bevel = sin(edge/0.055*M_PI_F);
            color = mix(float3(0.25,0.14,0.07),float3(0.96,0.78,0.48),bevel);
        } else {
            ray bounce(wall, reflect(incident,float3(0,0,1)), 0.001, 20.0);
            intersector<triangle_data> tracer;
            tracer.assume_geometry_type(geometry_type::triangle);
            auto hit = tracer.intersect(bounce,sculpture);
            color = reflectedRoom(bounce.direction);
            if (hit.type == intersection_type::triangle) {
                uint i = hit.primitive_id, w = surfaces.get_width();
                float4 data = surfaces.read(uint2(i%w,i/w));
                float3 n = normalize(2.0*data.rgb-1.0);
                uint material = uint(round(data.a*255));
                float3 metalColor = material == 1 ? float3(0.97,0.52,0.19) :
                                    (material == 2 ? float3(0.12,0.56,0.54) : float3(0.83,0.76,0.51));
                float3 key = normalize(float3(-0.6,0.9,-0.6));
                float gloss = pow(saturate(dot(n,normalize(key-bounce.direction))),18.0);
                color = metalColor*(0.38+0.62*saturate(dot(n,key))) + gloss*0.68;
            }
            color *= 0.84+0.16*smoothstep(0.0,0.04,-edge);
        }
    }
    image.write(float4(color,1),pixel);
}
struct Vertex { float4 position [[position]]; float2 uv; };
vertex Vertex fullscreen(uint i [[vertex_id]]) {
    constexpr float2 corners[] = {float2(-1,-1),float2(3,-1),float2(-1,3)};
    float2 p = corners[i];
    return {float4(p,0,1), p*float2(0.5,-0.5)+0.5};
}
fragment float4 display(Vertex v [[stage_in]], texture2d<float> image [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    return image.sample(s,v.uv);
}
]=]

local trace = metal.makeComputePipelineState(source,"gallery")
local display = metal.makeRenderPipelineState(source,"fullscreen","display")
local image, width, height
local function animate(frame)
    local aspect = frame.width / math.max(1,frame.height)
    local w = math.max(1, math.floor(320*math.min(1,aspect)))
    local h = math.max(1, math.floor(320/math.max(1,aspect)))
    if w ~= width or h ~= height then
        image = metal.makeComputeTexture(w,h,"bgra8Unorm",string.rep("\0",w*h*4))
        width, height = w, h
    end
    local eye = 0.36*math.sin(frame.elapsed*0.65)
    metal.compute2D(trace,w,h,{[0]=scene,[1]=string.pack("<ff",eye,aspect)},{[0]=image,[1]=normals})
    metal.present(display,function(e)
        e:setFragmentTexture(0,image)
        e:drawPrimitives("triangle",0,3)
    end)
end

function render()
    return ui.canvas{ id = "mirror", height = 320, on_frame = animate }
end
