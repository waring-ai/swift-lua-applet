-- Two materials share one mesh and depth attachment. Each second their draw order reverses.
local source = [=[
#include <metal_stdlib>
using namespace metal;
struct Vertex {
    float3 position [[attribute(0)]];
    float2 uv [[attribute(1)]];
    float3 normal [[attribute(2)]];
};
struct Raster {
    float4 position [[position]];
    float2 uv;
    float shade;
};
vertex Raster project(Vertex in [[stage_in]], constant float4& pose [[buffer(1)]]) {
    float s = sin(pose.y), c = cos(pose.y);
    float3 p = in.position;
    p = float3(c * p.x + s * p.z, p.y, c * p.z - s * p.x);
    p.y += 0.4 * pose.x;
    float y = 0.94 * p.y - 0.34 * p.z;
    float z = 0.34 * p.y + 0.94 * p.z;
    float3 n = in.normal;
    n = float3(c * n.x + s * n.z, n.y, c * n.z - s * n.x);
    float shade = 0.53 + 0.47 * saturate(dot(n, normalize(float3(-0.4, 0.9, -0.65))));
    return {float4((p.x + pose.x) * pose.z, y * pose.w, 0.5 + 0.45 * z, 1), in.uv, shade};
}
fragment float4 checkerboard(Raster in [[stage_in]], texture2d<float> image [[texture(0)]],
                             sampler filtering [[sampler(0)]]) {
    return float4(float3(0.95, 0.3, 0.2) * in.shade, 1) * image.sample(filtering, in.uv);
}
fragment float4 stripes(Raster in [[stage_in]]) {
    float band = fract((in.uv.x + in.uv.y) * 3) < 0.5 ? 0.65 : 1.0;
    return float4(float3(0.15, 0.8, 0.85) * band * in.shade, 1);
}
]=]

local layout = {stride = 32, attributes = {
    {format = "float3", offset = 0}, {format = "float2", offset = 12}, {format = "float3", offset = 20}
}}
local function makeMaterials(depth)
    local options = {vertexLayout = layout, depth = depth}
    return {
        checker = metal.makeRenderPipelineState(source, "project", "checkerboard", options),
        stripes = metal.makeRenderPipelineState(source, "project", "stripes", options)
    }
end
local materials = makeMaterials("less")
local corners = {
    {-1,-1,-1}, {1,-1,-1}, {1,1,-1}, {-1,1,-1},
    {-1,-1, 1}, {1,-1, 1}, {1,1, 1}, {-1,1, 1}
}
local faces = {{1,2,3,4}, {6,5,8,7}, {5,1,4,8}, {2,6,7,3}, {4,3,7,8}, {5,6,2,1}}
local normals = {{0,0,-1}, {0,0,1}, {-1,0,0}, {1,0,0}, {0,1,0}, {0,-1,0}}
local uv = {{0,0}, {1,0}, {1,1}, {0,1}}
local vertices, indices = {}, {}
for face, cornersOnFace in ipairs(faces) do
    for i, corner in ipairs(cornersOnFace) do
        local p = corners[corner]
        local n = normals[face]
        vertices[#vertices + 1] = string.pack("<ffffffff",
            p[1]*0.42, p[2]*0.42, p[3]*0.42, uv[i][1], uv[i][2], n[1], n[2], n[3])
    end
    local base = (face - 1) * 4
    indices[face] = string.pack("<I2I2I2I2I2I2", base, base+1, base+2, base, base+2, base+3)
end
local mesh = metal.makeBuffer(table.concat(vertices))
local elements = metal.makeBuffer(table.concat(indices))
local white, gray = string.char(255,255,255,255), string.char(156,156,156,255)
local checker = metal.makeTexture(2, 2, white .. gray .. gray .. white)
local sampler = metal.makeSamplerState("nearest")

local function drawCubes(encoder, width, height, reverse, shaders)
    encoder:setVertexBuffer(0, mesh)
    encoder:setFragmentTexture(0, checker)
    encoder:setFragmentSamplerState(0, sampler)
    local function cube(x, angle)
        encoder:setVertexBytes(1, string.pack("ffff", x, angle, math.min(1, height/width), math.min(1, width/height)))
        encoder:drawIndexedPrimitives("triangle", 36, "uint16", elements)
    end
    if reverse then
        cube(0.25, -0.56)
        encoder:setRenderPipelineState(shaders.checker)
        cube(-0.25, 0.42)
    else
        cube(-0.25, 0.42)
        encoder:setRenderPipelineState(shaders.stripes)
        cube(0.25, -0.56)
    end
end

function render()
    return ui.canvas{ id = "cubes", height = 240, on_frame = function(frame)
        local reverse = math.floor(frame.elapsed) % 2 == 1
        metal.present(reverse and materials.stripes or materials.checker, function(encoder)
            drawCubes(encoder, frame.width, frame.height, reverse, materials)
        end)
    end }
end
