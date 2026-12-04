-- An orthographic view of hexagonal basalt columns. Only the lighting pass runs each frame.
local source = [=[
#include <metal_stdlib>
using namespace metal;
constant float3 right = float3(0.707107, 0, -0.707107);
constant float3 up = float3(-0.408248, 0.816497, -0.408248);
constant float3 towardEye = float3(0.577350);
constant float2 sunSlope = float2(0.82, -0.48);

struct Mesh {
    float3 corner [[attribute(0)]];
    float3 normal [[attribute(1)]];
    float4 column [[attribute(2)]]; // center x/z, radius, height
    float3 pigment [[attribute(3)]];
};
float3 worldPoint(Mesh v) {
    return v.corner * v.column.zwz + float3(v.column.x, 0, v.column.y);
}
float4 sunClip(float3 p) {
    return float4((p.xz + p.y * sunSlope) / 8.0, 0.9 - p.y / 8.0, 1);
}
vertex float4 caster(Mesh v [[stage_in]]) { return sunClip(worldPoint(v)); }
struct Surface { float4 position [[position]]; float3 normal; float3 pigment; float distance; };
vertex Surface camera(Mesh v [[stage_in]]) {
    float3 p = worldPoint(v);
    float distance = 16.0 - dot(towardEye, p);
    return {float4(dot(right, p)/7.0, dot(up, p)/7.0, distance/32.0, 1),
            v.normal, v.pigment, distance};
}
struct Geometry { float4 albedo [[color(0)]]; float4 normalDepth [[color(1)]]; };
fragment Geometry record(Surface in [[stage_in]]) {
    return {float4(in.pigment, 1), float4(in.normal, in.distance)};
}

struct Screen { float4 position [[position]]; float2 xy; };
vertex Screen screen(uint i [[vertex_id]]) {
    constexpr float2 corners[] = {float2(-1,-1), float2(3,-1), float2(-1,3)};
    return {float4(corners[i], 0, 1), corners[i]};
}
float3 pointLight(float3 p, float3 n, float3 lamp, float3 tint) {
    float3 delta = lamp - p;
    float d2 = max(dot(delta, delta), 0.001);
    return tint * max(dot(n, delta * rsqrt(d2)), 0.0) / (1.0 + 0.48*d2);
}
fragment float4 illuminate(Screen in [[stage_in]], constant float4& frame [[buffer(0)]],
                           texture2d<float> albedo [[texture(0)]], texture2d<float> geometry [[texture(1)]],
                           depth2d<float> shadow [[texture(2)]], sampler compare [[sampler(0)]]) {
    float2 xy = in.xy * frame.xy;
    float2 uv = xy * float2(0.5, -0.5) + 0.5;
    constexpr sampler nearest(coord::normalized, address::clamp_to_edge, filter::nearest);
    float4 g = geometry.sample(nearest, uv);
    float3 sky = mix(float3(0.029, 0.038, 0.078), float3(0.09, 0.125, 0.18), saturate(in.xy.y*0.5 + 0.5));
    if (all(g.xyz == 0.0) || any(abs(xy) >= 1.0)) return float4(sky, 1);
    float3 p = right*(7.0*xy.x) + up*(7.0*xy.y) + towardEye*(16.0-g.w);
    float3 n = normalize(g.xyz);
    float4 sun = sunClip(p);
    float diffuse = saturate(dot(n, normalize(float3(-sunSlope.x, 1, -sunSlope.y))));
    float bias = 0.002 + 0.002/max(diffuse, 0.08);
    float visible = shadow.sample_compare(compare, sun.xy*float2(0.5,-0.5)+0.5, sun.z-bias);
    float3 light = float3(0.085, 0.11, 0.17) + float3(0.49, 0.42, 0.33)*diffuse*visible;
    float3 amber = float3(3.2*frame.z, 3.3, 2.8*frame.w);
    float3 blue = float3(-3.2*frame.z, 2.8, -2.8*frame.w);
    light += pointLight(p, n, amber, float3(7.5, 1.4, 0.20));
    light += pointLight(p, n, blue, float3(0.18, 3.2, 8.0));
    return float4(sqrt(saturate(albedo.sample(nearest, uv).rgb * light)), 1);
}
]=]

local meshOptions = {
    depth = "less",
    vertexLayout = {stride = 24, attributes = {{format="float3"}, {format="float3", offset=12}}},
    instanceLayout = {stride = 28, attributes = {{format="float4"}, {format="float3", offset=16}}}
}
local caster = metal.makeDepthPipelineState(source, "caster", meshOptions)
meshOptions.colorFormats = {"bgra8Unorm", "rgba16Float"}
local camera = metal.makeRenderPipelineState(source, "camera", "record", meshOptions)
local lighting = metal.makeRenderPipelineState(source, "screen", "illuminate")
local compare = metal.makeSamplerState("linear", "clampToEdge", "lessEqual")

-- One flat-shaded hexagonal prism, including its lid, shared by every instance.
local vertices = {}
local function vertex(x, y, z, nx, ny, nz)
    vertices[#vertices+1] = string.pack("<ffffff", x, y, z, nx, ny, nz)
end
for side = 0, 5 do
    local a, b = side*math.pi/3, (side+1)*math.pi/3
    local x, z, xx, zz = math.cos(a), math.sin(a), math.cos(b), math.sin(b)
    local nx, nz = math.cos((a+b)/2), math.sin((a+b)/2)
    vertex(x,0,z,nx,0,nz); vertex(xx,0,zz,nx,0,nz); vertex(xx,1,zz,nx,0,nz)
    vertex(x,0,z,nx,0,nz); vertex(xx,1,zz,nx,0,nz); vertex(x,1,z,nx,0,nz)
    vertex(0,1,0,0,1,0); vertex(x,1,z,0,1,0); vertex(xx,1,zz,0,1,0)
end
local mesh = metal.makeBuffer(table.concat(vertices))
local instances = {string.pack("<fffffff", 0, 0, 6.2, 0.04, 0.22, 0.26, 0.32)}
for q = -3, 3 do
    for r = -3, 3 do
        if math.abs(q+r) <= 3 then
            local x, z = 1.04*q, 1.2*(r + q/2)
            local ridge = math.exp(-0.12*(x*x + z*z))
            local height = 0.3 + ridge*(1.9 + math.cos(2.5*q + 1.4*r))
            local shade = 0.40 + 0.16*ridge
            instances[#instances+1] = string.pack("<fffffff", x, z, 0.65, height, shade, shade*0.94, shade*0.89)
        end
    end
end
local columns = metal.makeBuffer(table.concat(instances))
local function drawScene(e)
    e:setVertexBuffer(0, mesh)
    e:setVertexBuffer(1, columns)
    e:drawPrimitives("triangle", 0, #vertices, #instances)
end

local size = 512
local shadow = metal.makeDepthTexture(size, size)
local albedo = metal.makeRenderTexture(size, size, "bgra8Unorm")
local normalDepth = metal.makeRenderTexture(size, size, "rgba16Float")
metal.renderDepth(caster, shadow, drawScene)
metal.renderInto(camera, {albedo, normalDepth}, drawScene, "clear")

local function drawFrame(frame, present)
    local angle = frame.elapsed * 0.6
    local params = string.pack("<ffff", math.max(1, frame.width/frame.height), math.max(1, frame.height/frame.width),
        math.cos(angle), math.sin(angle))
    local draw = present or metal.present
    draw(lighting, function(e)
        e:setFragmentBytes(0, params)
        e:setFragmentTexture(0, albedo)
        e:setFragmentTexture(1, normalDepth)
        e:setFragmentTexture(2, shadow)
        e:setFragmentSamplerState(0, compare)
        e:drawPrimitives("triangle", 0, 3)
    end)
end

function render()
    return ui.canvas{ id = "deferred", height = 320, on_frame = drawFrame }
end
