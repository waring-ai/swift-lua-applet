-- Draw a 10 by 10 grid from one mesh and one position/color record per cube.
local source = [=[
#include <metal_stdlib>
using namespace metal;
struct Vertex {
    float3 corner [[attribute(0)]];
    float shade [[attribute(1)]];
    float2 center [[attribute(2)]];
    float3 color [[attribute(3)]];
};
struct Raster { float4 position [[position]]; float3 color; };
vertex Raster project(Vertex in [[stage_in]], constant float4& view [[buffer(2)]]) {
    float x = view.z * in.corner.x + view.w * in.corner.z;
    float z = view.z * in.corner.z - view.w * in.corner.x;
    float y = 0.9 * in.corner.y - 0.435 * z;
    float depth = 0.5 + 0.2 * (0.435 * in.corner.y + 0.9 * z);
    float2 xy = (in.center + 0.05 * float2(x, y)) * view.xy;
    return {float4(xy, depth, 1), in.color * in.shade};
}
fragment float4 surface(Raster in [[stage_in]]) { return float4(in.color, 1); }
]=]
local pipeline = metal.makeRenderPipelineState(source, "project", "surface", {
    depth = "less",
    vertexLayout = {stride = 16, attributes = {{format = "float3"}, {format = "float", offset = 12}}},
    instanceLayout = {stride = 20, attributes = {{format = "float2"}, {format = "float3", offset = 8}}}
})

local corners = {
    {-1,-1,-1}, {1,-1,-1}, {1,1,-1}, {-1,1,-1},
    {-1,-1, 1}, {1,-1, 1}, {1,1, 1}, {-1,1, 1}
}
local faces = {{1,2,3,4}, {6,5,8,7}, {5,1,4,8}, {2,6,7,3}, {4,3,7,8}, {5,6,2,1}}
local shades = {1, 0.65, 0.72, 0.78, 0.92, 0.58}
local vertices, indices = {}, {}
for face, quad in ipairs(faces) do
    for _, corner in ipairs(quad) do
        local p = corners[corner]
        vertices[#vertices + 1] = string.pack("<ffff", p[1], p[2], p[3], shades[face])
    end
    local i = (face - 1) * 4
    indices[face] = string.pack("<I2I2I2I2I2I2", i, i+1, i+2, i, i+2, i+3)
end
local mesh = metal.makeBuffer(table.concat(vertices))
local elements = metal.makeBuffer(table.concat(indices))

local function instanceRecord(row, column)
    local x, y = (column - 4.5) / 5, (4.5 - row) / 5
    return string.pack("<fffff", x, y, (column + 1) / 10, (row + 1) / 10, 0.8 - 0.05 * column)
end
local records = {}
for row = 0, 9 do
    for column = 0, 9 do records[#records + 1] = instanceRecord(row, column) end
end
local instances = metal.makeBuffer(table.concat(records))

local function bindScene(encoder, frame)
    local angle = 0.55 + frame.elapsed * 0.5
    encoder:setVertexBytes(2, string.pack("<ffff", math.min(1, frame.height / frame.width),
        math.min(1, frame.width / frame.height), math.cos(angle), math.sin(angle)))
    encoder:setVertexBuffer(0, mesh)
end

-- Only the 12 color bytes in the selected cube's 20-byte record change.
local accentRow, accentColumn = 4, 5
local colorOffset = (accentRow * 10 + accentColumn) * 20 + 8
local originalColor = instanceRecord(accentRow, accentColumn):sub(9)
local accented = false

local function drawGrid(frame, accent)
    if accent ~= accented then
        instances:write(colorOffset, accent and string.pack("<fff", 1, 0.9, 0.15) or originalColor)
        accented = accent
    end
    metal.present(pipeline, function(encoder)
        bindScene(encoder, frame)
        encoder:setVertexBuffer(1, instances)
        encoder:drawIndexedPrimitives("triangle", 36, "uint16", elements, 0, 100)
    end)
end

function render()
    return ui.canvas{ id = "grid", height = 300, on_frame = function(frame)
        drawGrid(frame, math.floor(frame.elapsed) % 2 == 1)
    end }
end
