if not metal.supportsRaytracing() then
    function render() return ui.text{"Cornell Box requires Metal ray tracing."} end
    return
end

-- The first five quads are the room. A low white block stands beside the mirror sphere.
local vertices = {}
local function quad(a,b,c,d)
    for _,v in ipairs({a,b,c,a,c,d}) do
        vertices[#vertices+1] = string.pack("<fff",v[1],v[2],v[3])
    end
end
local function sides(x0,x1,y0,y1,z0,z1,closed)
    local a,b,c,d = {x0,y0,z0},{x1,y0,z0},{x1,y1,z0},{x0,y1,z0}
    local e,f,g,h = {x0,y0,z1},{x1,y0,z1},{x1,y1,z1},{x0,y1,z1}
    quad(a,d,h,e) -- left
    quad(b,f,g,c) -- right
    quad(a,e,f,b) -- floor
    quad(d,c,g,h) -- ceiling
    quad(a,b,c,d) -- back
    if closed then quad(e,h,g,f) end
end
sides(-1,1,-1,1,-1,1,false)
sides(-0.75,-0.23,-1,-0.33,-0.70,-0.12,true)
local room = metal.makeTriangleAccelerationStructure(table.concat(vertices))
local sphere = metal.makeBoundingBoxAccelerationStructure(string.pack("<ffffff",-1,-1,-1,1,1,1))
local function transform(scale,x,y,z)
    return string.pack("<ffffffffffff",scale,0,0, 0,scale,0, 0,0,scale, x,y,z)
end
local scene = metal.makeInstanceAccelerationStructure({room,sphere},
    transform(1,0,0,0)..transform(0.42,0.34,-0.58,0.15))

local source = [=[
#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace metal::raytracing;

struct SphereHit { bool accept [[accept_intersection]]; float t [[distance]]; };
[[intersection(bounding_box, triangle_data, instancing)]]
SphereHit sphereHit(float3 o [[origin]], float3 d [[direction]],
                    float nearT [[min_distance]], float farT [[max_distance]]) {
    float a = dot(d,d), b = dot(o,d), c = dot(o,o)-1;
    float disc = b*b-a*c;
    if (disc < 0) return {false,0};
    float root = sqrt(disc), t = (-b-root)/a;
    if (t < nearT) t = (-b+root)/a;
    return {t >= nearT && t <= farT,t};
}

struct View {
    uint4 frame; // Width, height, lighting flags, and the sample count in saved history.
    float4 eye;
    float4 target;
};

// Compare the same camera values used by trace. A discarded command cannot advance history.
kernel void beginSample(constant View& view [[buffer(0)]], device View& previous [[buffer(1)]],
                        texture2d<float,access::write> ordinal [[texture(0)]]) {
    bool stationary = all(previous.frame.xyz == view.frame.xyz) &&
                      all(previous.eye == view.eye) && all(previous.target == view.target);
    uint completed = stationary ? previous.frame.w : 0;
    uint n = min(completed + 1, 512u);
    previous = view;
    previous.frame.w = n;
    ordinal.write(float4(completed == n ? 0.0 : float(n)),uint2(0));
}

float random01(thread uint& state) {
    state = state * 747796405u + 2891336453u;
    uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return float(((word >> 22u) ^ word) >> 8u) * (1.0 / 16777216.0);
}
float3 diffuseDirection(float3 n, thread uint& rng) {
    float u = random01(rng);
    float phi = 2*M_PI_F*random01(rng);
    float3 t = normalize(cross(abs(n.y)<0.9 ? float3(0,1,0) : float3(1,0,0),n));
    return sqrt(u)*(cos(phi)*t + sin(phi)*cross(n,t)) + sqrt(1-u)*n;
}

using HitTable = intersection_function_table<triangle_data,instancing>;
kernel void trace(instance_acceleration_structure scene [[buffer(0)]], HitTable table [[buffer(1)]],
                  constant View& camera [[buffer(2)]], texture2d<float,access::read> ordinal [[texture(0)]],
                  texture2d<float,access::read> history [[texture(1)]], texture2d<float,access::write> next [[texture(2)]],
                  uint2 p [[thread_position_in_grid]]) {
    uint n = uint(ordinal.read(uint2(0)).r);
    if (n == 0) return; // Both images already contain the final mean.
    uint4 view = camera.frame;
    uint rng = (1u+p.x+view.x*p.y) ^ (n*0x9e3779b9u);
    float jx = random01(rng);
    float jy = random01(rng);
    float2 uv = ((float2(p)+float2(jx,jy))/float2(view.xy)*2-1)*float2(float(view.x)/view.y,-1);
    float3 eye = camera.eye.xyz;
    float3 forward = normalize(camera.target.xyz-eye);
    float3 right = normalize(cross(forward,float3(0,1,0)));
    float3 dir = normalize(forward+0.38*(uv.x*right+uv.y*cross(right,forward)));
    float3 origin = eye, throughput = 1, radiance = 0;
    float3 lamp = float3((view.z & 2u) ? -0.42 : 0.10,1,-0.22);
    constexpr float2 extent(0.36,0.29);
    constexpr float3 emission(13,12.4,11.8);
    constexpr float3 normals[] = {float3(1,0,0),float3(-1,0,0),float3(0,1,0),
                                  float3(0,-1,0),float3(0,0,1),float3(0,0,-1)};
    bool specular = true;
    intersector<triangle_data,instancing> tracer;
    for (uint depth=0; depth<5; ++depth) {
        auto hit = tracer.intersect(ray(origin,dir,0.0002,16),scene,0xff,table);
        if (hit.type == intersection_type::none) break;
        float3 pos = origin + dir*hit.distance;
        if (hit.type == intersection_type::bounding_box) {
            float3 normal = normalize(pos-float3(0.34,-0.58,0.15));
            dir = reflect(dir,normal);
            origin = pos+normal*0.0002;
            throughput *= 0.94;
            specular = true;
            continue;
        }
        uint face = hit.primitive_id/2;
        if (face == 3 && all(abs(pos.xz-lamp.xz) < extent)) {
            // Diffuse vertices already estimate this emitter explicitly.
            if (specular) radiance += throughput*emission;
            break;
        }
        float3 normal = normals[face<5 ? face : face-5];
        if (dot(normal,dir)>0) normal = -normal;
        float3 albedo = face==0 ? float3(0.78,0.065,0.045) :
                        face==1 ? float3(0.08,0.53,0.16) : float3(0.74);
        origin = pos+normal*0.0002;
        float lx = random01(rng);
        float lz = random01(rng);
        float3 toLight = lamp+float3((2*lx-1)*extent.x,0,(2*lz-1)*extent.y)-origin;
        float distance = length(toLight);
        float3 wi = toLight/distance;
        float geometry = saturate(dot(normal,wi))*saturate(wi.y)/(distance*distance);
        if (geometry > 0 && distance > 0.0006 &&
            tracer.intersect(ray(origin,wi,0.0002,distance-0.0004),scene,0xff,table).type == intersection_type::none)
            radiance += throughput*albedo*emission*(4*extent.x*extent.y/M_PI_F)*geometry;
        if (!(view.z & 4u)) break;
        throughput *= albedo;
        dir = diffuseDirection(normal,rng);
        specular = false;
    }
    float3 mean = n==1 ? radiance : mix(history.read(p).rgb,radiance,1.0/float(n));
    next.write(float4(mean,1),p);
}
kernel void saveMean(texture2d<half,access::read> next [[texture(0)]],
                     texture2d<half,access::write> history [[texture(1)]],
                     texture2d<half,access::read> ordinal [[texture(2)]], uint2 p [[thread_position_in_grid]]) {
    if (ordinal.read(uint2(0)).r == 0) return;
    history.write(next.read(p),p);
}

struct Vertex { float4 position [[position]]; float2 uv; };
vertex Vertex fullscreen(uint i [[vertex_id]]) {
    constexpr float2 corners[] = {float2(-1,-1),float2(3,-1),float2(-1,3)};
    float2 p = corners[i];
    return {float4(p,0,1),p*float2(0.5,-0.5)+0.5};
}
fragment float4 display(Vertex v [[stage_in]], texture2d<float> image [[texture(0)]],
                        constant float2& size [[buffer(0)]]) {
    constexpr sampler s(coord::pixel,filter::linear,address::clamp_to_edge);
    float3 hdr = image.sample(s,clamp(v.uv*size,float2(0.5),size-0.5)).rgb;
    float3 mapped = hdr/(1+hdr);
    return float4(pow(mapped,float3(1.0/2.2)),1);
}
]=]

local beginSample = metal.makeComputePipelineState(source,"beginSample")
local trace = metal.makeComputePipelineState(source,"trace","sphereHit")
local saveMean = metal.makeComputePipelineState(source,"saveMean")
local display = metal.makeRenderPipelineState(source,"fullscreen","display")
-- A fixed pair keeps submitted history alive if a resized frame is discarded.
local limit = 320
local function hdr(w,h)
    return metal.makeComputeTexture(w,h,"rgba16Float",string.rep("\0",w*h*8))
end
local history,nextMean,ordinal = hdr(limit,limit),hdr(limit,limit),hdr(1,1)
local previous = metal.makeComputeBuffer(string.rep("\0",48))
local options = 4 -- camera preset, light, and indirect-lighting bits

local function presetCamera(settings)
    local x = (settings & 1) == 1 and 0.62 or 0
    local horizontal = math.sqrt(x*x + 3.55^2)
    return {
        yaw = math.atan(x,3.55), pitch = math.atan(0.18,horizontal),
        distance = math.sqrt(horizontal^2 + 0.18^2), x = 0, y = -0.10, z = 0
    }
end

local function clamp(value,low,high)
    return math.max(low,math.min(high,value))
end

local camera = presetCamera(options)
local dragX,dragY,dragWidth,dragHeight,lastTime

local function navigate(frame)
    local input = frame.input
    if not input or not input.captured then
        dragX,lastTime = nil,nil
        return
    end

    local dt = lastTime and clamp(frame.elapsed-lastTime,0,0.1) or 1/30
    lastTime = frame.elapsed
    if input.buttons.down.left then
        -- Start each drag at the pointer, including after recapture or a resize.
        if dragX and not input.buttons.pressed.left and dragWidth == frame.width and dragHeight == frame.height then
            local sensitivity = 2/frame.height
            camera.yaw = clamp(camera.yaw-(input.x-dragX)*sensitivity,-0.65,0.65)
            camera.pitch = clamp(camera.pitch+(input.y-dragY)*sensitivity,-0.45,0.45)
        end
        dragX,dragY,dragWidth,dragHeight = input.x,input.y,frame.width,frame.height
    else
        dragX = nil
    end
    camera.distance = clamp(camera.distance*math.exp(-0.025*input.scrollY),2.2,5.5)

    local function step(key)
        if input.keys.down[key] then return dt end
        return input.keys.pressed[key] and 1/30 or 0
    end
    local right = (step("right")-step("left"))*camera.distance*0.4
    local up = (step("up")-step("down"))*camera.distance*0.4
    local sy,cy = math.sin(camera.yaw),math.cos(camera.yaw)
    local sp,cp = math.sin(camera.pitch),math.cos(camera.pitch)
    camera.x = clamp(camera.x + cy*right - sy*sp*up,-0.8,0.8)
    camera.y = clamp(camera.y + cp*up,-0.8,0.8)
    camera.z = clamp(camera.z - sy*right - cy*sp*up,-0.8,0.8)
end

local function sample(width,height,settings,pose)
    pose = pose or presetCamera(settings)
    local scale = math.min(1,limit/math.max(width,height))
    local w,h = math.max(1,math.floor(width*scale)),math.max(1,math.floor(height*scale))
    local horizontal = pose.distance*math.cos(pose.pitch)
    local view = string.pack("<I4I4I4I4ffffffff",w,h,settings & 6,0,
        pose.x + horizontal*math.sin(pose.yaw),pose.y + pose.distance*math.sin(pose.pitch),
        pose.z + horizontal*math.cos(pose.yaw),0, pose.x,pose.y,pose.z,0)
    metal.compute(beginSample,1,{[0]=view,[1]=previous},{[0]=ordinal})
    metal.compute2D(trace,w,h,{[0]=scene,[2]=view},{[0]=ordinal,[1]=history,[2]=nextMean})
    metal.compute2D(saveMean,w,h,{},{[0]=nextMean,[1]=history,[2]=ordinal})
    return function(encoder)
        encoder:setFragmentTexture(0,history)
        encoder:setFragmentBytes(0,string.pack("<ff",w,h))
        encoder:drawPrimitives("triangle",0,3)
    end
end

function render()
    return ui.vstack{spacing=8,
        ui.canvas{id="cornell-box",height=320,interactive=true,on_frame=function(frame)
            navigate(frame)
            metal.present(display,sample(frame.width,frame.height,options,camera))
        end},
        ui.text{"Drag to orbit · Scroll to zoom · Arrow keys to pan"},
        ui.hstack{spacing=8,
            ui.button{"Switch camera preset",id="camera",on_tap=function()
                options = options ~ 1
                camera = presetCamera(options)
                dragX,lastTime = nil,nil
            end},
            ui.button{"Move light",id="light",on_tap=function() options = options ~ 2 end},
            ui.button{options & 4 ~= 0 and "Direct light only" or "Add indirect light",
                id="bounce",on_tap=function() options = options ~ 4 end}
        }
    }
end
