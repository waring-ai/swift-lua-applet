if not metal.supportsRaytracing() then
    function render()
        return ui.text{"Prism Sanctuary requires a GPU with Metal ray tracing."}
    end
    return
end

-- Prism Sanctuary: real-time shallow-water PDE, hardware HDR spectral caustic
-- rasterization + 5-band prism photon splats, BVH ray tracing with multi-bounce
-- Cauchy dispersion, and BVH-shadowed 3D volumetric god rays.
-- All coordinates are in sanctuary scene units: Y is up, resting water is at y = 0.

local tau, sin, cos, sqrt = 2 * math.pi, math.sin, math.cos, math.sqrt
local maxWidth, maxHeight = 1024, 640
local waveRes = 256
local causticRes = 512

local MAT_TRAVERTINE = 1
local MAT_NERO = 2
local MAT_GOLD = 3
local MAT_CRYSTAL = 4
local MAT_ORB = 5

local DET_NONE = 0
local DET_BASIN = 1
local DET_FLUTED = 2
local DET_OCULUS = 3
local DET_PIER = 4
local DET_GIMBAL = 5

local atlas, meshRows = {}, 0

local function turned(stations, slices, fluteCount, fluteDepth)
    local vertices, row = {}, {}
    local fCount = fluteCount or 0
    local fDepth = fluteDepth or 0.0
    for j = 1, #stations - 1 do
        local a, b = stations[j], stations[j + 1]
        local dr, dy = b[1] - a[1], b[2] - a[2]
        local l = sqrt(dr * dr + dy * dy)
        if l < 1e-6 then l = 1e-6 end
        local matOverride = a[3] or 0
        row[#row + 1] = string.char(
            matOverride,
            math.floor(127.5 - 127.5 * dr / l + 0.5),
            math.floor(127.5 + 127.5 * dy / l + 0.5),
            255
        )
        local function point(station, i)
            local angle = tau * i / slices
            local r = station[1]
            if fCount > 0 and station[4] then
                local flute = math.max(0.0, sin(angle * fCount * 0.5) ^ 2)
                r = r - fDepth * (1.0 - flute) * station[4]
            end
            return string.pack("<fff", r * cos(angle), station[2], r * sin(angle))
        end
        for i = 0, slices - 1 do
            local p, q, r, s = point(a, i), point(b, i), point(b, i + 1), point(a, i + 1)
            vertices[#vertices + 1] = p .. q .. r .. p .. r .. s
        end
    end
    atlas[#atlas + 1] = table.concat(row) .. string.rep("\0", 4 * (64 - #row))
    local mesh = {
        as = metal.makeTriangleAccelerationStructure(table.concat(vertices)),
        row = meshRows,
        slices = slices,
    }
    meshRows = meshRows + 1
    return mesh
end

local function makeBoxMesh(hx, hy, hz)
    local x0, x1 = -hx, hx
    local y0, y1 = -hy, hy
    local z0, z1 = -hz, hz
    local function v(x, y, z) return string.pack("<fff", x, y, z) end
    local function quad(a, b, c, d) return a .. b .. c .. a .. c .. d end
    local p000, p100, p110, p010 = v(x0, y0, z0), v(x1, y0, z0), v(x1, y1, z0), v(x0, y1, z0)
    local p001, p101, p111, p011 = v(x0, y0, z1), v(x1, y0, z1), v(x1, y1, z1), v(x0, y1, z1)
    local tris = {
        quad(p001, p101, p111, p011), -- +Z
        quad(p100, p000, p010, p110), -- -Z
        quad(p101, p100, p110, p111), -- +X
        quad(p000, p001, p011, p010), -- -X
        quad(p011, p111, p110, p010), -- +Y
        quad(p000, p100, p101, p001), -- -Y
    }
    return {
        as = metal.makeTriangleAccelerationStructure(table.concat(tris)),
        row = 0,
        slices = 1,
    }
end

-- Stepped Roman sunken pool basin, promenade deck, and courtyard parapet.
-- Matches analytical floorHeight(r) in the caustic and raytrace shaders.
local poolBasin = turned({
    {6.45, -1.40}, {6.45, 0.20}, {6.38, 0.20}, {6.38, 1.45}, {6.34, 1.50},
    {5.92, 1.50}, {5.88, 1.45}, {5.88, 0.20},
    {3.72, 0.20}, {3.68, 0.26}, {3.47, 0.26}, {3.44, 0.22},
    {3.44, -0.38}, {3.41, -0.40}, {3.07, -0.40}, {3.04, -0.43},
    {3.04, -0.80}, {3.01, -0.82}, {2.67, -0.82}, {2.64, -0.85},
    {2.64, -1.23}, {2.61, -1.25}, {1.14, -1.25}, {1.11, -1.22},
    {1.11, -0.78}, {1.08, -0.76}, {0.74, -0.76}, {0.71, -0.73},
    {0.71, -0.36}, {0.68, -0.34}, {0.58, -0.34, MAT_GOLD}, {0.50, -0.34},
    {0.0, -0.34},
}, 96)

-- Fluted classical travertine column (48 slices, 16 flutes along the shaft, y=0.20..3.95).
local columnMesh = turned({
    {0.0, 0.0}, {0.40, 0.0}, {0.40, 0.12}, {0.35, 0.16}, {0.35, 0.24},
    {0.31, 0.30}, {0.30, 0.38, 0, 0.2}, {0.29, 0.65, 0, 1.0}, {0.28, 1.55, 0, 1.0},
    {0.265, 2.55, 0, 1.0}, {0.25, 3.35, 0, 0.9}, {0.25, 3.55},
    {0.29, 3.63}, {0.34, 3.74}, {0.39, 3.82}, {0.39, 3.96}, {0.0, 3.96},
}, 48, 16, 0.022)

-- Coffered sunlit oculus roof & upper drum (opening r = 2.15, framing dramatic god-ray shafts).
local oculusMesh = turned({
    {2.15, 4.18}, {2.18, 4.12}, {2.45, 4.12}, {2.52, 4.22},
    {3.35, 4.22}, {3.45, 4.06}, {4.35, 4.06}, {4.45, 4.18},
    {5.85, 4.18}, {5.95, 4.04}, {6.42, 4.04}, {6.45, 4.14},
    {6.45, 5.15}, {6.35, 5.22}, {2.25, 5.22}, {2.15, 5.08}, {2.15, 4.18},
}, 72)

-- Radial stone arch ribs jutting into the oculus edge to carve distinct crepuscular shafts.
local ribMesh = makeBoxMesh(0.18, 0.22, 1.35)

-- Outer Nero Marquina pilaster piers behind the colonnade.
local pierMesh = makeBoxMesh(0.28, 1.36, 0.28)

-- Smooth 12-station toroidal brushed gold astrolabe gimbal ring.
local gimbalMesh = turned({
    {0.945, -0.028}, {0.975, -0.026}, {0.996, -0.014}, {1.002, 0.0},
    {0.996, 0.014}, {0.975, 0.026}, {0.945, 0.028}, {0.922, 0.016},
    {0.916, 0.0}, {0.922, -0.016}, {0.945, -0.028},
}, 96)

-- Hero 18-facet hexagonal bipyramid crystal prism in object space.
local crystalR, crystalBeltH, crystalApexH = 0.60, 0.36, 0.88
local crystalVerts, crystalTris, crystalPlanes = {}, {}, {}

local function v3norm(x, y, z)
    local l = sqrt(x * x + y * y + z * z)
    return x / l, y / l, z / l
end

local function addFacetPlane(ax, ay, az, bx, by, bz, cx, cy, cz)
    local ux, uy, uz = bx - ax, by - ay, bz - az
    local vx, vy, vz = cx - ax, cy - ay, cz - az
    local nx, ny, nz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
    local mx, my, mz = (ax + bx + cx) / 3, (ay + by + cy) / 3, (az + bz + cz) / 3
    if nx * mx + ny * my + nz * mz < 0 then
        nx, ny, nz = -nx, -ny, -nz
    end
    nx, ny, nz = v3norm(nx, ny, nz)
    local d = nx * ax + ny * ay + nz * az
    crystalPlanes[#crystalPlanes + 1] = string.pack("<ffff", nx, ny, nz, d)
end

local upperRing, lowerRing = {}, {}
for k = 0, 5 do
    local a = tau * k / 6
    local x, z = crystalR * cos(a), crystalR * sin(a)
    upperRing[k] = {x, crystalBeltH, z}
    lowerRing[k] = {x, -crystalBeltH, z}
end

local function packP(p) return string.pack("<fff", p[1], p[2], p[3]) end

-- Facets 0..5: 6 vertical side quads (12 triangles, prim 0..11)
for k = 0, 5 do
    local kn = (k + 1) % 6
    local u0, l0, l1, u1 = upperRing[k], lowerRing[k], lowerRing[kn], upperRing[kn]
    crystalTris[#crystalTris + 1] = packP(u0) .. packP(l0) .. packP(l1) .. packP(u0) .. packP(l1) .. packP(u1)
    addFacetPlane(u0[1], u0[2], u0[3], l0[1], l0[2], l0[3], l1[1], l1[2], l1[3])
end
-- Facets 6..11: 6 crown triangles (6 triangles, prim 12..17)
for k = 0, 5 do
    local kn = (k + 1) % 6
    local u0, u1 = upperRing[k], upperRing[kn]
    crystalTris[#crystalTris + 1] = packP({0, crystalApexH, 0}) .. packP(u0) .. packP(u1)
    addFacetPlane(0, crystalApexH, 0, u0[1], u0[2], u0[3], u1[1], u1[2], u1[3])
end
-- Facets 12..17: 6 pavilion triangles (6 triangles, prim 18..23)
for k = 0, 5 do
    local kn = (k + 1) % 6
    local l0, l1 = lowerRing[k], lowerRing[kn]
    crystalTris[#crystalTris + 1] = packP({0, -crystalApexH, 0}) .. packP(l1) .. packP(l0)
    addFacetPlane(0, -crystalApexH, 0, l1[1], l1[2], l1[3], l0[1], l0[2], l0[3])
end

local crystalMesh = {
    as = metal.makeTriangleAccelerationStructure(table.concat(crystalTris)),
    row = 0,
    slices = 6,
}
local crystalPlanesBytes = table.concat(crystalPlanes)

-- Analytic unit sphere bounding box for optical glass orbs.
local sphereMesh = {
    as = metal.makeBoundingBoxAccelerationStructure(string.pack("<ffffff", -1, -1, -1, 1, 1, 1)),
    row = 0,
    slices = 0,
}

local profiles = metal.makeTexture(64, meshRows, table.concat(atlas))

local function placementAndInv(x, y, z, sx, sy, sz, tilt, roll, spin)
    local c, s = cos(tilt or 0), sin(tilt or 0)
    local u, v = cos(roll or 0), sin(roll or 0)
    local a, b = cos(spin or 0), sin(spin or 0)
    local r00, r01, r02 = u * a - v * s * b, v * a + u * s * b, -c * b
    local r10, r11, r12 = -v * c, u * c, s
    local r20, r21, r22 = u * b + v * s * a, v * b - u * s * a, c * a
    local fwd = string.pack("<ffffffffffff",
        sx * r00, sx * r01, sx * r02,
        sy * r10, sy * r11, sy * r12,
        sz * r20, sz * r21, sz * r22,
        x, y, z
    )
    -- Exact inverse for uniform scale s = sx = sy = sz (used for hero crystal).
    local is = 1.0 / sx
    local ix = -(r00 * x + r01 * y + r02 * z) * is
    local iy = -(r10 * x + r11 * y + r12 * z) * is
    local iz = -(r20 * x + r21 * y + r22 * z) * is
    local inv = string.pack("<ffffffffffff",
        is * r00, is * r10, is * r20,
        is * r01, is * r11, is * r21,
        is * r02, is * r12, is * r22,
        ix, iy, iz
    )
    local objToWorld = string.pack("<ffffffffffff",
        sx * r00, sx * r01, sx * r02,
        sy * r10, sy * r11, sy * r12,
        sz * r20, sz * r21, sz * r22,
        x, y, z
    )
    return fwd, inv, objToWorld
end

local crystalWorldToObj, crystalObjToWorld

local function buildPose(t, setup)
    local transforms, instances, metas = {}, {}, {}
    local function add(mesh, material, detail, x, y, z, sx, sy, sz, tilt, roll, spin)
        local fwd, inv, o2w = placementAndInv(x, y, z, sx, sy, sz, tilt, roll, spin)
        transforms[#transforms + 1] = fwd
        if setup then
            instances[#instances + 1] = mesh.as
            -- bgra8Unorm byte order: b = detail, g = profile row, r = material, a = slices.
            metas[#metas + 1] = string.char(detail, mesh.row, material, mesh.slices)
        end
        return inv, o2w
    end

    -- 1. Stepped travertine pool basin + promenade + parapet.
    add(poolBasin, MAT_TRAVERTINE, DET_BASIN, 0, 0, 0, 1, 1, 1)

    -- 2. Eight fluted travertine columns around the pool (yaw=0 looks cleanly between columns).
    for k = 0, 7 do
        local a = (k + 0.5) * tau / 8
        local cx, cz = 4.45 * cos(a), 4.45 * sin(a)
        add(columnMesh, MAT_TRAVERTINE, DET_FLUTED, cx, 0.20, cz, 1, 1, 1, 0, 0, -a)
        -- Radial arch rib reaching into the oculus opening to carve crepuscular light shafts.
        local rx, rz = 3.10 * cos(a), 3.10 * sin(a)
        add(ribMesh, MAT_TRAVERTINE, DET_NONE, rx, 4.18, rz, 1, 1, 1, 0, 0, -a + math.pi * 0.5)
        -- Outer Nero Marquina pilaster pier framing sunlit colonnade bays.
        local px, pz = 6.14 * cos(a), 6.14 * sin(a)
        add(pierMesh, MAT_NERO, DET_PIER, px, 2.78, pz, 1, 1, 1, 0, 0, -a)
    end

    -- 3. Sunlit coffered oculus roof.
    add(oculusMesh, MAT_TRAVERTINE, DET_OCULUS, 0, 0, 0, 1, 1, 1)

    -- 4. Gold astrolabe collar + dark Nero plinth ring under central altar.
    add(gimbalMesh, MAT_GOLD, DET_GIMBAL, 0, -0.325, 0, 0.62, 0.80, 0.62)

    -- 5. Hero 18-facet floating optical crystal prism.
    local cy = 1.46 + 0.055 * sin(t * 0.85)
    local cTilt = 0.26 + 0.08 * sin(t * 0.43)
    local cRoll = 0.14 * cos(t * 0.37)
    local cSpin = t * 0.34
    crystalWorldToObj, crystalObjToWorld = add(crystalMesh, MAT_CRYSTAL, DET_NONE, 0, cy, 0, 1.0, 1.0, 1.0, cTilt, cRoll, cSpin)

    -- 6. Two counter-rotating brushed gold gimbal rings around the crystal.
    local g1Tilt, g1Roll, g1Spin = 0.42, 0.28 * sin(t * 0.31), -t * 0.45
    add(gimbalMesh, MAT_GOLD, DET_GIMBAL, 0, cy, 0, 1.02, 1.02, 1.02, g1Tilt, g1Roll, g1Spin)
    local g2Tilt, g2Roll, g2Spin = -0.58, 0.44 + 0.22 * cos(t * 0.29), t * 0.38
    add(gimbalMesh, MAT_GOLD, DET_GIMBAL, 0, cy, 0, 1.18, 1.18, 1.18, g2Tilt, g2Roll, g2Spin)

    -- 7. Two large half-submerged glass orbs magnifying underwater caustics + 3 orbiting crystal beads.
    add(sphereMesh, MAT_ORB, DET_NONE, -1.78, -0.05, -0.95, 0.35, 0.35, 0.35)
    add(sphereMesh, MAT_ORB, DET_NONE, 1.72, -0.05, -1.10, 0.33, 0.33, 0.33)
    for b = 0, 2 do
        local ba = t * 0.52 + b * tau / 3
        local bx = 1.14 * cos(ba)
        local bz = 1.14 * sin(ba)
        local by = cy + 0.46 * sin(ba * 2.0 + t * 0.4)
        add(sphereMesh, MAT_ORB, DET_NONE, bx, by, bz, 0.115, 0.115, 0.115)
    end

    return table.concat(transforms), instances, table.concat(metas)
end

local initialTransforms, children, metaBytes = buildPose(0.0, true)
local scene = metal.makeInstanceAccelerationStructure(children, initialTransforms)
local instanceMeta = metal.makeTexture(#children, 1, metaBytes)

-- ============================================================================
-- Shader 1: Shallow-Water Wave PDE + Hardware HDR Caustic Rasterizer
-- ============================================================================
local simAndCausticSource = [=[
#include <metal_stdlib>
using namespace metal;

constant float TAU = 6.28318530718;

float floorHeight(float r) {
    if (r <= 0.71) return -0.34;
    if (r <= 1.11) return -0.76;
    if (r <= 2.64) return -1.25;
    if (r <= 3.04) return -0.82;
    if (r <= 3.44) return -0.40;
    if (r <= 3.72) return 0.26;
    return 0.20;
}

struct WaveParams {
    float4 sim;     // x: time, y: waveEnergy, z: impulseX, w: impulseZ
    float4 impulse; // x: impulseStrength, y: impulseRadius, z: 0, w: 0
};

kernel void seedWave(texture2d<float, access::write> dst [[texture(0)]],
                     uint2 p [[thread_position_in_grid]]) {
    float2 uv = (float2(p) + 0.5) / 256.0;
    float2 xz = (uv - 0.5) * 7.1;
    float r = length(xz);
    float env = smoothstep(3.42, 2.7, r);
    float h = 0.024 * sin(r * 7.8 - 0.4) * exp(-0.14 * r)
            + 0.016 * sin(xz.x * 4.8 + xz.y * 3.4)
            + 0.012 * cos(xz.x * 7.2 - xz.y * 5.6);
    h *= env;
    dst.write(float4(h, h * 0.96, 0.0, 1.0), p);
}

kernel void stepWave(texture2d<float, access::read> src [[texture(0)]],
                     texture2d<float, access::write> dst [[texture(1)]],
                     constant WaveParams& params [[buffer(0)]],
                     uint2 p [[thread_position_in_grid]]) {
    float2 cur = src.read(p).rg;
    float h = cur.r;
    float prev = cur.g;

    float2 uv = (float2(p) + 0.5) / 256.0;
    float2 xz = (uv - 0.5) * 7.1;
    float r = length(xz);

    if (r >= 3.42 || p.x == 0 || p.y == 0 || p.x >= 255 || p.y >= 255) {
        dst.write(float4(0.0, 0.0, 0.0, 1.0), p);
        return;
    }

    float l = src.read(uint2(p.x - 1, p.y)).r;
    float ri = src.read(uint2(p.x + 1, p.y)).r;
    float d = src.read(uint2(p.x, p.y - 1)).r;
    float u = src.read(uint2(p.x, p.y + 1)).r;

    float depth = max(0.18, -floorHeight(r));
    float c2 = mix(0.16, 0.34, smoothstep(0.28, 1.25, depth));
    float lap = (l + ri + d + u - 4.0 * h);

    float damp = mix(0.993, 0.955, smoothstep(3.05, 3.42, r));
    float next = (2.0 * h - prev + c2 * lap) * damp;

    // Gentle continuous sanctuary breeze & harmonic fountain pulse.
    float t = params.sim.x;
    float energy = params.sim.y;
    float2 q1 = xz - float2(1.4 * cos(t * 0.55), 1.4 * sin(t * 0.55));
    float2 q2 = xz - float2(-1.6 * sin(t * 0.42), 1.2 * cos(t * 0.61));
    float breeze = 0.00055 * sin(t * 3.1 + r * 5.0) * exp(-0.35 * r)
                 + 0.00045 * sin(t * 4.7 + dot(xz, float2(3.8, -2.9)))
                 + 0.00060 * exp(-dot(q1, q1) * 9.0) * sin(t * 8.2)
                 + 0.00050 * exp(-dot(q2, q2) * 10.0) * cos(t * 7.4);
    next += breeze * energy;

    // Interactive pointer wave drop.
    if (params.impulse.x > 0.0) {
        float2 dImp = xz - params.sim.zw;
        float rad = params.impulse.y;
        next -= params.impulse.x * exp(-dot(dImp, dImp) / (rad * rad));
    }

    next = clamp(next, -0.075, 0.075);
    dst.write(float4(next, h, 0.0, 1.0), p);
}

struct CausticUniforms {
    float4 sunDispersion;    // xyz: sunDir (toward sun), w: dispersion
    float4 waveScale;        // x: waveEnergy, y: time, z: 0, w: 0
    float4 crystalToObj[3];  // 4x3 rows (world -> crystal obj)
    float4 crystalToWorld[3];// 4x3 rows (crystal obj -> world)
    float4 planes[18];       // nx, ny, nz, d
};

struct CausticVert {
    float4 position [[position]];
    float3 color;
    float2 uv;
};

float sampleWaveTex(texture2d<float> wave, float2 xz) {
    constexpr sampler s(coord::normalized, filter::linear, address::clamp_to_edge);
    float2 uv = xz / 7.1 + 0.5;
    return wave.sample(s, uv).r;
}

float waterDisplacement(texture2d<float> wave, float2 xz, float time, float energy) {
    float h = sampleWaveTex(wave, xz);
    float cap = 0.0032 * energy * (sin(xz.x * 9.5 + xz.y * 6.2 + time * 2.8)
                                 + 0.6 * cos(xz.x * 13.0 - xz.y * 10.5 - time * 3.4));
    float env = smoothstep(3.43, 3.05, length(xz));
    return (h + cap) * env;
}

float3 waterNormalTex(texture2d<float> wave, float2 xz, float time, float energy) {
    float eps = 0.035;
    float hl = waterDisplacement(wave, xz - float2(eps, 0.0), time, energy);
    float hr = waterDisplacement(wave, xz + float2(eps, 0.0), time, energy);
    float hd = waterDisplacement(wave, xz - float2(0.0, eps), time, energy);
    float hu = waterDisplacement(wave, xz + float2(0.0, eps), time, energy);
    return normalize(float3(hl - hr, 2.0 * eps, hd - hu));
}

float3 traceFloor(float3 origin, float3 dir) {
    float t = max(0.0, (-0.34 - origin.y) / min(dir.y, -0.05));
    for (int i = 0; i < 4; i++) {
        float3 p = origin + dir * t;
        float fh = floorHeight(length(p.xz));
        t += (fh - p.y) / min(dir.y, -0.05);
    }
    return origin + dir * max(t, 0.0);
}

// 100 x 100 mesh (20,000 tris = 60,000 vertices) x 3 spectral instances.
vertex CausticVert causticWaterVertex(uint vid [[vertex_id]],
                                      uint iid [[instance_id]],
                                      texture2d<float> wave [[texture(0)]],
                                      constant CausticUniforms& u [[buffer(0)]]) {
    const uint grid = 100;
    uint triId = vid / 3;
    uint corner = vid % 3;
    uint cell = triId >> 1;
    uint upper = triId & 1;
    uint cx = cell % grid;
    uint cz = cell / grid;

    uint2 c00 = uint2(cx, cz);
    uint2 c10 = uint2(cx + 1, cz);
    uint2 c01 = uint2(cx, cz + 1);
    uint2 c11 = uint2(cx + 1, cz + 1);

    uint2 i0 = upper == 0 ? c00 : c11;
    uint2 i1 = upper == 0 ? c10 : c01;
    uint2 i2 = upper == 0 ? c01 : c10;

    float cellSize = 6.84 / float(grid);
    float2 p0 = -3.42 + float2(i0) * cellSize;
    float2 p1 = -3.42 + float2(i1) * cellSize;
    float2 p2 = -3.42 + float2(i2) * cellSize;
    float2 center = (p0 + p1 + p2) / 3.0;

    if (length(center) > 3.38) {
        return {float4(2.0, 2.0, 0.0, 1.0), float3(0.0), float2(0.0)};
    }

    float3 sunDir = normalize(u.sunDispersion.xyz);
    float disp = u.sunDispersion.w;
    float time = u.waveScale.y;
    float energy = u.waveScale.x;

    float ior = 1.334 + disp * (iid == 0 ? -0.018 : (iid == 1 ? 0.0 : 0.022));
    float3 lightDir = -sunDir;

    auto project = [&](float2 xz) -> float3 {
        float h = waterDisplacement(wave, xz, time, energy);
        float3 n = waterNormalTex(wave, xz, time, energy);
        float3 refDir = refract(lightDir, n, 1.0 / ior);
        if (length(refDir) < 1e-4) refDir = lightDir;
        return traceFloor(float3(xz.x, h, xz.y), normalize(refDir));
    };

    float3 f0 = project(p0);
    float3 f1 = project(p1);
    float3 f2 = project(p2);

    float2 eA = p1 - p0, eB = p2 - p0;
    float oldArea = abs(eA.x * eB.y - eA.y * eB.x);
    float2 nA = f1.xz - f0.xz, nB = f2.xz - f0.xz;
    float newArea = abs(nA.x * nB.y - nA.y * nB.x);

    float ratio = clamp(oldArea / max(newArea, oldArea * 0.025), 0.0, 16.0);
    float focus = pow(ratio, 1.32);
    float3 fp = corner == 0 ? f0 : (corner == 1 ? f1 : f2);
    float edgeFade = smoothstep(3.40, 2.95, length(center));

    float3 bandRGB = iid == 0 ? float3(1.24, 0.24, 0.05)
                   : (iid == 1 ? float3(0.14, 1.18, 0.30)
                               : float3(0.08, 0.34, 1.32));
    // When dispersion is 0, all 3 bands land identically so sum ~ warm sunlit white.
    float intensity = focus * edgeFade * 0.58;
    float2 ndc = float2(fp.x / 4.4, -fp.z / 4.4);
    return {float4(ndc, 0.0, 1.0), bandRGB * intensity, float2(0.0)};
}

fragment float4 causticWaterFragment(CausticVert in [[stage_in]]) {
    return float4(in.color, 0.0);
}

// 56 x 56 prism photon grid (3,136 tris = 9,408 verts) x 5 spectral wavelengths.
float3 mul4x3(constant float4 rows[3], float3 p, float w) {
    return float3(dot(rows[0], float4(p, w)), dot(rows[1], float4(p, w)), dot(rows[2], float4(p, w)));
}

bool intersectConvexPrism(float3 ro, float3 rd, constant float4 planes[18],
                          thread float& tMin, thread float& tMax, thread float3& exitN) {
    tMin = -1e6;
    tMax = 1e6;
    int exitIdx = -1;
    for (int i = 0; i < 18; i++) {
        float3 n = planes[i].xyz;
        float d = planes[i].w;
        float denom = dot(n, rd);
        float numer = d - dot(n, ro);
        if (abs(denom) < 1e-6) {
            if (numer < 0.0) return false;
        } else {
            float t = numer / denom;
            if (denom < 0.0) {
                tMin = max(tMin, t);
            } else {
                if (t < tMax) {
                    tMax = t;
                    exitIdx = i;
                }
            }
        }
    }
    if (exitIdx < 0 || tMax <= max(tMin, 0.0)) return false;
    exitN = planes[exitIdx].xyz;
    return true;
}

float fresnelSchlick(float cosTheta, float eta) {
    float r0 = (1.0 - eta) / (1.0 + eta);
    r0 *= r0;
    return r0 + (1.0 - r0) * pow(saturate(1.0 - cosTheta), 5.0);
}

vertex CausticVert causticPrismVertex(uint vid [[vertex_id]],
                                      uint iid [[instance_id]],
                                      constant CausticUniforms& u [[buffer(0)]]) {
    const uint grid = 56;
    uint photonId = vid / 3;
    uint corner = vid % 3;
    uint px = photonId % grid;
    uint pz = photonId / grid;

    float2 gp = ((float2(px, pz) + 0.5) / float(grid) - 0.5) * 1.90;
    float3 sunDir = normalize(u.sunDispersion.xyz);
    float3 worldUp = abs(sunDir.y) < 0.99 ? float3(0, 1, 0) : float3(1, 0, 0);
    float3 sRight = normalize(cross(worldUp, sunDir));
    float3 sUp = cross(sunDir, sRight);

    float3 crystalCenter = float3(u.crystalToWorld[0].w, u.crystalToWorld[1].w, u.crystalToWorld[2].w);
    float3 rayOrgW = crystalCenter + sunDir * 2.2 + sRight * gp.x + sUp * gp.y;
    float3 rayDirW = -sunDir;

    float3 ro = mul4x3(u.crystalToObj, rayOrgW, 1.0);
    float3 rd = normalize(mul4x3(u.crystalToObj, rayDirW, 0.0));

    float tEnter = -1e6, tExit = 1e6;
    float3 dummyN = float3(0.0);
    if (!intersectConvexPrism(ro, rd, u.planes, tEnter, tExit, dummyN) || tEnter < 0.0) {
        return {float4(2.0, 2.0, 0.0, 1.0), float3(0.0), float2(0.0)};
    }

    // Find exact entry facet normal.
    float3 entryP = ro + rd * tEnter;
    float3 entryN = float3(0, 1, 0);
    float bestDist = 1e6;
    for (int i = 0; i < 18; i++) {
        float dist = abs(dot(u.planes[i].xyz, entryP) - u.planes[i].w);
        if (dist < bestDist && dot(u.planes[i].xyz, rd) < 0.0) {
            bestDist = dist;
            entryN = u.planes[i].xyz;
        }
    }

    // 5 Cauchy spectral bands: 645nm (Red), 585nm (Gold), 532nm (Green), 485nm (Cyan), 435nm (Violet).
    constexpr float bandShift[5] = {-1.0, -0.45, 0.05, 0.55, 1.15};
    constexpr float3 bandColor[5] = {
        float3(1.65, 0.12, 0.03),
        float3(1.30, 0.78, 0.06),
        float3(0.14, 1.45, 0.20),
        float3(0.06, 0.85, 1.35),
        float3(0.42, 0.14, 1.65),
    };

    float disp = u.sunDispersion.w;
    float ior = 1.54 + disp * 0.078 * bandShift[iid];

    float3 curP = entryP + rd * 1e-4;
    float3 curD = refract(rd, entryN, 1.0 / ior);
    if (length(curD) < 1e-4) {
        return {float4(2.0, 2.0, 0.0, 1.0), float3(0.0), float2(0.0)};
    }
    curD = normalize(curD);
    float throughput = 1.0 - fresnelSchlick(abs(dot(-rd, entryN)), 1.0 / ior);

    bool exited = false;
    for (int bounce = 0; bounce < 3; bounce++) {
        float t0, t1;
        float3 exitN;
        if (!intersectConvexPrism(curP, curD, u.planes, t0, t1, exitN)) break;
        float3 hitP = curP + curD * t1;
        float3 trans = refract(curD, -exitN, ior);
        if (length(trans) > 1e-4) {
            throughput *= 1.0 - fresnelSchlick(abs(dot(-curD, -exitN)), ior);
            curP = hitP;
            curD = normalize(trans);
            exited = true;
            break;
        }
        curP = hitP - exitN * 1e-4;
        curD = reflect(curD, exitN);
        throughput *= 0.88;
    }

    if (!exited) {
        return {float4(2.0, 2.0, 0.0, 1.0), float3(0.0), float2(0.0)};
    }

    float3 exitPosW = mul4x3(u.crystalToWorld, curP, 1.0);
    float3 exitDirW = normalize(mul4x3(u.crystalToWorld, curD, 0.0));
    if (exitDirW.y >= -0.05) {
        return {float4(2.0, 2.0, 0.0, 1.0), float3(0.0), float2(0.0)};
    }

    // Intersect floor (accounting for water surface refraction inside pool).
    float tWater = (0.0 - exitPosW.y) / exitDirW.y;
    float3 pWater = exitPosW + exitDirW * max(tWater, 0.0);
    float3 floorHit;
    if (length(pWater.xz) < 3.44 && exitPosW.y > 0.0) {
        float3 refWater = normalize(refract(exitDirW, float3(0, 1, 0), 1.0 / 1.334));
        floorHit = traceFloor(pWater, refWater);
    } else {
        floorHit = traceFloor(exitPosW, exitDirW);
    }

    if (length(floorHit.xz) > 4.25) {
        return {float4(2.0, 2.0, 0.0, 1.0), float3(0.0), float2(0.0)};
    }

    float2 centerNDC = float2(floorHit.x / 4.4, -floorHit.z / 4.4);
    float splatR = 0.032;
    constexpr float2 offsets[3] = {
        float2(0.0, 1.1547),
        float2(-1.0, -0.57735),
        float2(1.0, -0.57735),
    };
    float2 uv = offsets[corner];
    float2 ndc = centerNDC + uv * splatR;
    return {float4(ndc, 0.0, 1.0), bandColor[iid] * (throughput * 0.92), uv};
}

fragment float4 causticPrismFragment(CausticVert in [[stage_in]]) {
    float g = exp(-dot(in.uv, in.uv) * 4.0);
    return float4(in.color * g, 0.0);
}
]=]

-- ============================================================================
-- Shader 2: BVH Hardware Ray Tracer + Multi-Bounce Cauchy Dispersion + God Rays
-- ============================================================================
local traceAndDisplaySource = [=[
#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace metal::raytracing;

constant float TAU = 6.28318530718;

constant uint MAT_TRAVERTINE = 1;
constant uint MAT_NERO = 2;
constant uint MAT_GOLD = 3;
constant uint MAT_CRYSTAL = 4;
constant uint MAT_ORB = 5;

constant uint DET_BASIN = 1;
constant uint DET_FLUTED = 2;
constant uint DET_OCULUS = 3;
constant uint DET_GIMBAL = 5;

struct SphereHit {
    bool accepted [[accept_intersection]];
    float t [[distance]];
};

[[intersection(bounding_box, triangle_data, instancing, world_space_data)]]
SphereHit unitSphere(float3 o [[origin]], float3 d [[direction]],
                     float lo [[min_distance]], float hi [[max_distance]]) {
    float a = dot(d, d);
    float b = dot(o, d);
    float disc = b * b - a * (dot(o, o) - 1.0);
    if (disc < 0.0) return {false, 0.0};
    float s = sqrt(disc);
    float t = (-b - s) / a;
    if (t < lo) t = (-b + s) / a;
    return {t >= lo && t <= hi, t};
}

using Table = intersection_function_table<triangle_data, instancing, world_space_data>;
using Scene = instance_acceleration_structure;
using Hit = intersection_result<triangle_data, instancing, world_space_data>;

struct ViewUniforms {
    float4 eyeTime;         // xyz: eye, w: time
    float4 rightDispersion; // xyz: right, w: dispersion
    float4 upWave;          // xyz: up, w: waveEnergy
    float4 fwdMist;         // xyz: forward, w: mist
    float4 sunElev;         // xyz: sunDir, w: sunElevation
    float4 sizeParams;      // x: w, y: h, z: lensScale, w: accumCount
    float4 jitter;          // xy: subpixel jitter, z: 0, w: 0
};

struct CrystalUniforms {
    float4 crystalToObj[3];
    float4 crystalToWorld[3];
    float4 planes[18];
};

float hash12(float2 p) {
    float3 q = fract(p.xyx * float3(0.1031, 0.1030, 0.0973));
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

float hash13(float3 p) {
    p = fract(p * 0.1031);
    p += dot(p, p.zyx + 31.32);
    return fract((p.x + p.y) * p.z);
}

float noise3(float3 p) {
    float3 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float a = mix(mix(hash13(i), hash13(i + float3(1, 0, 0)), f.x),
                  mix(hash13(i + float3(0, 1, 0)), hash13(i + float3(1, 1, 0)), f.x), f.y);
    float b = mix(mix(hash13(i + float3(0, 0, 1)), hash13(i + float3(1, 0, 1)), f.x),
                  mix(hash13(i + float3(0, 1, 1)), hash13(i + float3(1, 1, 1)), f.x), f.y);
    return mix(a, b, f.z);
}

float fbm3(float3 p) {
    float s = 0.0, a = 0.52;
    for (int i = 0; i < 4; i++) {
        s += a * noise3(p);
        p = p * 2.07 + float3(13.1, 7.7, 19.3);
        a *= 0.49;
    }
    return s;
}

float3 mul4x3(constant float4 rows[3], float3 p, float w) {
    return float3(dot(rows[0], float4(p, w)), dot(rows[1], float4(p, w)), dot(rows[2], float4(p, w)));
}

float3 mul3x3(constant float4 rows[3], float3 v) {
    return float3(dot(rows[0].xyz, v), dot(rows[1].xyz, v), dot(rows[2].xyz, v));
}

float waterHeight(texture2d<float> wave, float2 xz, float time, float energy) {
    constexpr sampler s(coord::normalized, filter::linear, address::clamp_to_edge);
    float r = length(xz);
    if (r >= 3.44) return 0.0;
    float h = wave.sample(s, xz / 7.1 + 0.5).r;
    float cap = 0.0032 * energy * (sin(xz.x * 9.5 + xz.y * 6.2 + time * 2.8)
                                 + 0.6 * cos(xz.x * 13.0 - xz.y * 10.5 - time * 3.4));
    return (h + cap) * smoothstep(3.43, 3.05, r);
}

float3 waterNormal(texture2d<float> wave, float2 xz, float time, float energy) {
    float eps = 0.030;
    float hl = waterHeight(wave, xz - float2(eps, 0.0), time, energy);
    float hr = waterHeight(wave, xz + float2(eps, 0.0), time, energy);
    float hd = waterHeight(wave, xz - float2(0.0, eps), time, energy);
    float hu = waterHeight(wave, xz + float2(0.0, eps), time, energy);
    return normalize(float3(hl - hr, 2.0 * eps, hd - hu));
}

bool intersectWater(float3 ro, float3 rd, float maxT, texture2d<float> wave,
                    float time, float energy, thread float& tOut, thread float3& pOut) {
    if (abs(rd.y) < 1e-4) return false;
    float yLo = -0.09, yHi = 0.09;
    float t0 = (yHi - ro.y) / rd.y;
    float t1 = (yLo - ro.y) / rd.y;
    if (t0 > t1) { float tmp = t0; t0 = t1; t1 = tmp; }
    t0 = max(t0, 0.002);
    t1 = min(t1, maxT);
    if (t1 <= t0) return false;

    const int steps = 14;
    float dt = (t1 - t0) / float(steps);
    float prevT = t0;
    float3 prevP = ro + rd * prevT;
    float prevF = prevP.y - waterHeight(wave, prevP.xz, time, energy);

    for (int i = 1; i <= steps; i++) {
        float curT = t0 + dt * float(i);
        float3 curP = ro + rd * curT;
        float curF = curP.y - waterHeight(wave, curP.xz, time, energy);
        if (prevF * curF <= 0.0) {
            float lo = prevT, hi = curT;
            for (int b = 0; b < 4; b++) {
                float mid = 0.5 * (lo + hi);
                float3 mp = ro + rd * mid;
                float mf = mp.y - waterHeight(wave, mp.xz, time, energy);
                if (prevF * mf <= 0.0) {
                    hi = mid;
                } else {
                    lo = mid;
                    prevF = mf;
                }
            }
            float hitT = 0.5 * (lo + hi);
            float3 hp = ro + rd * hitT;
            if (length(hp.xz) < 3.44) {
                tOut = hitT;
                pOut = hp;
                return true;
            }
        }
        prevT = curT;
        prevF = curF;
    }
    return false;
}

float3 sampleSky(float3 d, float3 sunDir) {
    float up = saturate(d.y);
    float3 zenith = float3(0.025, 0.09, 0.30);
    float3 midSky = float3(0.10, 0.26, 0.56);
    float3 horizon = float3(0.32, 0.44, 0.58);
    float3 sky = mix(horizon, midSky, pow(up, 0.55));
    sky = mix(sky, zenith, smoothstep(0.16, 0.80, up));

    float mu = max(dot(d, sunDir), 0.0);
    // Warm golden-hour Mie scatter + crisp solar disk.
    sky += float3(0.75, 0.52, 0.28) * pow(mu, 10.0) * 0.38;
    sky += float3(1.2, 0.90, 0.52) * pow(mu, 180.0) * 1.4;
    float sunDisk = smoothstep(0.99935, 0.99975, mu);
    sky += float3(18.0, 14.0, 9.0) * sunDisk;
    return sky;
}

float3 sampleCaustics(texture2d<float> causticMap, float2 xz) {
    constexpr sampler s(coord::normalized, filter::linear, address::clamp_to_edge);
    float2 uv = xz / 8.8 + 0.5;
    if (any(uv < 0.0) || any(uv > 1.0)) return float3(0.0);
    return causticMap.sample(s, uv).rgb;
}

float fresnelDielectric(float cosI, float eta) {
    float sinT2 = eta * eta * (1.0 - cosI * cosI);
    if (sinT2 >= 1.0) return 1.0;
    float cosT = sqrt(1.0 - sinT2);
    float rs = (eta * cosI - cosT) / (eta * cosI + cosT);
    float rp = (cosI - eta * cosT) / (cosI + eta * cosT);
    return 0.5 * (rs * rs + rp * rp);
}

float ggxSpecular(float3 N, float3 V, float3 L, float rough, float3 F0) {
    float3 H = normalize(V + L);
    float NoH = max(dot(N, H), 0.0);
    float NoV = max(dot(N, V), 1e-4);
    float NoL = max(dot(N, L), 0.0);
    float a = max(rough * rough, 0.002);
    float a2 = a * a;
    float denom = NoH * NoH * (a2 - 1.0) + 1.0;
    float D = a2 / (3.14159265 * denom * denom);
    float k = (rough + 1.0);
    k = (k * k) * 0.125;
    float G = (NoV / (NoV * (1.0 - k) + k)) * (NoL / (NoL * (1.0 - k) + k));
    return (D * G) / (4.0 * NoV * NoL + 1e-4);
}

struct HitSurface {
    float3 pos;
    float3 normal;
    float3 albedo;
    float metal;
    float rough;
    uint material;
};

HitSurface evaluateHit(Hit hit, ray r,
                       texture2d<float, access::read> profiles,
                       texture2d<float, access::read> meta,
                       constant CrystalUniforms& crystal) {
    HitSurface surf;
    surf.pos = r.origin + hit.distance * r.direction;
    float4x3 inv = hit.world_to_object_transform;
    float3 p = inv * float4(surf.pos, 1.0);

    uint4 m = uint4(round(meta.read(uint2(hit.instance_id, 0)) * 255.0));
    uint detail = m.b;
    uint row = m.g;
    uint material = m.r;
    uint slices = m.a;

    float3 nObj;
    if (hit.type == intersection_type::bounding_box) {
        nObj = normalize(p);
    } else if (material == MAT_CRYSTAL) {
        uint prim = hit.primitive_id;
        uint facet = prim < 12 ? (prim >> 1) : (prim < 18 ? (6 + prim - 12) : (12 + prim - 18));
        nObj = crystal.planes[facet].xyz;
    } else if (slices > 1) {
        uint station = hit.primitive_id / (2 * slices);
        float4 prof = profiles.read(uint2(station, row));
        if (prof.b > 0.0) material = uint(round(prof.b * 255.0));
        float2 radial = p.xz / max(length(p.xz), 1e-6);
        float2 tilt = 2.0 * prof.rg - 1.0;
        nObj = float3(radial.x * tilt.x, tilt.y, radial.y * tilt.x);
        if (detail == DET_FLUTED && p.y > 0.36 && p.y < 4.44) {
            float ang = atan2(p.z, p.x);
            float fluteWave = sin(ang * 16.0);
            nObj = normalize(nObj + float3(-radial.y, 0.0, radial.x) * fluteWave * 0.28);
        }
    } else {
        // Box mesh (arch ribs or Nero Marquina piers).
        float3 ap = abs(p);
        float3 scaleNorm = ap / max(float3(0.18, 0.22, 1.35), float3(1e-4));
        if (material == MAT_NERO) scaleNorm = ap / float3(0.28, 1.36, 0.28);
        if (scaleNorm.x >= scaleNorm.y && scaleNorm.x >= scaleNorm.z)
            nObj = float3(p.x >= 0 ? 1.0 : -1.0, 0.0, 0.0);
        else if (scaleNorm.y >= scaleNorm.z)
            nObj = float3(0.0, p.y >= 0 ? 1.0 : -1.0, 0.0);
        else
            nObj = float3(0.0, 0.0, p.z >= 0 ? 1.0 : -1.0);
    }

    float3 nWorld = normalize(nObj * float3x3(inv[0], inv[1], inv[2]));
    if (dot(nWorld, r.direction) > 0.0) nWorld = -nWorld;
    surf.normal = nWorld;
    surf.material = material;

    // Procedural architectural & optical finishes.
    if (material == MAT_TRAVERTINE) {
        float3 q = surf.pos;
        float vein = fbm3(float3(q.x * 1.6, q.y * 5.2, q.z * 1.6));
        float pores = noise3(q * 28.0);
        float band = 0.5 + 0.5 * sin(q.y * 7.5 + vein * 6.0);
        float3 warm = float3(0.36, 0.30, 0.23);
        float3 cream = float3(0.47, 0.40, 0.32);
        float3 ochre = float3(0.26, 0.20, 0.14);
        float3 col = mix(warm, cream, smoothstep(0.32, 0.78, vein));
        col = mix(col, ochre, 0.28 * band);
        col *= 0.88 + 0.16 * pores;

        // Subtle engraved travertine block joints on promenade & pool walls.
        if (detail == DET_BASIN) {
            float rad = length(surf.pos.xz);
            float ang = atan2(surf.pos.z, surf.pos.x) / TAU;
            float ringSeam = smoothstep(0.014, 0.0, abs(fract(rad * 1.25) - 0.5) - 0.485);
            float radialSeam = smoothstep(0.010, 0.0, abs(fract(ang * 24.0) - 0.5) - 0.485);
            float seam = max(ringSeam, radialSeam) * smoothstep(3.6, 3.8, rad);
            col *= 1.0 - 0.24 * seam;

            // Submerged pool stone shifts to dark mineral basalt-slate so caustics blaze vividly.
            if (rad < 3.45 && surf.pos.y < 0.22) {
                col = mix(col, float3(0.15, 0.19, 0.22) * (0.85 + 0.25 * vein), 0.82);
            }

            // Central sunken altar astrolabe brass inlay rings.
            if (rad < 0.71 && surf.pos.y < -0.30) {
                float rInlay = max(
                    smoothstep(0.010, 0.0, abs(rad - 0.24)),
                    smoothstep(0.010, 0.0, abs(rad - 0.44))
                );
                float ticks = smoothstep(0.025, 0.0, abs(fract(ang * 12.0 + 0.5) - 0.5)) * step(0.24, rad) * step(rad, 0.44);
                float inlay = max(rInlay, ticks);
                if (inlay > 0.05) {
                    col = mix(col, float3(0.93, 0.72, 0.34), inlay * 0.9);
                    surf.metal = inlay * 0.85;
                    surf.rough = mix(0.46, 0.22, inlay);
                    surf.albedo = col;
                    return surf;
                }
            }
            // Wet stone darkening along the waterline & submerged pool.
            float wet = smoothstep(0.14, -0.04, surf.pos.y);
            col *= mix(1.0, 0.62, wet);
            surf.rough = mix(0.48, 0.16, wet);
        } else {
            surf.rough = 0.46;
        }
        surf.albedo = col;
        surf.metal = 0.02;
    } else if (material == MAT_NERO) {
        float3 q = surf.pos * 1.4;
        float w = fbm3(q * 2.6);
        float v1 = pow(saturate(1.0 - abs(sin(q.y * 2.2 + q.x * 1.8 + w * 8.5))), 22.0);
        float v2 = pow(saturate(1.0 - abs(cos(q.z * 2.5 - q.y * 1.7 + w * 6.5))), 26.0);
        float3 col = float3(0.032, 0.036, 0.045);
        col = mix(col, float3(0.68, 0.71, 0.76), v1 * 0.82);
        col = mix(col, float3(0.86, 0.66, 0.30), v2 * 0.72);
        surf.albedo = col;
        surf.metal = 0.08;
        surf.rough = 0.20;
    } else if (material == MAT_GOLD) {
        float grain = noise3(surf.pos * 34.0);
        surf.albedo = float3(0.95, 0.74, 0.35) * (0.94 + 0.08 * grain);
        surf.metal = 0.92;
        surf.rough = 0.20;
    } else {
        surf.albedo = float3(0.98, 0.99, 1.0);
        surf.metal = 0.0;
        surf.rough = 0.03;
    }
    return surf;
}

// Shade opaque surfaces (travertine, Nero Marquina, gold) with BVH shadows + live caustics + GI.
float3 shadeOpaque(HitSurface s, float3 viewDir, float3 sunDir,
                   Scene scene, Table table, texture2d<float> causticMap,
                   float2 pixelSeed, float time) {
    intersector<triangle_data, instancing, world_space_data> shadowTest;
    shadowTest.assume_geometry_type(geometry_type::triangle | geometry_type::bounding_box);
    shadowTest.accept_any_intersection(true);

    // Slight stratified shadow jitter during paused accumulation yields buttery soft penumbrae.
    float3 sT = normalize(cross(abs(sunDir.y) < 0.99 ? float3(0, 1, 0) : float3(1, 0, 0), sunDir));
    float3 sB = cross(sunDir, sT);
    float3 jitterSun = normalize(sunDir + 0.012 * (pixelSeed.x * sT + pixelSeed.y * sB));

    ray sRay(s.pos + s.normal * 0.003, jitterSun, 0.004, 30.0);
    auto sHit = shadowTest.intersect(sRay, scene, table);
    float vis = (sHit.type == intersection_type::none) ? 1.0 : 0.0;

    float NoL = max(dot(s.normal, sunDir), 0.0);
    bool underwater = (s.pos.y < -0.02 && length(s.pos.xz) < 3.44);
    float3 sunLight = float3(2.8, 2.45, 1.95) * vis * NoL * (underwater ? 0.16 : 1.0);

    // Sky hemisphere + subtle sanctuary bounce GI (kept controlled so shadows & god rays sing).
    float skyFac = 0.5 + 0.5 * s.normal.y;
    float3 ambientSky = mix(float3(0.09, 0.10, 0.13), float3(0.13, 0.22, 0.38), skyFac);
    float innerGlow = exp(-0.22 * length(s.pos.xz)) * 0.07;
    float3 ambient = ambientSky * 0.42 + float3(0.90, 0.74, 0.52) * innerGlow;

    // Live HDR caustic illumination on horizontal & pool surfaces + upward water shimmer!
    float3 caustics = float3(0.0);
    if (s.pos.y <= 0.30 && s.normal.y > 0.25) {
        float3 cSample = sampleCaustics(causticMap, s.pos.xz);
        float cMask = smoothstep(-0.3, 0.6, s.normal.y);
        caustics = cSample * cMask * (underwater ? (4.40 * (0.20 + 0.80 * vis)) : 2.35);
    } else if (s.pos.y > 0.15 && length(s.pos.xz) < 5.5) {
        // Reflected upward water caustics dancing gently on columns and oculus soffit!
        float2 bounceXZ = s.pos.xz * 0.55;
        float3 cUp = sampleCaustics(causticMap, bounceXZ);
        float downFace = saturate(-s.normal.y * 0.7 + 0.45);
        float heightFade = exp(-0.26 * max(0.0, s.pos.y));
        caustics = cUp * downFace * heightFade * 0.75;
    }

    float3 F0 = mix(float3(0.04), s.albedo, s.metal);
    float3 F = F0 + (1.0 - F0) * pow(saturate(1.0 - max(dot(s.normal, viewDir), 0.0)), 5.0);
    float3 kd = (1.0 - F) * (1.0 - s.metal);

    float spec = ggxSpecular(s.normal, viewDir, sunDir, s.rough, F0);
    float3 directSpec = F * spec * NoL * vis * float3(3.4, 3.0, 2.4);

    return kd * s.albedo * (sunLight + ambient + caustics) + directSpec;
}

// Fast single-ray environment lookup for internal crystal/orb exits and metallic reflections.
float3 traceEnvFast(float3 ro, float3 rd, Scene scene, Table table,
                    texture2d<float, access::read> profiles,
                    texture2d<float, access::read> meta,
                    texture2d<float> causticMap,
                    constant CrystalUniforms& crystal,
                    float3 sunDir, float2 pixelSeed, float time) {
    intersector<triangle_data, instancing, world_space_data> bvh;
    bvh.assume_geometry_type(geometry_type::triangle | geometry_type::bounding_box);
    ray r(ro, rd, 0.002, 45.0);
    auto hit = bvh.intersect(r, scene, table);
    float tGeo = (hit.type != intersection_type::none) ? hit.distance : 45.0;

    // Fast analytic water plane check inside basin for refracted/reflected rays.
    if (rd.y < -0.01 && ro.y > 0.0) {
        float tw = -ro.y / rd.y;
        if (tw > 0.002 && tw < tGeo) {
            float3 pw = ro + rd * tw;
            if (length(pw.xz) < 3.43) {
                float3 refrDir = normalize(refract(rd, float3(0, 1, 0), 1.0 / 1.334));
                ray uRay(pw - float3(0, 0.004, 0), refrDir, 0.002, 10.0);
                auto uHit = bvh.intersect(uRay, scene, table);
                float3 underCol = float3(0.03, 0.14, 0.18);
                if (uHit.type != intersection_type::none) {
                    HitSurface us = evaluateHit(uHit, uRay, profiles, meta, crystal);
                    float3 shaded = shadeOpaque(us, -refrDir, sunDir, scene, table, causticMap, pixelSeed, time);
                    float3 beer = exp(-float3(0.66, 0.17, 0.11) * uHit.distance);
                    underCol = shaded * beer + float3(0.014, 0.09, 0.12) * (1.0 - beer);
                }
                float fres = fresnelDielectric(abs(rd.y), 1.0 / 1.334);
                return mix(underCol, sampleSky(reflect(rd, float3(0, 1, 0)), sunDir), fres);
            }
        }
    }

    if (hit.type == intersection_type::none) {
        return sampleSky(rd, sunDir);
    }
    HitSurface s = evaluateHit(hit, r, profiles, meta, crystal);
    if (s.material == MAT_CRYSTAL || s.material == MAT_ORB) {
        return mix(float3(0.75, 0.90, 0.98), sampleSky(reflect(rd, s.normal), sunDir), 0.55);
    }
    return shadeOpaque(s, -rd, sunDir, scene, table, causticMap, pixelSeed, time);
}

// Secondary environment trace (BVH opaque + water + sky, no recursive crystal).
float3 traceSecondary(float3 ro, float3 rd, Scene scene, Table table,
                      texture2d<float, access::read> profiles,
                      texture2d<float, access::read> meta,
                      texture2d<float> wave,
                      texture2d<float> causticMap,
                      constant CrystalUniforms& crystal,
                      float3 sunDir, float2 pixelSeed, float time, float waveEnergy,
                      thread float& hitDist) {
    intersector<triangle_data, instancing, world_space_data> bvh;
    bvh.assume_geometry_type(geometry_type::triangle | geometry_type::bounding_box);
    ray r(ro, rd, 0.002, 50.0);
    auto hit = bvh.intersect(r, scene, table);
    float tGeo = (hit.type != intersection_type::none) ? hit.distance : 50.0;

    float tWater = 50.0;
    float3 pWater = float3(0.0);
    bool hitW = intersectWater(ro, rd, tGeo, wave, time, waveEnergy, tWater, pWater);

    if (hitW && tWater < tGeo) {
        hitDist = tWater;
        float3 wn = waterNormal(wave, pWater.xz, time, waveEnergy);
        if (dot(wn, rd) > 0.0) wn = -wn;
        float fres = fresnelDielectric(abs(dot(-rd, wn)), 1.0 / 1.334);
        float3 reflDir = reflect(rd, wn);
        float3 reflSky = sampleSky(reflDir, sunDir);
        // Simple BVH check for reflected sky occlusion.
        ray rRefl(pWater + wn * 0.004, reflDir, 0.004, 30.0);
        auto rHit = bvh.intersect(rRefl, scene, table);
        float3 reflCol = reflSky;
        if (rHit.type != intersection_type::none) {
            HitSurface rs = evaluateHit(rHit, rRefl, profiles, meta, crystal);
            reflCol = shadeOpaque(rs, -reflDir, sunDir, scene, table, causticMap, pixelSeed, time);
        }
        float3 refrDir = normalize(refract(rd, wn, 1.0 / 1.334));
        ray rRefr(pWater - wn * 0.004, refrDir, 0.003, 12.0);
        auto uHit = bvh.intersect(rRefr, scene, table);
        float3 underCol = float3(0.03, 0.14, 0.18);
        if (uHit.type != intersection_type::none) {
            HitSurface us = evaluateHit(uHit, rRefr, profiles, meta, crystal);
            float3 shaded = shadeOpaque(us, -refrDir, sunDir, scene, table, causticMap, pixelSeed, time);
            float3 beer = exp(-float3(0.66, 0.17, 0.11) * uHit.distance);
            underCol = shaded * beer + float3(0.014, 0.09, 0.12) * (1.0 - beer);
        }
        return mix(underCol, reflCol, fres);
    }

    if (hit.type == intersection_type::none) {
        hitDist = 30.0;
        return sampleSky(rd, sunDir);
    }
    hitDist = hit.distance;
    HitSurface s = evaluateHit(hit, r, profiles, meta, crystal);
    if (s.material == MAT_CRYSTAL || s.material == MAT_ORB) {
        // Subtle iridescent glass tint when seen inside another reflection/refraction.
        float rim = pow(1.0 - abs(dot(s.normal, -rd)), 3.0);
        return mix(float3(0.75, 0.90, 0.98), sampleSky(reflect(rd, s.normal), sunDir), 0.35 + 0.55 * rim);
    }
    float3 base = shadeOpaque(s, -rd, sunDir, scene, table, causticMap, pixelSeed, time);
    if (s.material == MAT_GOLD) {
        float3 reflDir = reflect(rd, s.normal);
        ray rr(s.pos + s.normal * 0.003, reflDir, 0.003, 25.0);
        auto rh = bvh.intersect(rr, scene, table);
        float3 env = sampleSky(reflDir, sunDir);
        if (rh.type != intersection_type::none) {
            HitSurface rs = evaluateHit(rh, rr, profiles, meta, crystal);
            env = shadeOpaque(rs, -reflDir, sunDir, scene, table, causticMap, pixelSeed, time) * 0.85;
        }
        base += env * s.albedo * 0.65;
    }
    return base;
}

bool intersectPrismPlanes(float3 ro, float3 rd, constant float4 planes[18],
                          thread float& tOut, thread float3& outN) {
    float tBest = 1e6;
    int idx = -1;
    for (int i = 0; i < 18; i++) {
        float3 n = planes[i].xyz;
        float denom = dot(n, rd);
        if (denom > 1e-6) {
            float t = (planes[i].w - dot(n, ro)) / denom;
            if (t >= 0.0 && t < tBest) {
                tBest = t;
                idx = i;
            }
        }
    }
    if (idx < 0) return false;
    tOut = tBest;
    outN = planes[idx].xyz;
    return true;
}

// Multi-bounce analytical dispersive ray tracer inside the 18-facet crystal prism.
float3 traceCrystalDispersive(float3 entryPosW, float3 entryNormW, float3 rdW,
                              Scene scene, Table table,
                              texture2d<float, access::read> profiles,
                              texture2d<float, access::read> meta,
                              texture2d<float> wave,
                              texture2d<float> causticMap,
                              constant CrystalUniforms& crystal,
                              float3 sunDir, float2 pixelSeed, float time, float waveEnergy, float dispersion) {
    // 1. Exact front-surface Fresnel reflection.
    float fres0 = fresnelDielectric(abs(dot(-rdW, entryNormW)), 1.0 / 1.56);
    float3 reflDir = reflect(rdW, entryNormW);
    float unusedD = 0.0;
    float3 reflCol = traceSecondary(entryPosW + entryNormW * 0.003, reflDir, scene, table,
                                    profiles, meta, wave, causticMap, crystal, sunDir, pixelSeed, time, waveEnergy, unusedD);
    float sunGlint = ggxSpecular(entryNormW, -rdW, sunDir, 0.025, float3(0.05)) * max(dot(entryNormW, sunDir), 0.0);
    reflCol += float3(5.5, 4.9, 4.1) * sunGlint;

    // 2. Three Cauchy spectral channels (R, G, B) traced analytically inside the convex crystal.
    float3 result = float3(0.0);
    constexpr float bandShift[3] = {-1.0, 0.0, 1.15};
    float3 entryPosO = mul4x3(crystal.crystalToObj, entryPosW, 1.0);
    float3 entryNormO = normalize(mul3x3(crystal.crystalToObj, entryNormW));
    float3 rdO = normalize(mul3x3(crystal.crystalToObj, rdW));

    for (int ch = 0; ch < 3; ch++) {
        float ior = 1.54 + dispersion * 0.085 * bandShift[ch];
        float3 curD = refract(rdO, entryNormO, 1.0 / ior);
        if (length(curD) < 1e-4) continue;
        curD = normalize(curD);
        float3 curP = entryPosO + curD * 1e-4;
        float internalDist = 0.0;
        float throughput = 1.0 - fresnelDielectric(abs(dot(-rdO, entryNormO)), 1.0 / ior);

        float3 exitPosW = entryPosW;
        float3 exitDirW = rdW;
        float3 exitNormW = -entryNormW;
        bool exited = false;
        for (int bounce = 0; bounce < 5; bounce++) {
            float tHit;
            float3 exitN;
            if (!intersectPrismPlanes(curP, curD, crystal.planes, tHit, exitN)) break;
            internalDist += tHit;
            float3 hitP = curP + curD * tHit;
            float3 trans = refract(curD, -exitN, ior);
            if (length(trans) > 1e-4) {
                float fExit = fresnelDielectric(abs(dot(-curD, -exitN)), ior);
                throughput *= (1.0 - fExit);
                exitPosW = mul4x3(crystal.crystalToWorld, hitP, 1.0);
                exitDirW = normalize(mul3x3(crystal.crystalToWorld, normalize(trans)));
                exitNormW = normalize(mul3x3(crystal.crystalToWorld, exitN));
                exited = true;
                break;
            }
            curP = hitP - exitN * 1e-4;
            curD = reflect(curD, exitN);
            throughput *= 0.94;
        }
        if (exited) {
            float3 env = traceEnvFast(exitPosW + exitNormW * 0.003, exitDirW, scene, table,
                                      profiles, meta, causticMap, crystal, sunDir, pixelSeed, time);
            float beer = exp(-(ch == 0 ? 0.045 : (ch == 1 ? 0.014 : 0.010)) * internalDist);
            result[ch] = env[ch] * throughput * beer;
        }
    }

    return mix(result, reflCol, fres0);
}

// Analytical multi-bounce Cauchy dispersive ray tracer inside a glass orb.
float3 traceOrbDispersive(Hit hit, float3 entryPosW, float3 entryNormW, float3 rdW,
                          Scene scene, Table table,
                          texture2d<float, access::read> profiles,
                          texture2d<float, access::read> meta,
                          texture2d<float> wave,
                          texture2d<float> causticMap,
                          constant CrystalUniforms& crystal,
                          float3 sunDir, float2 pixelSeed, float time, float waveEnergy, float dispersion) {
    float fres0 = fresnelDielectric(abs(dot(-rdW, entryNormW)), 1.0 / 1.52);
    float3 reflDir = reflect(rdW, entryNormW);
    float unusedD = 0.0;
    float3 reflCol = traceSecondary(entryPosW + entryNormW * 0.003, reflDir, scene, table,
                                    profiles, meta, wave, causticMap, crystal, sunDir, pixelSeed, time, waveEnergy, unusedD);
    float sunGlint = ggxSpecular(entryNormW, -rdW, sunDir, 0.02, float3(0.05)) * max(dot(entryNormW, sunDir), 0.0);
    reflCol += float3(5.0, 4.4, 3.6) * sunGlint;

    float4x3 w2o = hit.world_to_object_transform;
    float4x3 o2w = hit.object_to_world_transform;
    float3 posO = w2o * float4(entryPosW, 1.0);
    float3 rdO = normalize(float3x3(w2o[0], w2o[1], w2o[2]) * rdW);
    float3 normO = normalize(posO);

    float3 result = float3(0.0);
    constexpr float bandShift[3] = {-1.0, 0.0, 1.15};
    for (int ch = 0; ch < 3; ch++) {
        float ior = 1.51 + dispersion * 0.065 * bandShift[ch];
        float3 inD = refract(rdO, normO, 1.0 / ior);
        if (length(inD) < 1e-4) continue;
        inD = normalize(inD);
        // Exact chord through unit sphere from posO along inD.
        float tChord = max(0.001, -2.0 * dot(posO, inD));
        float3 exitPosO = posO + inD * tChord;
        float3 exitNormO = normalize(exitPosO);
        float3 outD = refract(inD, -exitNormO, ior);
        if (length(outD) < 1e-4) outD = reflect(inD, -exitNormO);
        outD = normalize(outD);

        float3 exitPosW = o2w * float4(exitPosO, 1.0);
        float3 exitDirW = normalize(float3x3(o2w[0], o2w[1], o2w[2]) * outD);
        float3 exitNormW = normalize(exitNormO * float3x3(w2o[0], w2o[1], w2o[2]));
        float3 env = traceEnvFast(exitPosW + exitNormW * 0.004, exitDirW, scene, table,
                                  profiles, meta, causticMap, crystal, sunDir, pixelSeed, time);
        float beer = exp(-(ch == 0 ? 0.08 : (ch == 1 ? 0.03 : 0.02)) * tChord);
        result[ch] = env[ch] * (1.0 - fres0) * beer;
    }
    return mix(result, reflCol, fres0);
}

// 3D Volumetric BVH-shadowed god rays + underwater caustic curtains.
float3 integrateVolumetrics(float3 ro, float3 rd, float maxT, float3 sunDir,
                            Scene scene, Table table, texture2d<float> causticMap,
                            float jitter, float mist, float time) {
    if (mist <= 0.001) return float3(0.0);
    float marchT = min(maxT, 14.5);
    if (marchT <= 0.05) return float3(0.0);

    const int steps = 20;
    float dt = marchT / float(steps);
    float cosTheta = dot(rd, sunDir);
    float g = 0.72;
    float phase = (1.0 - g * g) / (4.0 * 3.14159265 * pow(max(1.0 + g * g - 2.0 * g * cosTheta, 0.05), 1.5));
    phase = mix(0.32, phase, 0.85);

    intersector<triangle_data, instancing, world_space_data> shadowTest;
    shadowTest.assume_geometry_type(geometry_type::triangle | geometry_type::bounding_box);
    shadowTest.accept_any_intersection(true);

    float3 scatter = float3(0.0);
    for (int i = 0; i < steps; i++) {
        float t = (float(i) + jitter) * dt;
        float3 p = ro + rd * t;
        if (p.y > 0.0) {
            if (p.y > 4.9 || length(p.xz) > 6.3) continue;
            ray sRay(p, sunDir, 0.01, 25.0);
            auto hit = shadowTest.intersect(sRay, scene, table);
            if (hit.type == intersection_type::none) {
                float density = exp(-0.14 * max(0.0, p.y)) * smoothstep(6.2, 1.2, length(p.xz));
                // Subtle shimmering dust motes suspended in the sunlit atrium.
                float mote = smoothstep(0.76, 0.95, noise3(p * 3.2 + float3(0.0, -time * 0.14, time * 0.09)));
                density *= 0.85 + 0.55 * mote;
                scatter += float3(1.0, 0.85, 0.58) * (density * phase * dt * 0.38);
            }
        } else if (length(p.xz) < 3.44) {
            // Underwater caustic light curtains projected along refracted sun vector.
            float3 refrSun = normalize(refract(-sunDir, float3(0, 1, 0), 1.0 / 1.334));
            float2 projXZ = p.xz - refrSun.xz * (p.y / min(refrSun.y, -0.2));
            float3 c = sampleCaustics(causticMap, projXZ);
            float3 beer = exp(-float3(0.66, 0.17, 0.11) * max(0.0, -p.y));
            scatter += c * float3(0.18, 0.48, 0.56) * beer * dt * 0.12;
        }
    }
    return scatter * mist;
}

kernel void raytraceSanctuary(Scene scene [[buffer(0)]],
                              intersection_function_table<triangle_data, instancing, world_space_data> table [[buffer(1)]],
                              constant ViewUniforms& view [[buffer(2)]],
                              constant CrystalUniforms& crystal [[buffer(3)]],
                              texture2d<float, access::read> profiles [[texture(0)]],
                              texture2d<float, access::read> meta [[texture(1)]],
                              texture2d<float> wave [[texture(2)]],
                              texture2d<float> causticMap [[texture(3)]],
                              texture2d<float, access::write> outHDR [[texture(4)]],
                              uint2 p [[thread_position_in_grid]]) {
    float2 dims = view.sizeParams.xy;
    if (float(p.x) >= dims.x || float(p.y) >= dims.y) return;

    float time = view.eyeTime.w;
    float disp = view.rightDispersion.w;
    float waveEnergy = view.upWave.w;
    float mist = view.fwdMist.w;
    float3 sunDir = normalize(view.sunElev.xyz);
    float lensScale = view.sizeParams.z;
    float accum = view.sizeParams.w;

    float2 uv = ((float2(p) + 0.5 + view.jitter.xy) - 0.5 * dims) / dims.y * 2.0;
    uv *= lensScale;
    float3 ro = view.eyeTime.xyz;
    float3 rd = normalize(view.fwdMist.xyz + uv.x * view.rightDispersion.xyz - uv.y * view.upWave.xyz);

    float2 seed = (accum > 1.5)
        ? float2(hash12(float2(p) + accum * 17.3), hash12(float2(p.yx) + accum * 31.7)) - 0.5
        : float2(0.0);
    float volJitter = fract(hash12(float2(p) * 0.73 + accum * 13.1));

    intersector<triangle_data, instancing, world_space_data> bvh;
    bvh.assume_geometry_type(geometry_type::triangle | geometry_type::bounding_box);
    ray primary(ro, rd, 0.002, 80.0);
    auto hit = bvh.intersect(primary, scene, table);
    float tGeo = (hit.type != intersection_type::none) ? hit.distance : 80.0;

    float tWater = 80.0;
    float3 pWater = float3(0.0);
    bool hitW = intersectWater(ro, rd, tGeo, wave, time, waveEnergy, tWater, pWater);

    float3 color = float3(0.0);
    float primaryDist = min(tGeo, hitW ? tWater : 80.0);

    if (hitW && tWater < tGeo) {
        // Primary ray hits displaced water surface!
        float3 wn = waterNormal(wave, pWater.xz, time, waveEnergy);
        if (dot(wn, rd) > 0.0) wn = -wn;
        float fres = fresnelDielectric(abs(dot(-rd, wn)), 1.0 / 1.334);

        // Fresnel reflection (with single-bounce crystal / architecture / sky reflection).
        float3 reflDir = reflect(rd, wn);
        float reflDist = 0.0;
        float3 reflCol = traceSecondary(pWater + wn * 0.004, reflDir, scene, table,
                                        profiles, meta, wave, causticMap, crystal, sunDir, seed, time, waveEnergy, reflDist);
        float sunGlint = ggxSpecular(wn, -rd, sunDir, 0.018, float3(0.02)) * max(dot(wn, sunDir), 0.0);
        reflCol += float3(12.0, 10.5, 8.0) * sunGlint;

        // Dispersive R/G/B underwater refraction with turquoise Beer-Lambert absorption + live caustics.
        float3 underCol = float3(0.0);
        constexpr float bandShift[3] = {-1.0, 0.0, 1.05};
        for (int ch = 0; ch < 3; ch++) {
            float ior = 1.334 + disp * 0.020 * bandShift[ch];
            float3 refrDir = normalize(refract(rd, wn, 1.0 / ior));
            ray uRay(pWater - wn * 0.004, refrDir, 0.002, 16.0);
            auto uHit = bvh.intersect(uRay, scene, table);
            float3 sampleC = float3(0.03, 0.14, 0.18);
            if (uHit.type != intersection_type::none) {
                HitSurface us = evaluateHit(uHit, uRay, profiles, meta, crystal);
                float3 shaded;
                if (us.material == MAT_ORB) {
                    shaded = traceOrbDispersive(uHit, us.pos, us.normal, refrDir, scene, table,
                                                profiles, meta, wave, causticMap, crystal,
                                                sunDir, seed, time, waveEnergy, disp);
                } else {
                    shaded = shadeOpaque(us, -refrDir, sunDir, scene, table, causticMap, seed, time);
                }
                float beer = exp(-(ch == 0 ? 0.66 : (ch == 1 ? 0.17 : 0.11)) * uHit.distance);
                float fog = ch == 0 ? 0.014 : (ch == 1 ? 0.09 : 0.12);
                sampleC[ch] = shaded[ch] * beer + fog * (1.0 - beer);
            }
            underCol[ch] = sampleC[ch];
        }
        color = mix(underCol, reflCol, fres);
    } else if (hit.type != intersection_type::none) {
        HitSurface s = evaluateHit(hit, primary, profiles, meta, crystal);
        if (s.material == MAT_CRYSTAL) {
            color = traceCrystalDispersive(s.pos, s.normal, rd, scene, table,
                                           profiles, meta, wave, causticMap, crystal,
                                           sunDir, seed, time, waveEnergy, disp);
        } else if (s.material == MAT_ORB) {
            color = traceOrbDispersive(hit, s.pos, s.normal, rd, scene, table,
                                       profiles, meta, wave, causticMap, crystal,
                                       sunDir, seed, time, waveEnergy, disp);
        } else {
            color = shadeOpaque(s, -rd, sunDir, scene, table, causticMap, seed, time);
            if (s.material == MAT_GOLD) {
                float3 reflDir = reflect(rd, s.normal);
                float unusedD = 0.0;
                float3 env = traceSecondary(s.pos + s.normal * 0.004, reflDir, scene, table,
                                            profiles, meta, wave, causticMap, crystal, sunDir, seed, time, waveEnergy, unusedD);
                float3 brushed = mix(sampleSky(reflDir, sunDir), env, 0.65);
                color += brushed * s.albedo * 0.52;
            }
        }
    } else {
        color = sampleSky(rd, sunDir);
    }

    // Add 3D BVH-shadowed volumetric god rays & underwater caustic curtains.
    color += integrateVolumetrics(ro, rd, primaryDist, sunDir, scene, table, causticMap, volJitter, mist, time);

    outHDR.write(float4(max(color, float3(0.0)), 1.0), p);
}

kernel void accumResolve(texture2d<float, access::read> curr [[texture(0)]],
                         texture2d<float, access::read> hist [[texture(1)]],
                         texture2d<float, access::write> out [[texture(2)]],
                         constant float4& info [[buffer(0)]],
                         uint2 p [[thread_position_in_grid]]) {
    float4 c = curr.read(p);
    float n = info.x;
    if (n <= 1.5) {
        out.write(c, p);
        return;
    }
    float4 h = hist.read(p);
    out.write(mix(h, c, 1.0 / n), p);
}

float luminance(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

kernel void bloomDown1(texture2d<float, access::sample> src [[texture(0)]],
                       texture2d<float, access::write> dst [[texture(1)]],
                       constant float4& regions [[buffer(0)]],
                       uint2 p [[thread_position_in_grid]]) {
    if (float(p.x) >= regions.z || float(p.y) >= regions.w) return;
    constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_edge);
    float2 uv = (float2(p) + 0.5) * regions.xy / regions.zw;
    float2 hi = regions.xy - 0.5;
    constexpr float2 offs[4] = {float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1)};
    float3 sum = float3(0.0);
    float wSum = 0.0;
    for (int i = 0; i < 4; i++) {
        float3 c = src.sample(s, clamp(uv + offs[i] * 0.75, 0.5, hi)).rgb;
        float lum = luminance(c);
        float soft = max(0.0, lum - 1.05) / max(lum, 1e-4);
        float3 bright = c * soft;
        float karis = 1.0 / (1.0 + luminance(bright));
        sum += bright * karis;
        wSum += karis;
    }
    dst.write(float4(sum / max(wSum, 1e-4), 1.0), p);
}

kernel void bloomDown(texture2d<float, access::sample> src [[texture(0)]],
                      texture2d<float, access::write> dst [[texture(1)]],
                      constant float4& regions [[buffer(0)]],
                      uint2 p [[thread_position_in_grid]]) {
    if (float(p.x) >= regions.z || float(p.y) >= regions.w) return;
    constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_edge);
    float2 uv = (float2(p) + 0.5) * regions.xy / regions.zw;
    float2 hi = regions.xy - 0.5;
    float3 c = src.sample(s, clamp(uv, 0.5, hi)).rgb * 0.25;
    c += src.sample(s, clamp(uv + float2(-1.2, -1.2), 0.5, hi)).rgb * 0.1875;
    c += src.sample(s, clamp(uv + float2( 1.2, -1.2), 0.5, hi)).rgb * 0.1875;
    c += src.sample(s, clamp(uv + float2(-1.2,  1.2), 0.5, hi)).rgb * 0.1875;
    c += src.sample(s, clamp(uv + float2( 1.2,  1.2), 0.5, hi)).rgb * 0.1875;
    dst.write(float4(c, 1.0), p);
}

kernel void bloomUp(texture2d<float, access::sample> base [[texture(0)]],
                    texture2d<float, access::sample> low [[texture(1)]],
                    texture2d<float, access::write> dst [[texture(2)]],
                    constant float4& regions [[buffer(0)]],
                    uint2 p [[thread_position_in_grid]]) {
    if (float(p.x) >= regions.z || float(p.y) >= regions.w) return;
    constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_edge);
    float2 posB = (float2(p) + 0.5);
    float2 posL = posB * regions.xy / regions.zw;
    float2 hiL = regions.xy - 0.5;
    float3 b = base.sample(s, clamp(posB, 0.5, regions.zw - 0.5)).rgb;
    float3 l = low.sample(s, clamp(posL, 0.5, hiL)).rgb * 0.36;
    l += low.sample(s, clamp(posL + float2(-1.1, 0.0), 0.5, hiL)).rgb * 0.16;
    l += low.sample(s, clamp(posL + float2( 1.1, 0.0), 0.5, hiL)).rgb * 0.16;
    l += low.sample(s, clamp(posL + float2(0.0, -1.1), 0.5, hiL)).rgb * 0.16;
    l += low.sample(s, clamp(posL + float2(0.0,  1.1), 0.5, hiL)).rgb * 0.16;
    dst.write(float4(b + l * 0.72, 1.0), p);
}

struct DisplayVertex {
    float4 position [[position]];
    float2 uv;
};

vertex DisplayVertex fullscreen(uint i [[vertex_id]]) {
    constexpr float2 corners[] = {float2(-1, -1), float2(3, -1), float2(-1, 3)};
    return {float4(corners[i], 0.0, 1.0), corners[i] * float2(0.5, -0.5) + 0.5};
}

// AgX filmic tonemapping curve.
float3 agxTonemap(float3 val) {
    const float3x3 agxMat = float3x3(
        float3(0.84247906, 0.04232824, 0.04237565),
        float3(0.07843360, 0.87846864, 0.07843360),
        float3(0.07922375, 0.07916613, 0.87914297)
    );
    const float3x3 agxInv = float3x3(
        float3( 1.19687900, -0.05289685, -0.05297163),
        float3(-0.09802088,  1.15190313, -0.09804345),
        float3(-0.09902974, -0.09896118,  1.15107368)
    );
    val = agxMat * max(val, float3(1e-6));
    val = clamp(log2(val), -12.47393, 4.026069);
    val = (val + 12.47393) / (4.026069 + 12.47393);
    float3 x2 = val * val;
    float3 x4 = x2 * x2;
    val = 15.5 * x4 * x2 - 40.14 * x4 * val + 31.96 * x4 - 6.868 * x2 * val + 0.4298 * x2 + 0.1191 * val - 0.00232;
    val = agxInv * val;
    return saturate(val);
}

fragment float4 displayFrame(DisplayVertex v [[stage_in]],
                           texture2d<float> hdr [[texture(0)]],
                           texture2d<float> bloom [[texture(1)]],
                           constant float4& regions [[buffer(0)]]) {
    constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_edge);
    float2 hiH = regions.xy - 0.5;
    float2 hiB = regions.zw - 0.5;
    float2 fromCenter = v.uv - 0.5;
    float2 disp = fromCenter * (0.0018 * dot(fromCenter, fromCenter));

    float3 scene = float3(
        hdr.sample(s, clamp((v.uv + disp) * regions.xy, 0.5, hiH)).r,
        hdr.sample(s, clamp(v.uv * regions.xy, 0.5, hiH)).g,
        hdr.sample(s, clamp((v.uv - disp) * regions.xy, 0.5, hiH)).b
    );
    float3 glow = bloom.sample(s, clamp(v.uv * regions.zw, 0.5, hiB)).rgb;
    float3 c = scene + glow * 0.30;
    c *= 1.0 - 0.16 * dot(fromCenter, fromCenter);

    float3 mapped = agxTonemap(c * 0.96);
    float lum = dot(mapped, float3(0.2126, 0.7152, 0.0722));
    mapped = saturate(mix(float3(lum), mapped, 1.15));
    return float4(pow(mapped, float3(1.0 / 2.2)), 1.0);
}
]=]

local waveSeed = metal.makeComputePipelineState(simAndCausticSource, "seedWave")
local waveStep = metal.makeComputePipelineState(simAndCausticSource, "stepWave")
local causticWaterPipe = metal.makeRenderPipelineState(simAndCausticSource, "causticWaterVertex", "causticWaterFragment", {
    colorFormats = {"rgba16Float"}, blend = "premultipliedAlpha",
})
local causticPrismPipe = metal.makeRenderPipelineState(simAndCausticSource, "causticPrismVertex", "causticPrismFragment", {
    colorFormats = {"rgba16Float"}, blend = "premultipliedAlpha",
})

local raytracePipe = metal.makeComputePipelineState(traceAndDisplaySource, "raytraceSanctuary", "unitSphere")
local accumPipe = metal.makeComputePipelineState(traceAndDisplaySource, "accumResolve")
local bloomDown1 = metal.makeComputePipelineState(traceAndDisplaySource, "bloomDown1")
local bloomDown = metal.makeComputePipelineState(traceAndDisplaySource, "bloomDown")
local bloomUp = metal.makeComputePipelineState(traceAndDisplaySource, "bloomUp")
local displayPipe = metal.makeRenderPipelineState(traceAndDisplaySource, "fullscreen", "displayFrame")

local function tex2D(w, h, format)
    return metal.makeTextureDescriptor{width = w, height = h, pixelFormat = format, shaderWrite = true}
end

local waveA = tex2D(waveRes, waveRes, "rg16Float")
local waveB = tex2D(waveRes, waveRes, "rg16Float")
local causticMap = metal.makeRenderTexture(causticRes, causticRes, "rgba16Float")

local hdrCurrent = tex2D(maxWidth, maxHeight, "rgba16Float")
local hdrHistory = tex2D(maxWidth, maxHeight, "rgba16Float")
local hdrScratch = tex2D(maxWidth, maxHeight, "rgba16Float")

local bw1, bh1 = (maxWidth + 1) // 2, (maxHeight + 1) // 2
local bw2, bh2 = (bw1 + 1) // 2, (bh1 + 1) // 2
local bw3, bh3 = (bw2 + 1) // 2, (bh2 + 1) // 2

local bloom1 = tex2D(bw1, bh1, "rgba16Float")
local bloom2 = tex2D(bw2, bh2, "rgba16Float")
local bloom3 = tex2D(bw3, bh3, "rgba16Float")
local bloomUp2 = tex2D(bw2, bh2, "rgba16Float")
local bloomUp1 = tex2D(bw1, bh1, "rgba16Float")

local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end

-- Live optical & camera parameters.
local sunElevation = 1.06
local sunAzimuth = 0.52
local dispersion = 0.80
local waveEnergy = 0.65
local mist = 0.72

local yaw, pitch, distance, focusY = 0.00, 0.20, 6.25, 0.92
local paused = false
local simTime, lastElapsed = 0.0, nil
local accumCount = 0
local lastCameraKey = ""
local lastCausticKey = ""
local pendingImpulseX, pendingImpulseZ, pendingImpulseStrength = 0.0, 0.0, 0.0
local dragX, dragY, dragW, dragH

local function getSunDir()
    local ce, se = cos(sunElevation), sin(sunElevation)
    return ce * sin(sunAzimuth), se, ce * cos(sunAzimuth)
end

local function packWaveUniforms(t, energy, ix, iz, strength, rad)
    return string.pack("<ffffffff", t, energy, ix, iz, strength, rad, 0.0, 0.0)
end

local function packCausticUniforms(sx, sy, sz, disp, energy, t)
    return string.pack("<ffffffff", sx, sy, sz, disp, energy, t, 0.0, 0.0)
        .. crystalWorldToObj .. crystalObjToWorld .. crystalPlanesBytes
end

local function updateCaustics(waveTex, sx, sy, sz)
    local cUniforms = packCausticUniforms(sx, sy, sz, dispersion, waveEnergy, simTime)
    metal.renderInto(causticWaterPipe, causticMap, function(e)
        e:setVertexTexture(0, waveTex)
        e:setVertexBytes(0, cUniforms)
        e:drawPrimitives("triangle", 0, 60000, 3)
        e:setRenderPipelineState(causticPrismPipe)
        e:setVertexBytes(0, cUniforms)
        e:drawPrimitives("triangle", 0, 9408, 5)
    end, "clear")
end

-- Seed initial shallow-water wave state (caustic map is generated on the first frame).
metal.compute2D(waveSeed, waveRes, waveRes, {}, {[0] = waveA})

local function halton(index, base)
    local f, r, i = 1.0, 0.0, index
    while i > 0 do
        f = f / base
        r = r + f * (i % base)
        i = i // base
    end
    return r - 0.5
end

local function setCamera(newYaw, newPitch, newDist, newFocusY)
    yaw, pitch, distance, focusY = newYaw, newPitch, newDist, newFocusY
    dragX = nil
    accumCount = 0
end

local function dropWave(wx, wz, strength)
    pendingImpulseX = wx or 0.9 * cos(simTime * 1.3)
    pendingImpulseZ = wz or 0.9 * sin(simTime * 1.3)
    pendingImpulseStrength = strength or 0.060
    accumCount = 0
end

local function cameraBasis(width, height)
    local cy, sy = cos(yaw), sin(yaw)
    local cp, sp = cos(pitch), sin(pitch)
    local eyeX = distance * sy * cp
    local eyeY = focusY + distance * sp
    local eyeZ = distance * cy * cp
    local fwdX, fwdY, fwdZ = -sy * cp, -sp, -cy * cp
    local rightX, rightY, rightZ = cy, 0.0, -sy
    local upX = rightY * fwdZ - rightZ * fwdY
    local upY = rightZ * fwdX - rightX * fwdZ
    local upZ = rightX * fwdY - rightY * fwdX
    local aspect = width / math.max(1, height)
    local lensScale = 0.44 * math.max(1.0, 1.02 / aspect)
    return eyeX, eyeY, eyeZ, rightX, rightY, rightZ, upX, upY, upZ, fwdX, fwdY, fwdZ, lensScale
end

local function screenRayWater(px, py, width, height)
    local eyeX, eyeY, eyeZ, rx, ry, rz, ux, uy, uz, fx, fy, fz, lensScale = cameraBasis(width, height)
    local nx = ((px + 0.5) - 0.5 * width) / math.max(1, height) * 2.0 * lensScale
    local ny = ((py + 0.5) - 0.5 * height) / math.max(1, height) * 2.0 * lensScale
    local dx = fx + nx * rx - ny * ux
    local dy = fy + nx * ry - ny * uy
    local dz = fz + nx * rz - ny * uz
    if dy >= -0.02 then return nil end
    local t = -eyeY / dy
    if t <= 0 then return nil end
    local hx, hz = eyeX + dx * t, eyeZ + dz * t
    if hx * hx + hz * hz > 3.3 * 3.3 then return nil end
    return hx, hz
end

local function expose(width, height)
    local budget = paused and 655360 or 440000
    local scale = math.min(1, maxWidth / width, maxHeight / height, math.sqrt(budget / (width * height)))
    local w = math.max(8, math.floor(width * scale))
    local h = math.max(8, math.floor(height * scale))

    local bw, bh = math.max(4, (w + 1) // 2), math.max(4, (h + 1) // 2)
    local b2w, b2h = math.max(2, (bw + 1) // 2), math.max(2, (bh + 1) // 2)
    local b3w, b3h = math.max(1, (b2w + 1) // 2), math.max(1, (b2h + 1) // 2)

    local sx, sy, sz = getSunDir()
    local cKey = string.format("%.3f:%.3f:%.3f:%.3f", sunElevation, dispersion, waveEnergy, simTime)
    if (not paused) or (cKey ~= lastCausticKey) then
        updateCaustics(waveA, sx, sy, sz)
        lastCausticKey = cKey
    end

    local key = string.format("%.4f:%.4f:%.3f:%.3f:%.3f:%.3f:%.3f:%.3f:%d:%d",
        yaw, pitch, distance, focusY, sunElevation, dispersion, waveEnergy, mist, w, h)
    if not paused or key ~= lastCameraKey then
        accumCount = 1
        lastCameraKey = key
    else
        accumCount = math.min(128, accumCount + 1)
    end

    local jx, jy = 0.0, 0.0
    if paused and accumCount > 1 then
        jx = halton(accumCount, 2)
        jy = halton(accumCount, 3)
    end

    local eyeX, eyeY, eyeZ, rx, ry, rz, ux, uy, uz, fx, fy, fz, lensScale = cameraBasis(width, height)
    local viewBytes = string.pack("<ffffffffffffffffffffffffffff",
        eyeX, eyeY, eyeZ, simTime,
        rx, ry, rz, dispersion,
        ux, uy, uz, waveEnergy,
        fx, fy, fz, mist,
        sx, sy, sz, sunElevation,
        w, h, lensScale, accumCount,
        jx, jy, 0.0, 0.0
    )
    local crystalBytes = crystalWorldToObj .. crystalObjToWorld .. crystalPlanesBytes

    metal.compute2D(raytracePipe, w, h, {[0] = scene, [2] = viewBytes, [3] = crystalBytes}, {
        [0] = profiles, [1] = instanceMeta, [2] = waveA, [3] = causticMap, [4] = hdrCurrent,
    })

    local sourceForBloom = hdrCurrent
    if paused then
        metal.compute2D(accumPipe, w, h, {[0] = string.pack("<ffff", accumCount, 0, 0, 0)}, {
            [0] = hdrCurrent, [1] = hdrHistory, [2] = hdrScratch,
        })
        hdrHistory, hdrScratch = hdrScratch, hdrHistory
        sourceForBloom = hdrHistory
    end

    metal.compute2D(bloomDown1, bw, bh, {[0] = string.pack("<ffff", w, h, bw, bh)}, {[0] = sourceForBloom, [1] = bloom1})
    metal.compute2D(bloomDown, b2w, b2h, {[0] = string.pack("<ffff", bw, bh, b2w, b2h)}, {[0] = bloom1, [1] = bloom2})
    metal.compute2D(bloomDown, b3w, b3h, {[0] = string.pack("<ffff", b2w, b2h, b3w, b3h)}, {[0] = bloom2, [1] = bloom3})
    metal.compute2D(bloomUp, b2w, b2h, {[0] = string.pack("<ffff", b3w, b3h, b2w, b2h)}, {[0] = bloom2, [1] = bloom3, [2] = bloomUp2})
    metal.compute2D(bloomUp, bw, bh, {[0] = string.pack("<ffff", b2w, b2h, bw, bh)}, {[0] = bloom1, [1] = bloomUp2, [2] = bloomUp1})

    local dispRegions = string.pack("<ffff", w, h, bw, bh)
    return function(encoder)
        encoder:setFragmentTexture(0, sourceForBloom)
        encoder:setFragmentTexture(1, bloomUp1)
        encoder:setFragmentBytes(0, dispRegions)
        encoder:drawPrimitives("triangle", 0, 3)
    end
end

local function animate(frame)
    local dt = lastElapsed and clamp(frame.elapsed - lastElapsed, 0.0, 0.08) or (1 / 30)
    lastElapsed = frame.elapsed

    local input = frame.input
    if input and input.captured then
        if input.keys.pressed.space then paused = not paused end
        if input.keys.pressed.r then dropWave() end
        distance = clamp(distance * math.exp(-0.028 * input.scrollY), 2.8, 12.5)

        if input.buttons.down.right or (input.buttons.down.left and input.shift) then
            local hx, hz = screenRayWater(input.x, input.y, frame.width, frame.height)
            if hx then
                pendingImpulseX, pendingImpulseZ, pendingImpulseStrength = hx, hz, 0.048
            end
            dragX = nil
        elseif input.buttons.down.left then
            if dragX and not input.buttons.pressed.left and dragW == frame.width and dragH == frame.height then
                yaw = yaw - (input.x - dragX) * 2.8 / frame.height
                pitch = clamp(pitch + (input.y - dragY) * 2.1 / frame.height, 0.03, 1.25)
            end
            dragX, dragY, dragW, dragH = input.x, input.y, frame.width, frame.height
        else
            dragX = nil
        end
    else
        dragX = nil
    end

    if not paused then
        simTime = simTime + dt
        for s = 1, 2 do
            local ix, iz, str = 0.0, 0.0, 0.0
            if s == 1 and pendingImpulseStrength > 0.0 then
                ix, iz, str = pendingImpulseX, pendingImpulseZ, pendingImpulseStrength
                pendingImpulseStrength = 0.0
            end
            local wU = packWaveUniforms(simTime, waveEnergy, ix, iz, str, 0.22)
            metal.compute2D(waveStep, waveRes, waveRes, {[0] = wU}, {[0] = waveA, [1] = waveB})
            waveA, waveB = waveB, waveA
        end
        metal.refitInstances(scene, (buildPose(simTime, false)))
    end

    metal.present(displayPipe, expose(frame.width, frame.height))
end

function render()
    return ui.vstack{spacing = 10,
        ui.canvas{id = "prism-sanctuary", height = 470, interactive = true, on_frame = animate},
        ui.hstack{spacing = 8,
            ui.button{"Atrium Vista", id = "vista", on_tap = function() setCamera(0.00, 0.20, 6.25, 0.92) end},
            ui.button{"Crystal Prism", id = "prism", on_tap = function() setCamera(0.00, 0.13, 3.25, 1.46) end},
            ui.button{"Caustic Basin", id = "basin", on_tap = function() setCamera(0.28, 0.88, 4.45, -0.24) end},
            ui.button{"Waterline", id = "waterline", on_tap = function() setCamera(0.785, 0.08, 4.55, 0.68) end},
            ui.spacer{},
            ui.button{"Drop Wave", id = "wave", symbol = "drop.fill", style = "prominent", on_tap = function()
                paused = false
                dropWave(0.85 * cos(simTime * 1.1), 0.85 * sin(simTime * 1.1), 0.065)
            end},
        },
        ui.grid{columns = 4, spacing = 12,
            ui.slider{"Sun Elevation", id = "sun", min = 0.35, max = 1.25, step = 0.02, value = sunElevation,
                on_change = function(v) sunElevation = v; accumCount = 0 end},
            ui.slider{"Dispersion", id = "dispersion", min = 0.0, max = 1.0, step = 0.05, value = dispersion,
                on_change = function(v) dispersion = v; accumCount = 0 end},
            ui.slider{"Wave Energy", id = "energy", min = 0.0, max = 1.0, step = 0.05, value = waveEnergy,
                on_change = function(v) waveEnergy = v; accumCount = 0 end},
            ui.slider{"Atrium Mist", id = "mist", min = 0.0, max = 1.0, step = 0.05, value = mist,
                on_change = function(v) mist = v; accumCount = 0 end},
        },
        ui.text{"Drag to orbit · Shift-drag or right-click water to ripple · Scroll to zoom · Space to supersample · R to drop wave · Esc to release"}
    }
end
