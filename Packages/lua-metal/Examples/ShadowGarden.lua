-- An orbiting directional light casts shadows from one instanced cube mesh.
local source = [=[
#include <metal_stdlib>
using namespace metal;
struct Vertex {
    float3 corner [[attribute(0)]];
    float3 normal [[attribute(1)]];
    float4 box [[attribute(2)]]; // center x/z, half-width, height
    float3 color [[attribute(3)]];
};
struct Raster { float4 position [[position]]; float3 world; float3 normal; float3 color; };
float3 worldPoint(Vertex v) {
    return float3(v.box.x + v.box.z*v.corner.x, v.box.w*v.corner.y, v.box.y + v.box.z*v.corner.z);
}
float4 lightClip(float3 world, float2 slope) {
    return float4((world.xz + slope*world.y) / 6.0, 0.85 - 0.25*world.y, 1);
}
vertex float4 caster(Vertex v [[stage_in]], constant float4& view [[buffer(2)]]) {
    return lightClip(worldPoint(v), view.zw);
}
vertex Raster camera(Vertex v [[stage_in]], constant float4& view [[buffer(2)]]) {
    float3 world = worldPoint(v);
    float2 xy = world.xz + float2(0.35, 0.55)*world.y;
    return {float4(xy * view.xy / 4.5, 0.85 - 0.25*world.y, 1), world, v.normal, v.color};
}
fragment float4 surface(Raster in [[stage_in]], constant float4& view [[buffer(2)]],
                        depth2d<float> shadow [[texture(0)]], sampler compare [[sampler(0)]]) {
    float4 light = lightClip(in.world, view.zw);
    float2 uv = light.xy * float2(0.5, -0.5) + 0.5;
    float diffuse = saturate(dot(in.normal, normalize(float3(-view.z, 1, -view.w))));
    // Allow neighboring shadow texels to fall on a steeply sloped face.
    float bias = 0.003 + 0.004 / max(diffuse, 0.08);
    float visible = shadow.sample_compare(compare, uv, light.z - bias);
    return float4(in.color * (0.25 + 0.75*diffuse*visible), 1);
}
]=]
local options = {
    depth = "less",
    vertexLayout = {stride = 24, attributes = {{format="float3"}, {format="float3", offset=12}}},
    instanceLayout = {stride = 28, attributes = {{format="float4"}, {format="float3", offset=16}}}
}
local caster = metal.makeDepthPipelineState(source, "caster", options)
local camera = metal.makeRenderPipelineState(source, "camera", "surface", options)
local map = metal.makeDepthTexture(512, 512)
local compare = metal.makeSamplerState("linear", "clampToEdge", "lessEqual")

local corners = {
    {-1,0,-1}, {1,0,-1}, {1,1,-1}, {-1,1,-1},
    {-1,0,1}, {1,0,1}, {1,1,1}, {-1,1,1}
}
local faces = {
    {{1,2,3,4}, {0,0,-1}}, {{5,6,7,8}, {0,0,1}}, {{1,5,8,4}, {-1,0,0}},
    {{2,6,7,3}, {1,0,0}}, {{4,3,7,8}, {0,1,0}}, {{1,2,6,5}, {0,-1,0}}
}
local vertices, indices = {}, {}
for face, data in ipairs(faces) do
    local normal = data[2]
    for _, index in ipairs(data[1]) do
        local p = corners[index]
        vertices[#vertices+1] = string.pack("<ffffff", p[1], p[2], p[3], normal[1], normal[2], normal[3])
    end
    local i = (face-1)*4
    indices[face] = string.pack("<I2I2I2I2I2I2", i, i+1, i+2, i, i+2, i+3)
end
local mesh = metal.makeBuffer(table.concat(vertices))
local elements = metal.makeBuffer(table.concat(indices))
local records = {}
for row = -1, 1 do
    for column = -1, 1 do
        local height = 1 + 0.20*row - 0.12*column
        records[#records+1] = string.pack("<fffffff", column*2.35, row*2.35 + 0.85*column, 0.32, height,
            0.84 + 0.08*column, 0.49 + 0.1*row, 0.27)
    end
end
local cubes = metal.makeBuffer(table.concat(records))
local floor = metal.makeBuffer(string.pack("<fffffff", 0, 0, 4.25, 0, 0.62, 0.77, 0.75))

local function draw(encoder, view, objects, count)
    encoder:setVertexBytes(2, view)
    encoder:setVertexBuffer(0, mesh)
    encoder:setVertexBuffer(1, objects)
    encoder:drawIndexedPrimitives("triangle", 36, "uint16", elements, 0, count)
end

local function drawFrame(frame, present)
    present = present or metal.present
    local angle = frame.elapsed * 0.6
    local view = string.pack("<ffff", math.min(1, frame.height/frame.width), math.min(1, frame.width/frame.height),
        1.2*math.cos(angle), 0.9*math.sin(angle) + 0.18)
    metal.renderDepth(caster, map, function(e) draw(e, view, cubes, #records) end)
    present(camera, function(e)
        e:setFragmentBytes(2, view)
        e:setFragmentTexture(0, map)
        e:setFragmentSamplerState(0, compare)
        draw(e, view, floor, 1)
        draw(e, view, cubes, #records)
    end)
end

function render()
    return ui.canvas{ id = "shadows", height = 320, on_frame = drawFrame }
end
