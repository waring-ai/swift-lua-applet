-- Fly through 3,584 rocks. GPU culling builds two lists in camera space every frame.
local rockCount = 3584
local source = [=[
#include <metal_stdlib>
using namespace metal;

kernel void resetCounts(device uint* counts [[buffer(0)]]) {
    counts[0] = 0;
    counts[1] = 0;
}

kernel void classify(device const float4* rocks [[buffer(0)]], device float4* nearRocks [[buffer(1)]],
                     device float4* farRocks [[buffer(2)]], device atomic_uint* counts [[buffer(3)]],
                     constant float4& camera [[buffer(4)]], uint i [[thread_position_in_grid]]) {
    float4 rock = rocks[i];
    float z = rock.z - camera.z;
    z -= 96.0 * floor(z / 96.0);
    float3 p = float3(rock.xy - camera.xy, z);
    float2 halfFov = float2(0.62 * camera.w, 0.62);
    float2 margin = rock.w * sqrt(1.0 + halfFov * halfFov);
    if (z + rock.w < 0.6 || z - rock.w > 62.0 || any(abs(p.xy) > z * halfFov + margin)) return;
    uint lod = z < 22.0 ? 0 : 1;
    uint slot = atomic_fetch_add_explicit(&counts[lod], 1u, memory_order_relaxed);
    if (lod == 0) nearRocks[slot] = float4(p, rock.w);
    else farRocks[slot] = float4(p, rock.w);
}

struct MeshInput { float3 p [[attribute(0)]]; float3 n [[attribute(1)]]; float4 rock [[attribute(2)]]; };
struct BillboardInput { float4 rock [[attribute(0)]]; };
struct Surface { float4 p [[position]]; float3 normal; float radius; float2 uv; };

float4 project(float3 p, float aspect) {
    constexpr float nearPlane = 0.6, farPlane = 62.0;
    return float4(p.x / (0.62 * aspect), p.y / 0.62,
                  (p.z - nearPlane) * farPlane / (farPlane - nearPlane), p.z);
}
float3 orient(float3 v, float radius) {
    float a = radius * 39.0;
    return float3(cos(a)*v.x + sin(a)*v.z, v.y, cos(a)*v.z - sin(a)*v.x);
}
vertex Surface mesh(MeshInput v [[stage_in]], constant float& aspect [[buffer(2)]]) {
    float3 p = v.rock.xyz + v.rock.w * orient(v.p, v.rock.w);
    return {project(p, aspect), orient(v.n, v.rock.w), v.rock.w, float2(0)};
}
vertex Surface billboard(BillboardInput v [[stage_in]], uint i [[vertex_id]], constant float& aspect [[buffer(2)]]) {
    constexpr float2 corners[] = { {-1,-1},{1,-1},{1,1}, {-1,-1},{1,1},{-1,1} };
    float2 uv = corners[i];
    float3 p = v.rock.xyz + float3(uv * float2(0.95, 0.8) * v.rock.w, 0);
    return {project(p, aspect), float3(0), v.rock.w, uv};
}
float4 stone(float3 n, float r) {
    float3 pigment = mix(float3(0.34,0.28,0.24), float3(0.72,0.52,0.34), fract(r * 37.1));
    float sun = saturate(dot(n, normalize(float3(-0.65,0.72,-0.5))));
    float sky = saturate(dot(n, normalize(float3(0.7,-0.15,-0.5))));
    return float4(pigment * (0.16 + 1.18 * sun) + float3(0.09,0.14,0.23) * sky, 1);
}
fragment float4 facets(Surface s [[stage_in]]) { return stone(normalize(s.normal), s.radius); }
fragment float4 distant(Surface s [[stage_in]]) {
    float d = dot(s.uv,s.uv);
    if (d > 1.0) discard_fragment();
    return stone(float3(s.uv, -sqrt(max(0.0,1.0-d))), s.radius);
}
]=]

local function makeMesh()
    local t = (1 + math.sqrt(5)) / 2
    local points = {{-1,t,0},{1,t,0},{-1,-t,0},{1,-t,0},{0,-1,t},{0,1,t},
        {0,-1,-t},{0,1,-t},{t,0,-1},{t,0,1},{-t,0,-1},{-t,0,1}}
    local faces = {{1,12,6},{1,6,2},{1,2,8},{1,8,11},{1,11,12},{2,6,10},{6,12,5},{12,11,3},
        {11,8,7},{8,2,9},{4,10,5},{4,5,3},{4,3,7},{4,7,9},{4,9,10},{5,10,6},{3,5,12},
        {7,3,11},{9,7,8},{10,9,2}}
    for i, p in ipairs(points) do
        local scale = (0.83 + 0.17 * math.sin(i * 5.3)) / math.sqrt(1 + t*t)
        p[1], p[2], p[3] = p[1]*scale, p[2]*scale*0.84, p[3]*scale
    end
    local records = {}
    for _, face in ipairs(faces) do
        local a, b, c = points[face[1]], points[face[2]], points[face[3]]
        local ux, uy, uz = b[1]-a[1], b[2]-a[2], b[3]-a[3]
        local vx, vy, vz = c[1]-a[1], c[2]-a[2], c[3]-a[3]
        local nx, ny, nz = uy*vz-uz*vy, uz*vx-ux*vz, ux*vy-uy*vx
        for _, p in ipairs({a,b,c}) do
            records[#records+1] = string.pack("<ffffff", p[1],p[2],p[3],nx,ny,nz)
        end
    end
    return metal.makeBuffer(table.concat(records))
end

local function seedRocks()
    local seed, records = 24819, {}
    local function random()
        seed = (1664525 * seed + 1013904223) % 4294967296
        return seed / 4294967296
    end
    for i = 1, rockCount do
        local x, y, z = (random()-0.5)*82, (random()-0.5)*39, random()*96
        records[i] = string.pack("<ffff", x, y, z, 0.11 + 0.79*random()^2)
    end
    return metal.makeBuffer(table.concat(records))
end

local reset = metal.makeComputePipelineState(source, "resetCounts")
local cull = metal.makeComputePipelineState(source, "classify")
local instances = {slot = 1, stride = 16, attributes = {{format = "float4"}}}
local mesh = metal.makeRenderPipelineState(source, "mesh", "facets", {depth = "less", instanceLayout = instances,
    vertexLayout = {slot = 0, stride = 24, attributes = {{format = "float3"}, {format = "float3", offset = 12}}}})
local quad = metal.makeRenderPipelineState(source, "billboard", "distant", {depth = "less", instanceLayout = instances})
local vertices, rocks = makeMesh(), seedRocks()
local empty = string.rep("\0", rockCount * 16)
local nearRocks, farRocks = metal.makeComputeBuffer(empty), metal.makeComputeBuffer(empty)
-- The compute binding contract reserves one counter-sized record per classification thread.
local counts = metal.makeComputeBuffer(string.rep("\0", rockCount * 4))
local nearDraw, farDraw = metal.makeIndirectDraw(0, 60, rockCount), metal.makeIndirectDraw(0, 6, rockCount)

local function fly(frame)
    local time, aspect = frame.elapsed, frame.width / frame.height
    local camera = string.pack("<ffff", 3*math.sin(time*0.23), 1.5*math.sin(time*0.17), (time*4)%96, aspect)
    metal.compute(reset, 1, {[0] = counts})
    metal.compute(cull, rockCount, {[0] = rocks, [1] = nearRocks, [2] = farRocks, [3] = counts, [4] = camera})
    metal.updateIndirectDraw(nearDraw, counts, 0)
    metal.updateIndirectDraw(farDraw, counts, 4)
    metal.present(mesh, function(e)
        e:setVertexBytes(2, string.pack("<f", aspect))
        e:setVertexBuffer(0, vertices)
        e:setVertexBuffer(1, nearRocks)
        e:drawPrimitivesIndirect("triangle", nearDraw)
        e:setRenderPipelineState(quad)
        e:setVertexBuffer(1, farRocks)
        e:drawPrimitivesIndirect("triangle", farDraw)
    end)
end

function render()
    return ui.canvas{id = "asteroids", height = 320, on_frame = fly}
end
