if not metal.supportsRaytracing() then
    function render()
        return ui.text{"Abyssal Bloom requires a GPU with Metal ray tracing."}
    end
    return
end

-- Abyssal Bloom: GPU-deformed living bioluminescent crown medusae with live BVH
-- refitting, C1 barycentric normals, Airy thin-film interference, multi-layer
-- refractive ray tracing, live 64^3 3D volumetric radiance & hydrothermal vents,
-- vortex-ring dinoflagellate plankton with thin-lens bokeh, and AgX HDR bloom.
-- All coordinates are in abyssal scene units: Y is up, hero medusa centers near y = 1.05.

local tau, sin, cos, sqrt = 2 * math.pi, math.sin, math.cos, math.sqrt
local maxWidth, maxHeight = 960, 600
local planktonCount = 1536

local MAT_MEDUSA = 1
local MAT_BASALT = 2
local MAT_CHIMNEY = 3
local MAT_CRYSTAL = 4
local MAT_ORB = 5

local DET_NONE = 0
local DET_TRENCH = 1
local DET_CHIMNEY = 2
local DET_ARCH = 3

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

-- Terminated hexagonal aragonite crystal prism (18 triangles: 6 sides + 6 crown facets).
local function makeHexCrystalMesh(radius, shaftH, tipH)
    local tris = {}
    local function packP(x, y, z) return string.pack("<fff", x, y, z) end
    local baseRing, shoulderRing = {}, {}
    for k = 0, 5 do
        local a = tau * k / 6
        local x, z = radius * cos(a), radius * sin(a)
        baseRing[k] = {x, 0.0, z}
        shoulderRing[k] = {x * 0.84, shaftH, z * 0.84}
    end
    for k = 0, 5 do
        local kn = (k + 1) % 6
        local b0, s0, s1, b1 = baseRing[k], shoulderRing[k], shoulderRing[kn], baseRing[kn]
        tris[#tris + 1] = packP(b0[1], b0[2], b0[3]) .. packP(s0[1], s0[2], s0[3]) .. packP(s1[1], s1[2], s1[3])
        tris[#tris + 1] = packP(b0[1], b0[2], b0[3]) .. packP(s1[1], s1[2], s1[3]) .. packP(b1[1], b1[2], b1[3])
        tris[#tris + 1] = packP(0.0, shaftH + tipH, 0.0) .. packP(s1[1], s1[2], s1[3]) .. packP(s0[1], s0[2], s0[3])
    end
    return {
        as = metal.makeTriangleAccelerationStructure(table.concat(tris)),
        row = 0,
        slices = 6,
    }
end

-- Hadal volcanic caldera basin (y = -2.35 .. -0.82).
local trenchBasinMesh = turned({
    {0.0, -2.32}, {1.30, -2.30}, {2.60, -2.20}, {3.65, -2.02},
    {4.65, -1.78, 0, 0.4}, {5.65, -1.52, 0, 0.7}, {6.85, -1.24, 0, 0.9},
    {8.10, -0.96, 0, 1.0}, {9.10, -0.80}, {9.20, -2.70}, {0.0, -2.70},
}, 80, 20, 0.16)

-- Tiered hydrothermal mineral smoker chimney with dark craggy sulfide shelves.
local chimneyMesh = turned({
    {0.0, 0.0}, {0.68, 0.0}, {0.60, 0.24, 0, 0.6}, {0.46, 0.56, 0, 1.0},
    {0.52, 0.74, 0, 0.9}, {0.38, 1.12, 0, 1.0}, {0.42, 1.28, 0, 0.8},
    {0.28, 1.62, 0, 1.0}, {0.22, 1.82, 0, 0.5}, {0.13, 1.86}, {0.07, 1.64}, {0.0, 1.62},
}, 48, 12, 0.075)

-- Columnar basalt sea-stack pillars framing the deep-sea amphitheater well outside camera orbit.
local basaltArchMesh = turned({
    {0.0, -2.50}, {0.82, -2.50}, {0.76, -1.10, 0, 0.8}, {0.66, 0.45, 0, 1.0},
    {0.58, 2.25, 0, 1.0}, {0.46, 3.85, 0, 0.9}, {0.34, 4.60, 0, 0.6}, {0.16, 4.82}, {0.0, 4.85},
}, 36, 8, 0.09)

local crystalSpireMesh = makeHexCrystalMesh(0.22, 0.85, 0.42)
local sphereBoxMesh = {
    as = metal.makeBoundingBoxAccelerationStructure(string.pack("<ffffff", -1, -1, -1, 1, 1, 1)),
    row = 0,
    slices = 0,
}

local profiles = metal.makeTexture(64, meshRows, table.concat(atlas))

local simSource = [=[
#include <metal_stdlib>
using namespace metal;

constant float TAU = 6.28318530718;

float hash21(float2 p) {
    float3 q = fract(p.xyx * float3(0.1031, 0.1030, 0.0973));
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

uint hashU32(uint n) {
    n = (n ^ 61u) ^ (n >> 16);
    n *= 9u;
    n ^= (n >> 4);
    n *= 0x27d4eb2du;
    n ^= (n >> 15);
    return n;
}

float hash11(uint n) {
    return float(hashU32(n)) * (1.0 / 4294967296.0);
}

float lattice3(uint3 p, uint period, uint seed) {
    p %= period;
    uint h = (p.x * 1597334677u) ^ (p.y * 3812015801u) ^ (p.z * 2798796415u) ^ seed;
    h = (h ^ (h >> 16)) * 2246822519u;
    return float(h ^ (h >> 13)) * (1.0 / 4294967296.0);
}

float tiled3(float3 uv, uint period, uint seed) {
    float3 at = uv * float(period), f = fract(at);
    f = f * f * (3.0 - 2.0 * f);
    uint3 i = uint3(at);
    float4 a, b;
    for (uint k = 0; k < 4; k++) {
        uint3 c = i + uint3(0, k & 1, k >> 1);
        a[k] = lattice3(c, period, seed);
        b[k] = lattice3(c + uint3(1, 0, 0), period, seed);
    }
    float4 v = mix(a, b, f.x);
    return mix(mix(v.x, v.y, f.y), mix(v.z, v.w, f.y), f.z);
}

float billows3(float3 uv) {
    float3 pos = uv * 6.0, f = fract(pos);
    uint3 cell = uint3(pos);
    float d = 2.0;
    for (int z = -1; z <= 1; z++) {
        for (int y = -1; y <= 1; y++) {
            for (int x = -1; x <= 1; x++) {
                int3 off = int3(x, y, z);
                uint3 id = uint3(int3(cell) + off + 6);
                float3 center = 0.14 + 0.72 * float3(
                    lattice3(id, 6, 47u), lattice3(id, 6, 1307u), lattice3(id, 6, 7919u));
                float3 delta = float3(off) + center - f;
                d = min(d, dot(delta, delta));
            }
        }
    }
    return saturate(1.0 - sqrt(d));
}

kernel void bakeTurbulence(texture3d<float, access::write> vol [[texture(0)]],
                           uint3 p [[thread_position_in_grid]]) {
    float3 uv = (float3(p) + 0.5) / 64.0;
    float f0 = 0.58 * tiled3(uv, 5u, 193u) + 0.28 * tiled3(uv, 11u, 991u) + 0.14 * tiled3(uv, 23u, 4001u);
    float f1 = 0.55 * tiled3(uv, 6u, 709u) + 0.30 * tiled3(uv, 13u, 3313u) + 0.15 * tiled3(uv, 27u, 8111u);
    float f2 = 0.60 * tiled3(uv, 4u, 223u) + 0.40 * tiled3(uv, 9u, 5503u);
    vol.write(float4(f0, f1, f2, billows3(uv)), p);
}

struct SimUniforms {
    float4 timeAndSwim;   // x: elapsed, y: dt, z: cadence, w: shockAge
    float4 opticsAndEnv;  // x: biolum, y: iridescence, z: atmosphere, w: shockPower
    float4 heroCenter;    // xyz: hero center, w: swimCycle
    float4 comp1Center;   // xyz: comp1 center, w: comp1 scale
    float4 comp2Center;   // xyz: comp2 center, w: comp2 scale
    float4 cameraPos;     // xyz: eye, w: lensScale
    float4 cameraRight;   // xyz: right, w: width
    float4 cameraUp;      // xyz: up, w: height
    float4 cameraForward; // xyz: forward, w: focusDist
};

struct TriVertex {
    packed_float3 p0;
    packed_float3 p1;
    packed_float3 p2;
};

// Asymmetric biological jet-propulsion wave: brisk contraction followed by graceful recoil.
float medusaPulse(float phase) {
    float f = fract(phase / TAU);
    float contract = smoothstep(0.0, 0.28, f);
    float relax = 1.0 - smoothstep(0.28, 0.96, f);
    float pulse = pow(contract * relax, 0.72);
    return pulse * 2.0 - 0.65;
}

float3 safeNorm(float3 v, float3 fallback) {
    float l2 = dot(v, v);
    if (l2 < 1e-10 || !isfinite(l2)) return fallback;
    return v * rsqrt(l2);
}

struct SurfEval {
    float3 pos;
    float filmNm;
    float glow;
    float partID;
};

SurfEval evalMedusaSurface(uint partKind, uint subIndex, float s, float phi,
                           float time, float cadence, float shockWave,
                           float3 center, float scale, float phaseOffset,
                           float tiltX, float tiltZ) {
    float t = time * cadence + phaseOffset;
    float phase = t * 2.15 - s * 1.65;
    float pulse = medusaPulse(phase);
    float rimPulse = medusaPulse(t * 2.15 - 1.35);

    float3 local = float3(0.0);
    float filmNm = 420.0;
    float glow = 0.25;
    float partTag = float(partKind);

    if (partKind == 0u) {
        // Outer sculpted crown umbrella bell with coronal furrow, 16 ribs & scalloped lappets.
        float ss = max(0.004, s);
        float theta = ss * 1.72;
        float baseR = sin(theta) * (1.0 - 0.22 * pulse * pow(ss, 1.35));
        float groove = -0.065 * exp(-pow((ss - 0.56) / 0.085, 2.0));
        float lobe16 = 0.042 * pow(ss, 1.3) * cos(16.0 * phi);
        float rib8 = 0.022 * pow(ss, 0.85) * (0.5 + 0.5 * cos(8.0 * phi));
        float lappet = 0.048 * pow(max(0.0, (ss - 0.74) / 0.26), 2.0) * sin(8.0 * phi) * sin(8.0 * phi);
        float r = max(0.005, (baseR + groove + lobe16 + rib8) * (1.0 + 0.09 * lappet));

        float domeY = cos(theta) * (0.84 + 0.16 * pulse * ss);
        float rimFlare = 0.07 * pow(ss, 2.5) * (0.4 + 0.6 * cos(16.0 * phi));
        float bob = 0.10 * sin(t * 2.15 - 0.55);
        local = float3(r * cos(phi), domeY - 0.12 - rimFlare + bob - 0.11 * lappet, r * sin(phi));

        filmNm = 360.0 + 210.0 * ss + 65.0 * sin(8.0 * phi + time * 1.4) + 50.0 * pulse;
        float canalPulse = exp(-pow(fract(ss * 1.3 - time * 0.55) - 0.5, 2.0) * 18.0);
        float ribGlow = pow(max(0.0, cos(8.0 * phi)), 6.0) * (0.35 + 0.65 * canalPulse);
        float rimGlow = pow(ss, 3.0) * (0.45 + 0.55 * abs(cos(8.0 * phi)));
        glow = 0.22 + 0.85 * ribGlow + 0.70 * rimGlow + shockWave * 1.25;
    } else if (partKind == 1u) {
        // Subumbrella inner dome, manubrium, and 4 sculpted horseshoe gonads (smoothly feathered rim).
        float ss = max(0.015, s);
        float theta = ss * 1.38;
        float gonadBulge = 0.09 * exp(-pow((ss - 0.42) / 0.14, 2.0)) * (0.5 + 0.5 * cos(4.0 * phi));
        float r = max(0.008, (0.48 * sin(theta) + gonadBulge) * (1.0 - 0.18 * pulse * ss));
        float y = 0.50 * cos(theta) - 0.16 + 0.09 * sin(t * 2.15 - 0.50);
        local = float3(r * cos(phi), y, r * sin(phi));

        filmNm = 510.0 + 110.0 * cos(4.0 * phi - time * 0.9);
        float rimFade = 1.0 - smoothstep(0.55, 0.96, ss);
        float gonad = exp(-pow((ss - 0.42) / 0.15, 2.0)) * (0.30 + 0.70 * pow(max(0.0, cos(2.0 * phi)), 2.0));
        glow = (0.28 + 1.55 * gonad + shockWave * 1.15) * rimFade;
    } else if (partKind == 2u) {
        // Doubly-ruffled helical oral arms (V-folded translucent ribbons with traveling frills).
        // subIndex = arm 0..3, phi in [-1..1] across ribbon width, s in [0..1] along length.
        float armAngle = float(subIndex) * (TAU / 4.0) + 0.39 + 0.25 * sin(t * 0.42 + float(subIndex));
        float len = s * 2.45;
        float swayPhase = t * 2.15 - s * 3.1 - float(subIndex) * 0.65;
        float radialOut = 0.18 + 0.24 * s + 0.11 * sin(swayPhase) * s;
        float swirl = armAngle + 0.55 * s + 0.18 * cos(swayPhase * 0.85);
        float3 spine = float3(
            radialOut * cos(swirl),
            0.10 - len + 0.08 * sin(t * 2.15 - 0.45),
            radialOut * sin(swirl)
        );
        float3 radDir = float3(cos(swirl), 0.0, sin(swirl));
        float3 tanDir = float3(-sin(swirl), 0.0, cos(swirl));

        float wFrac = phi; // [-1, 1]
        float env = sin(s * 3.14159265 * 0.92 + 0.12);
        float ribbonHalfW = (0.19 - 0.09 * s) * (0.45 + 0.55 * env);
        float frill1 = sin(s * 24.0 - time * 2.9 + wFrac * 2.1);
        float frill2 = cos(s * 42.0 - time * 4.1 - wFrac * 2.6);
        float edgeMask = pow(abs(wFrac), 1.45);
        float foldV = (1.0 - abs(wFrac)) * 0.050;
        local = spine
            + tanDir * (wFrac * ribbonHalfW + 0.026 * edgeMask * frill1)
            + radDir * (foldV + 0.022 * edgeMask * frill2)
            + float3(0.0, 0.018 * edgeMask * sin(s * 30.0 - time * 3.2), 0.0);

        filmNm = 440.0 + 180.0 * abs(wFrac) + 80.0 * frill1;
        float neural = exp(-pow(fract(s * 1.4 - time * 0.7) - 0.5, 2.0) * 14.0);
        float laceEdge = pow(abs(wFrac), 2.4);
        glow = 0.08 + 1.25 * laceEdge * (0.45 + 0.55 * frill1) + 0.45 * neural * (0.3 + 0.7 * laceEdge) + shockWave * 0.95;
    } else {
        // Trailing marginal tentacles (sweeping catenary tubes with glowing nematocyst beads).
        // subIndex = tentacle index, phi in [0..TAU] around tube cross-section, s in [0..1] length.
        uint tentTotal = scale > 0.7 ? 16u : 8u;
        float baseAngle = (float(subIndex) + 0.5) * (TAU / float(tentTotal));
        float swayPhase = t * 2.15 - s * 3.8 - float(subIndex) * 0.42;
        float rimR = 0.88 * (1.0 - 0.21 * rimPulse);
        float flare = rimR + 0.16 * s + 0.16 * sin(swayPhase) * s;
        float yawWiggle = baseAngle + 0.18 * cos(swayPhase * 0.8 + s * 2.5) * s;
        float3 spine = float3(
            flare * cos(yawWiggle),
            -0.38 - s * 2.65 + 0.09 * sin(t * 2.15 - 0.55) + 0.06 * rimPulse,
            flare * sin(yawWiggle)
        );
        float bead = 1.0 + 0.50 * pow(max(0.0, sin(s * 26.0 - time * 2.2)), 6.0);
        float tubeR = mix(0.015, 0.0055, pow(s, 0.70)) * bead;
        float3 nA = float3(cos(yawWiggle), 0.0, sin(yawWiggle));
        float3 nB = float3(-sin(yawWiggle), 0.0, cos(yawWiggle));
        local = spine + (nA * cos(phi) + nB * sin(phi)) * tubeR;

        filmNm = 400.0 + 160.0 * s;
        glow = 0.22 + 1.25 * (bead - 1.0) + 0.35 * (1.0 - s) + shockWave * 0.85;
    }

    // Apply gentle organic pitch & roll tilt and scale + world center.
    float cx = cos(tiltX), sx = sin(tiltX);
    float cz = cos(tiltZ), sz = sin(tiltZ);
    float3 p = local;
    p = float3(p.x, p.y * cx - p.z * sx, p.y * sx + p.z * cx);
    p = float3(p.x * cz - p.y * sz, p.x * sz + p.y * cz, p.z);
    float3 world = center + p * scale;
    return {world, filmNm, glow, partTag};
}

// Compute smooth vertex normal & attributes via finite-difference tangent cross product.
void evalVertexAndNormal(uint partKind, uint subIndex, float s, float phi,
                         float time, float cadence, float shockWave,
                         float3 center, float scale, float phaseOffset,
                         float tiltX, float tiltZ,
                         thread float3& outPos, thread float3& outNorm, thread float& outFilm, thread float& outGlow) {
    SurfEval c = evalMedusaSurface(partKind, subIndex, s, phi, time, cadence, shockWave, center, scale, phaseOffset, tiltX, tiltZ);
    float ds = 0.0045;
    float dphi = (partKind == 2u) ? 0.045 : 0.015;
    float s1 = min(1.0, s + ds);
    float s0 = max(0.001, s - ds);
    SurfEval ps = evalMedusaSurface(partKind, subIndex, s1, phi, time, cadence, shockWave, center, scale, phaseOffset, tiltX, tiltZ);
    SurfEval ms = evalMedusaSurface(partKind, subIndex, s0, phi, time, cadence, shockWave, center, scale, phaseOffset, tiltX, tiltZ);
    SurfEval pp = evalMedusaSurface(partKind, subIndex, s, phi + dphi, time, cadence, shockWave, center, scale, phaseOffset, tiltX, tiltZ);
    SurfEval mp = evalMedusaSurface(partKind, subIndex, s, phi - dphi, time, cadence, shockWave, center, scale, phaseOffset, tiltX, tiltZ);

    float3 dS = ps.pos - ms.pos;
    float3 dPhi = pp.pos - mp.pos;
    float3 n = cross(dPhi, dS);
    if (partKind == 0u || partKind == 1u) {
        // Ensure outward normal faces away from bell interior axis.
        float3 radial = c.pos - (center + float3(0.0, -0.35 * scale, 0.0));
        if (dot(n, radial) < 0.0) n = -n;
    }
    outPos = c.pos;
    outNorm = safeNorm(n, float3(0.0, 1.0, 0.0));
    outFilm = c.filmNm;
    outGlow = c.glow;
}

kernel void deformMedusa(device TriVertex* triangles [[buffer(0)]],
                         constant SimUniforms& sim [[buffer(1)]],
                         texture2d<float, access::write> attrTex [[texture(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
    uint triID = gid.y * 128u + gid.x; // 0 .. 8191
    float time = sim.timeAndSwim.x;
    float cadence = sim.timeAndSwim.z;
    float shockPower = sim.opticsAndEnv.w;

    uint medusaID = 0u;
    uint partKind = 0u;
    uint subIndex = 0u;
    uint localTri = triID;

    float3 center = sim.heroCenter.xyz;
    float scale = 1.0;
    float phaseOff = 0.0;
    float tiltX = 0.14 * sin(time * 0.31);
    float tiltZ = -0.18 + 0.10 * cos(time * 0.27);

    uint segU = 64u, segV = 20u;
    float sA = 0.0, sB = 1.0, pA = 0.0, pB = TAU;
    bool isUpperTri = (triID & 1u) == 0u;
    uint cell = 0u;

    if (triID < 9984u) {
        medusaID = 0u;
        if (triID < 3072u) {
            // Hero outer bell: 24 rings x 64 slices x 2 tris = 3072.
            partKind = 0u; segU = 64u; segV = 24u;
            cell = triID >> 1u;
            sA = 0.004; sB = 1.0; pA = 0.0; pB = TAU;
        } else if (triID < 3840u) {
            // Hero inner subumbrella & 4 cloverleaf gonads: 12 rings x 32 slices x 2 tris = 768.
            partKind = 1u; segU = 32u; segV = 12u;
            cell = (triID - 3072u) >> 1u;
            sA = 0.02; sB = 1.0; pA = 0.0; pB = TAU;
        } else if (triID < 8960u) {
            // Hero 4 ruffled oral arms: 4 x 80 length x 8 width strips x 2 tris = 5120.
            partKind = 2u; segU = 8u; segV = 80u;
            localTri = triID - 3840u;
            subIndex = localTri / 1280u;
            cell = (localTri % 1280u) >> 1u;
            sA = 0.01; sB = 1.0; pA = -1.0; pB = 1.0;
        } else {
            // Hero 16 trailing tentacles: 16 x 16 length x 2 strips x 2 tris = 1024.
            partKind = 3u; segU = 2u; segV = 16u;
            localTri = triID - 8960u;
            subIndex = localTri / 64u;
            cell = (localTri % 64u) >> 1u;
            sA = 0.0; sB = 1.0; pA = 0.0; pB = TAU;
        }
    } else {
        // Companion medusae: 2 x 1152 tris = 2304 tris (indices 9984..12287).
        uint rel = triID - 9984u;
        medusaID = (rel < 1152u) ? 1u : 2u;
        uint mTri = rel % 1152u;
        if (medusaID == 1u) {
            center = sim.comp1Center.xyz;
            scale = sim.comp1Center.w;
            phaseOff = 2.1;
            tiltX = 0.22 + 0.12 * sin(time * 0.4 + 1.0);
            tiltZ = 0.28 + 0.08 * cos(time * 0.33);
        } else {
            center = sim.comp2Center.xyz;
            scale = sim.comp2Center.w;
            phaseOff = 4.3;
            tiltX = -0.18 + 0.10 * cos(time * 0.37);
            tiltZ = -0.32 + 0.09 * sin(time * 0.29);
        }

        if (mTri < 768u) {
            // Companion bell: 12 rings x 32 slices x 2 = 768 tris.
            partKind = 0u; segU = 32u; segV = 12u;
            cell = mTri >> 1u;
            sA = 0.008; sB = 1.0; pA = 0.0; pB = TAU;
        } else if (mTri < 960u) {
            // Companion 4 oral arms: 4 x 12 x 2 strips x 2 = 192 tris.
            partKind = 2u; segU = 2u; segV = 12u;
            localTri = mTri - 768u;
            subIndex = localTri / 48u;
            cell = (localTri % 48u) >> 1u;
            sA = 0.02; sB = 1.0; pA = -1.0; pB = 1.0;
        } else {
            // Companion 8 tentacles: 8 x 12 segments x 1 strip x 2 = 192 tris.
            partKind = 3u; segU = 1u; segV = 12u;
            localTri = mTri - 960u;
            subIndex = localTri / 24u;
            cell = (localTri % 24u) >> 1u;
            sA = 0.0; sB = 1.0; pA = 0.0; pB = TAU;
        }
    }

    uint iu = cell % segU;
    uint iv = cell / segU;
    float u0 = float(iu) / float(segU);
    float u1 = float(iu + 1u) / float(segU);
    float v0 = float(iv) / float(segV);
    float v1 = float(iv + 1u) / float(segV);

    float phi0 = mix(pA, pB, u0);
    float phi1 = mix(pA, pB, u1);
    float s0 = mix(sA, sB, v0);
    float s1 = mix(sA, sB, v1);

    float shockWave = shockPower * exp(-pow(s0 - fract(sim.timeAndSwim.w * 0.65), 2.0) * 18.0);

    float2 c0, c1, c2;
    if (isUpperTri) {
        c0 = float2(s0, phi0);
        c1 = float2(s1, phi0);
        c2 = float2(s1, phi1);
    } else {
        c0 = float2(s0, phi0);
        c1 = float2(s1, phi1);
        c2 = float2(s0, phi1);
    }

    float3 P0, P1, P2, N0, N1, N2;
    float F0, F1, F2, G0, G1, G2;
    evalVertexAndNormal(partKind, subIndex, c0.x, c0.y, time, cadence, shockWave, center, scale, phaseOff, tiltX, tiltZ, P0, N0, F0, G0);
    evalVertexAndNormal(partKind, subIndex, c1.x, c1.y, time, cadence, shockWave, center, scale, phaseOff, tiltX, tiltZ, P1, N1, F1, G1);
    evalVertexAndNormal(partKind, subIndex, c2.x, c2.y, time, cadence, shockWave, center, scale, phaseOff, tiltX, tiltZ, P2, N2, F2, G2);

    triangles[triID] = {packed_float3(P0), packed_float3(P1), packed_float3(P2)};

    uint baseX = gid.x * 4u;
    attrTex.write(float4(N0, c0.x), uint2(baseX + 0u, gid.y));
    attrTex.write(float4(N1, c1.x), uint2(baseX + 1u, gid.y));
    attrTex.write(float4(N2, c2.x), uint2(baseX + 2u, gid.y));
    float avgGlow = (G0 + G1 + G2) * (1.0 / 3.0);
    float packedGlow = floor(clamp(avgGlow, 0.0, 7.5) * 64.0) * 32.0;
    float metaCode = float(partKind) + float(medusaID) * 8.0 + packedGlow;
    attrTex.write(float4(c0.y / TAU, c1.y / TAU, c2.y / TAU, metaCode), uint2(baseX + 3u, gid.y));
}

// -----------------------------------------------------------------------------
// Hydrodynamic vortex-ring plankton simulation + optical DOF bokeh pass
// -----------------------------------------------------------------------------
struct Plankton {
    float4 posLife;   // xyz world position, w life [0..1]
    float4 velFlash;  // xyz velocity, w bioluminescent shear flash [0..1]
};

Plankton spawnPlankton(uint id, uint seed, float3 heroCenter) {
    uint b = id * 23u + seed * 1013u;
    float u0 = hash11(b + 1u);
    float u1 = hash11(b + 3u);
    float u2 = hash11(b + 5u);
    float u3 = hash11(b + 7u);
    float angle = u0 * TAU;
    float rad = 0.35 + 5.8 * sqrt(u1);
    float y = -2.1 + 6.3 * u2;
    // Bias 30% of plankton into the medusa's trailing vortex wake.
    if ((id % 3u) == 0u) {
        rad = 0.25 + 1.55 * sqrt(u1);
        y = heroCenter.y - 2.3 + 2.7 * u2;
    }
    Plankton p;
    p.posLife = float4(rad * cos(angle), y, rad * sin(angle), 0.15 + 0.85 * u3);
    p.velFlash = float4(0.0, 0.05 + 0.08 * u2, 0.0, 0.12 * u3);
    return p;
}

kernel void seedPlankton(device Plankton* particles [[buffer(0)]],
                         constant SimUniforms& sim [[buffer(1)]],
                         uint i [[thread_position_in_grid]]) {
    particles[i] = spawnPlankton(i, 77u, sim.heroCenter.xyz);
}

kernel void stepPlankton(device Plankton* particles [[buffer(0)]],
                         constant SimUniforms& sim [[buffer(1)]],
                         uint i [[thread_position_in_grid]]) {
    float dt = sim.timeAndSwim.y;
    float time = sim.timeAndSwim.x;
    float3 hero = sim.heroCenter.xyz;

    Plankton pk = particles[i];
    float3 pos = pk.posLife.xyz;
    float life = pk.posLife.w;
    float3 vel = pk.velFlash.xyz;

    // Large-scale pelagic swirl current.
    float3 swirl = float3(-pos.z, 0.0, pos.x) * (0.14 / (1.0 + 0.15 * dot(pos.xz, pos.xz)));
    float3 curl = float3(
        sin(pos.y * 1.4 + time * 0.7) * cos(pos.z * 0.9),
        0.10 * sin(pos.x * 1.1 + pos.z * 1.1 + time * 0.5),
        cos(pos.y * 1.3 - time * 0.6) * sin(pos.x * 0.9)
    ) * 0.22;

    // Toroidal vortex ring impulse below the hero medusa bell.
    float3 ringCenter = hero + float3(0.0, -0.78, 0.0);
    float3 d = pos - ringCenter;
    float rXZ = max(0.05, length(d.xz));
    float torusDist = length(float2(rXZ - 0.82, d.y));
    float vortexStrength = exp(-torusDist * torusDist * 2.2) * (0.9 + 0.8 * max(0.0, sin(time * sim.timeAndSwim.z * 2.15)));
    float2 radialDir = d.xz / rXZ;
    float3 vortexVel = float3(
        radialDir.x * (-d.y) * 1.15 - radialDir.y * 0.35,
        (rXZ - 0.82) * 1.15 - 0.45 * exp(-rXZ * rXZ * 0.8),
        radialDir.y * (-d.y) * 1.15 + radialDir.x * 0.35
    ) * vortexStrength;

    // Warm rising hydrothermal vent plumes from 6 chimney coordinates.
    float3 ventUp = float3(0.0);
    for (int k = 0; k < 6; k++) {
        float a = float(k) * (TAU / 6.0);
        float vr = (k % 2 == 0) ? 3.85 : 4.65;
        float2 vp = float2(vr * cos(a), vr * sin(a));
        float dist2 = dot(pos.xz - vp, pos.xz - vp);
        float plume = exp(-dist2 * 1.9) * smoothstep(-2.1, -0.4, pos.y) * (1.0 - smoothstep(1.2, 3.8, pos.y));
        ventUp.y += plume * 1.25;
        ventUp.xz += normalize(pos.xz - vp + 1e-4) * plume * 0.25;
    }

    float3 targetVel = swirl + curl + vortexVel + ventUp + float3(0.0, 0.04, 0.0);
    vel = mix(vel, targetVel, saturate(dt * 3.5));
    pos += vel * dt;

    float shear = length(vortexVel) + length(ventUp) * 0.45 + sim.opticsAndEnv.w * 0.9 * exp(-length(pos - hero) * 0.65);
    float flash = max(pk.velFlash.w * exp(-dt * 1.4), saturate(shear * 0.85));

    life -= dt * 0.08;
    if (life <= 0.0 || pos.y < -2.3 || pos.y > 4.6 || length(pos.xz) > 7.8) {
        pk = spawnPlankton(i, uint(time * 90.0) + i, hero);
    } else {
        pk.posLife = float4(pos, life);
        pk.velFlash = float4(vel, flash);
    }
    particles[i] = pk;
}

struct BokehOut {
    float4 position [[position]];
    float2 uv;
    float4 colorCoc; // rgb HDR glow, a depth
    float cocRadius;
};

vertex BokehOut planktonVertex(device const Plankton* particles [[buffer(0)]],
                               constant SimUniforms& sim [[buffer(1)]],
                               uint vid [[vertex_id]], uint iid [[instance_id]]) {
    constexpr float2 quad[] = { {-1,-1}, {1,-1}, {1,1}, {-1,-1}, {1,1}, {-1,1} };
    float2 q = quad[vid];
    Plankton pk = particles[iid];
    float3 pos = pk.posLife.xyz;
    float3 toP = pos - sim.cameraPos.xyz;
    float z = dot(toP, sim.cameraForward.xyz);
    if (z <= 0.45) {
        return {float4(2.0, 2.0, 0.0, 1.0), q, float4(0.0), 1.0};
    }

    float aspect = sim.cameraRight.w / max(1.0, sim.cameraUp.w);
    float lens = sim.cameraPos.w;
    float x = dot(toP, sim.cameraRight.xyz) / (z * lens * aspect);
    float y = dot(toP, sim.cameraUp.xyz) / (z * lens);

    float focusDist = max(1.5, sim.cameraForward.w);
    float coc = clamp(abs(z - focusDist) / focusDist * 0.015, 0.0022, 0.016);
    float fade = sin(saturate(pk.posLife.w) * 3.14159265);
    float flash = pk.velFlash.w;
    float keep = (flash > 0.28 || (iid % 3u) == 0u) ? 1.0 : 0.25;
    float3 baseCol = mix(float3(0.14, 0.48, 0.85), float3(0.18, 1.25, 1.18), flash);
    if (pos.y < -0.25 && length(pos.xz) > 2.6) {
        baseCol = mix(baseCol, float3(1.35, 0.52, 0.16), 0.55);
    }
    float energy = (0.06 + 0.72 * pow(flash, 1.5)) * keep * (0.0032 / coc) * fade * (0.35 + 0.85 * sim.opticsAndEnv.x);
    float2 clip = float2(x, y) + q * float2(coc, coc * aspect);
    return {float4(clip, 0.0, 1.0), q, float4(baseCol * energy, z), coc};
}

fragment float4 planktonFragment(BokehOut in [[stage_in]],
                                 texture2d<float, access::sample> hdrDepth [[texture(0)]]) {
    float r2 = dot(in.uv, in.uv);
    if (r2 > 1.0) discard_fragment();
    constexpr sampler s(coord::pixel, filter::nearest, address::clamp_to_edge);
    float sceneDepth = hdrDepth.sample(s, in.position.xy).a;
    if (sceneDepth > 0.01 && in.colorCoc.a > sceneDepth + 0.06) {
        discard_fragment();
    }
    float disc = smoothstep(1.0, 0.68, r2);
    float ring = 0.52 + 0.58 * smoothstep(0.45, 0.88, r2);
    return float4(in.colorCoc.rgb * disc * ring, disc * 0.35);
}

// -----------------------------------------------------------------------------
// Live per-frame 64^3 3D volumetric underwater radiance & scattering injection
// -----------------------------------------------------------------------------
kernel void injectVolumeRadiance(texture3d<float, access::write> vol [[texture(0)]],
                                 texture3d<float, access::sample> turb [[texture(1)]],
                                 constant SimUniforms& sim [[buffer(0)]],
                                 uint3 p [[thread_position_in_grid]]) {
    constexpr sampler tile(coord::normalized, filter::linear, address::repeat);
    float3 uvw = (float3(p) + 0.5) / 64.0;
    float3 world = float3(
        mix(-8.5, 8.5, uvw.x),
        mix(-2.8, 4.8, uvw.y),
        mix(-8.5, 8.5, uvw.z)
    );

    float time = sim.timeAndSwim.x;
    float biolum = sim.opticsAndEnv.x;
    float atmos = sim.opticsAndEnv.z;
    float shock = sim.opticsAndEnv.w;

    float4 n = turb.sample(tile, world * 0.08 + float3(0.0, -time * 0.025, 0.0));
    float4 n2 = turb.sample(tile, world * 0.21 + float3(time * 0.015, -time * 0.04, 0.0));

    // Focused downwelling sun caustic shafts through ocean surface waves above.
    float3 sunDir = normalize(float3(-0.22, 1.0, -0.32));
    float2 shaftUV = (world.xz - sunDir.xz / sunDir.y * (4.8 - world.y)) * 0.34;
    float caustic = pow(saturate(0.5 + 0.5 * sin(shaftUV.x * 2.1 + time * 0.65 + n.x * 3.0)
                                     * cos(shaftUV.y * 2.3 - time * 0.52 + n.y * 3.0)), 6.0);
    float columnShadow = 1.0;
    for (int k = 0; k < 6; k++) {
        float a = float(k) * (TAU / 6.0) + 0.16;
        float2 cXZ = float2(8.0 * cos(a), 8.0 * sin(a));
        float2 toP = world.xz - cXZ - sunDir.xz / sunDir.y * (4.8 - world.y) * 0.25;
        float shadow = exp(-dot(toP, toP) * 1.3);
        columnShadow *= (1.0 - 0.65 * shadow);
    }
    float depthAtten = exp(-max(0.0, 4.6 - world.y) * 0.58);
    float radialCenter = exp(-dot(world.xz, world.xz) * 0.045);
    float3 sunLight = float3(0.008, 0.095, 0.185) * (0.015 + 1.65 * caustic) * depthAtten * columnShadow * radialCenter * (0.25 + 1.05 * atmos);

    // Hero medusa bioluminescent cyan-aquamarine & rose core glow.
    float3 dHero = world - sim.heroCenter.xyz;
    float dH2 = dot(dHero, dHero);
    float3 heroGlow = (float3(0.04, 0.45, 0.72) * (1.0 + 1.4 * shock) * exp(-dH2 * 0.75)
                    + float3(0.75, 0.12, 0.46) * exp(-dot(dHero - float3(0.0, 0.12, 0.0), dHero - float3(0.0, 0.12, 0.0)) * 1.65))
                    * (0.28 + 0.82 * biolum);

    // Companion medusae pools of cyan-violet light.
    float3 dC1 = world - sim.comp1Center.xyz;
    float3 dC2 = world - sim.comp2Center.xyz;
    float3 compGlow = (float3(0.06, 0.52, 0.72) * exp(-dot(dC1, dC1) * 1.65)
                    + float3(0.18, 0.36, 0.85) * exp(-dot(dC2, dC2) * 1.85)) * (0.25 + 0.75 * biolum);

    // Warm amber hydrothermal vent plumes rising from the 6 mineral chimneys.
    float3 ventGlow = float3(0.0);
    for (int k = 0; k < 6; k++) {
        float a = float(k) * (TAU / 6.0);
        float vr = (k % 2 == 0) ? 3.85 : 4.65;
        float3 ventMouth = float3(vr * cos(a), -0.35, vr * sin(a));
        float3 dv = world - ventMouth;
        float mouth = exp(-dot(dv, dv) * 2.4);
        float plume = exp(-dot(dv.xz, dv.xz) * 2.1) * smoothstep(-0.5, 0.25, dv.y) * exp(-max(0.0, dv.y) * 1.05);
        ventGlow += float3(1.10, 0.30, 0.05) * (mouth * 0.78 + plume * (0.16 + 0.32 * n2.w)) * (0.25 + 0.95 * atmos);
    }

    float density = 0.008 + 0.010 * n.x + 0.010 * n2.w + 0.024 * caustic * depthAtten;
    float3 radiance = sunLight + heroGlow + compGlow + ventGlow;
    vol.write(float4(radiance, density), p);
}
]=]

local raytraceSource = [=[
#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace metal::raytracing;

constant float TAU = 6.28318530718;

struct SphereHit {
    bool accepted [[accept_intersection]];
    float t [[distance]];
};

[[intersection(bounding_box, triangle_data, instancing, world_space_data)]]
SphereHit unitSphere(float3 o [[origin]], float3 d [[direction]],
                     float lo [[min_distance]], float hi [[max_distance]]) {
    float a = dot(d, d), b = dot(o, d), disc = b * b - a * (dot(o, o) - 1.0);
    if (disc < 0.0) return {false, 0.0};
    float s = sqrt(disc), t = (-b - s) / a;
    if (t < lo) t = (-b + s) / a;
    return {t >= lo && t <= hi, t};
}

using Table = intersection_function_table<triangle_data, instancing, world_space_data>;
using Scene = instance_acceleration_structure;
using Hit = intersection_result<triangle_data, instancing, world_space_data>;

struct ViewParams {
    float4 eyeTime;      // xyz eye, w time
    float4 rightBiolum;  // xyz right, w biolum
    float4 upIrid;       // xyz up, w iridescence
    float4 fwdAtmos;     // xyz forward, w atmosphere
    float4 viewGrid;     // x width, y height, z lensScale, w sampleOrdinal
    float4 jitterShock;  // x jitterX, y jitterY, z shockPower, w cadence
    float4 heroCenter;   // xyz heroCenter, w unused
};

float hash21(float2 p) {
    float3 q = fract(p.xyx * float3(0.1031, 0.1030, 0.0973));
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

float noise2(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash21(i), hash21(i + float2(1.0, 0.0)), f.x),
               mix(hash21(i + float2(0.0, 1.0)), hash21(i + 1.0), f.x), f.y);
}

float fbm2(float2 p) {
    float sum = 0.0, amp = 0.52;
    for (int j = 0; j < 5; j++) {
        sum += amp * noise2(p);
        p = float2(1.69 * p.x + 1.16 * p.y, -1.16 * p.x + 1.69 * p.y) + 11.3;
        amp *= 0.49;
    }
    return sum;
}

float plateEdge(float2 p) {
    float2 cell = floor(p), f = fract(p);
    float first = 9.0, second = 9.0;
    for (int z = -1; z <= 1; z++) {
        for (int x = -1; x <= 1; x++) {
            float2 k = float2(x, z);
            float2 pt = k + 0.18 + 0.64 * float2(hash21(cell + k), hash21(cell + k + 32.7)) - f;
            float d = dot(pt, pt);
            if (d < first) { second = first; first = d; }
            else second = min(second, d);
        }
    }
    return sqrt(second) - sqrt(first);
}

// Physical 3-wavelength Airy thin-film interference reflectance curve.
float3 thinFilmIridescence(float cosTheta, float thicknessNm) {
    float sin2 = max(0.0, 1.0 - cosTheta * cosTheta);
    float nFilm = 1.38;
    float cosFilm = sqrt(max(0.02, 1.0 - sin2 / (nFilm * nFilm)));
    float opd = 2.0 * nFilm * thicknessNm * cosFilm;
    float3 lambda = float3(630.0, 532.0, 465.0);
    float3 phase = TAU * opd / lambda + 3.14159265;
    float3 irid = 0.5 + 0.5 * cos(phase);
    return mix(float3(0.25, 0.72, 1.0), irid, 0.86);
}

float3 ctenophoreRainbow(float u, float v, float time) {
    float wave = fract(u * 1.2 - time * 0.48 + v * 0.3);
    float3 spectral = 0.55 + 0.45 * cos(TAU * (wave + float3(0.00, 0.33, 0.67)));
    return spectral;
}

float3 waterAbsorb(float dist) {
    return exp(-dist * float3(0.24, 0.09, 0.055));
}

float3 abyssalBackdrop(float3 d, float time, float atmos) {
    float up = saturate(d.y * 0.5 + 0.5);
    float3 deep = float3(0.00008, 0.0003, 0.0014);
    float3 mid = float3(0.0003, 0.0015, 0.0055);
    float3 upper = float3(0.0016, 0.014, 0.036) * (0.40 + 0.75 * atmos);
    float3 col = mix(deep, mid, smoothstep(0.24, 0.68, up));
    col = mix(col, upper, smoothstep(0.62, 0.98, up));
    float2 skyUV = d.xz / max(0.25, d.y + 0.35);
    float ripple = pow(0.5 + 0.5 * sin(skyUV.x * 5.0 + time * 0.8) * cos(skyUV.y * 5.3 - time * 0.7), 7.0);
    col += float3(0.015, 0.12, 0.22) * ripple * smoothstep(0.32, 0.94, d.y) * (0.35 + 0.85 * atmos);
    // Subtle diagonal crepuscular sunbeams filtering down through pelagic water.
    float2 beamUV = float2(d.x - 0.28 * d.y, d.z - 0.22 * d.y) * 6.0;
    float shafts = pow(0.5 + 0.5 * sin(beamUV.x + sin(beamUV.y * 0.7 + time * 0.3)), 5.0) * smoothstep(0.08, 0.68, d.y);
    col += float3(0.008, 0.052, 0.098) * shafts * (0.3 + 0.8 * atmos);
    return col;
}

float voronoiCaustic(float2 p, float time) {
    float2 warp = float2(
        sin(p.y * 1.45 + time * 0.72) + 0.5 * cos(p.x * 2.1 - time * 0.55),
        cos(p.x * 1.55 - time * 0.68) + 0.5 * sin(p.y * 2.3 + time * 0.62)
    );
    p += 0.42 * warp;
    float2 g = floor(p), f = fract(p);
    float minD = 8.0, secD = 8.0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            float2 cell = g + float2(x, y);
            float h0 = hash21(cell);
            float h1 = hash21(cell + 37.2);
            float2 pt = float2(x, y) + 0.5 + 0.36 * float2(sin(time * 0.85 + h0 * TAU), cos(time * 0.78 + h1 * TAU)) - f;
            float d = dot(pt, pt);
            if (d < minD) { secD = minD; minD = d; }
            else if (d < secD) { secD = d; }
        }
    }
    return exp(-sqrt(max(0.0, secD - minD)) * 10.5);
}

float3 integrateVolume(float3 ro, float3 rd, float maxT, float jitter,
                       texture3d<float, access::sample> radVol, float atmos) {
    constexpr sampler s(coord::normalized, filter::linear, address::clamp_to_edge);
    float endT = min(maxT, 16.0);
    if (endT <= 0.05) return float3(0.0);
    const int steps = 20;
    float dt = endT / float(steps);
    float3 sum = float3(0.0);
    float3 trans = float3(1.0);
    for (int i = 0; i < steps; i++) {
        float t = (float(i) + jitter) * dt;
        float3 p = ro + rd * t;
        float3 uvw = float3(
            (p.x + 8.5) / 17.0,
            (p.y + 2.8) / 7.6,
            (p.z + 8.5) / 17.0
        );
        if (all(uvw >= 0.0 && uvw <= 1.0)) {
            float4 vol = radVol.sample(s, uvw);
            float sigma = vol.a * (0.45 + 0.65 * atmos);
            float3 scatter = vol.rgb * sigma * dt;
            sum += trans * scatter * waterAbsorb(t * 0.55);
            trans *= exp(-sigma * dt * float3(0.18, 0.09, 0.06));
        }
    }
    return sum;
}

float visibility(Scene scene, Table table, float3 pos, float3 normal, float3 toLight) {
    float len = length(toLight);
    if (len < 0.01) return 1.0;
    intersector<triangle_data, instancing, world_space_data> shadow;
    ray r(pos + normal * 0.008, toLight / len, 0.008, len - 0.02);
    auto sHit = shadow.intersect(r, scene, 0xff, table);
    if (sHit.type == intersection_type::none) return 1.0;
    if (sHit.instance_id == 0u) return 0.86; // Translucent medusa passes most downwelling light.
    return 0.14;
}

float3 hexCrystalNormal(float3 objP) {
    float ang = atan2(objP.z, objP.x);
    float facetA = (floor((ang < 0.0 ? ang + TAU : ang) / (TAU / 6.0)) + 0.5) * (TAU / 6.0);
    if (objP.y > 0.84) {
        return normalize(float3(cos(facetA) * 0.82, 0.57, sin(facetA) * 0.82));
    }
    return normalize(float3(cos(facetA), 0.10, sin(facetA)));
}

float3 shadeOpaque(Hit hit, ray r, Scene scene, Table table,
                   texture2d<float, access::read> profiles,
                   texture2d<float, access::read> metas,
                   constant ViewParams& view) {
    float3 pos = r.origin + hit.distance * r.direction;
    float4x3 inv = hit.world_to_object_transform;
    float3 objP = inv * float4(pos, 1.0);
    uint4 meta = uint4(round(metas.read(uint2(hit.instance_id, 0u)) * 255.0));
    uint mat = meta.r;
    uint detail = meta.b;
    float time = view.eyeTime.w;
    float atmos = view.fwdAtmos.w;
    float biolum = view.rightBiolum.w;

    float3 n;
    if (hit.type == intersection_type::bounding_box) {
        n = normalize(objP);
    } else if (mat == 4u) {
        n = hexCrystalNormal(objP);
    } else {
        uint station = hit.primitive_id / max(1u, 2u * meta.a);
        float3 prof = profiles.read(uint2(station, meta.g)).rgb;
        float2 radial = objP.xz / max(length(objP.xz), 1e-5);
        float2 tilt = 2.0 * prof.rg - 1.0;
        n = float3(radial.x * tilt.x, tilt.y, radial.y * tilt.x);
    }
    n = normalize(n * float3x3(inv[0], inv[1], inv[2]));
    if (dot(n, r.direction) > 0.0) n = -n;

    // 5-octave fbm mineral relief on basalt floor, sea-stacks, and sulfide chimneys.
    float rockGrain = 0.5;
    if (mat == 2u) {
        float eps = 0.045;
        float h0 = fbm2(pos.xz * 2.4 + pos.y * 0.5);
        float hx = fbm2((pos.xz + float2(eps, 0.0)) * 2.4 + pos.y * 0.5);
        float hz = fbm2((pos.xz + float2(0.0, eps)) * 2.4 + pos.y * 0.5);
        float hy = fbm2(pos.xy * 3.0 + pos.z * 0.8);
        n = normalize(n + float3((h0 - hx) * 2.2, (hy - 0.5) * 0.12, (h0 - hz) * 2.2));
        rockGrain = h0;
    } else if (mat == 3u) {
        float2 cUV = float2(atan2(objP.z, objP.x) * 2.4, objP.y * 3.2);
        float eps = 0.035;
        float h0 = fbm2(cUV * 2.6);
        float hu = fbm2((cUV + float2(eps, 0.0)) * 2.6);
        float hv = fbm2((cUV + float2(0.0, eps)) * 2.6);
        float2 tang = float2(-objP.z, objP.x) / max(length(objP.xz), 1e-4);
        n = normalize(n + float3(tang.x * (h0 - hu) * 2.0, (h0 - hv) * 1.4, tang.y * (h0 - hu) * 2.0));
        rockGrain = h0;
    }

    float3 sunDir = normalize(float3(-0.22, 1.0, -0.32));
    float3 toHero = view.heroCenter.xyz - pos;
    float heroDist2 = dot(toHero, toHero);
    float3 heroDir = toHero * rsqrt(max(0.05, heroDist2));

    float sunVis = visibility(scene, table, pos, n, sunDir * 12.0);
    float sunNL = saturate(dot(n, sunDir));
    float heroNL = saturate(dot(n, heroDir));
    float3 H = normalize(heroDir - r.direction);
    float specPow = (mat == 4u || mat == 5u) ? 72.0 : 22.0;
    float specAmt = (mat == 4u || mat == 5u) ? 1.10 : 0.14;
    float spec = pow(saturate(dot(n, H)), specPow) * specAmt;

    float3 albedo = float3(0.008, 0.012, 0.020);
    float3 emissive = float3(0.0);
    if (mat == 2u) {
        // Deep volcanic pillow basalt floor & columnar sea-stacks with organic double-octave caustic web.
        albedo = mix(float3(0.004, 0.007, 0.012), float3(0.016, 0.022, 0.030), rockGrain);
        if (detail == 1u) {
            float c1 = voronoiCaustic(pos.xz * 0.78, time);
            float c2 = voronoiCaustic(pos.xz * 1.42 + float2(3.7, -2.1), -time * 0.72);
            float causticWeb = (0.62 * c1 + 0.38 * c2) * exp(-dot(pos.xz, pos.xz) * 0.06);
            emissive += float3(0.015, 0.22, 0.34) * causticWeb * saturate(n.y) * sunVis * (0.35 + 0.85 * atmos);
        }
    } else if (mat == 3u) {
        // Dark craggy sulfide chimney with Voronoi plate-edge magma fissures & hot orifice throat.
        albedo = mix(float3(0.006, 0.007, 0.010), float3(0.018, 0.015, 0.013), rockGrain);
        float2 cUV = float2(atan2(objP.z, objP.x) * 2.4, objP.y * 3.2);
        float seams = plateEdge(cUV + 0.45 * float2(fbm2(cUV * 1.8), fbm2(cUV * 1.8 + 11.3)));
        float hotCrack = pow(1.0 - smoothstep(0.008, 0.085, seams), 2.2);
        float throat = smoothstep(1.58, 1.86, objP.y) * smoothstep(0.26, 0.05, length(objP.xz));
        float ventPulse = 0.75 + 0.25 * sin(time * 2.6 + objP.y * 3.0);
        emissive += float3(2.8, 0.46, 0.03) * (hotCrack * 1.55 + throat * 2.2) * ventPulse * (0.35 + 0.95 * atmos);
    }

    float3 col = albedo * (float3(0.006, 0.028, 0.062) + float3(0.10, 0.40, 0.60) * sunNL * sunVis * (0.35 + 0.85 * atmos));
    col += (albedo * 1.4 + spec) * float3(0.08, 0.72, 1.05) * heroNL / (0.65 + heroDist2 * 0.34) * (0.35 + 0.85 * biolum);
    col += emissive;
    if (detail == 1u) {
        // Organic glowing volcanic sediment around the 6 chimney bases.
        for (int k = 0; k < 6; k++) {
            float a = float(k) * (TAU / 6.0);
            float vr = (k % 2 == 0) ? 3.85 : 4.65;
            float2 cp = float2(vr * cos(a), vr * sin(a));
            float d2 = dot(pos.xz - cp, pos.xz - cp);
            col += float3(0.55, 0.14, 0.02) * exp(-d2 * 1.9) * (0.35 + 0.65 * rockGrain) * (0.3 + 0.85 * atmos);
        }
    }
    // Seamless horizon extinction so the caldera rim melts smoothly into the abyss.
    float abyssFog = smoothstep(5.0, 8.8, length(pos.xz));
    return mix(col, abyssalBackdrop(r.direction, time, atmos) * waterAbsorb(6.0), abyssFog);
}

kernel void raytraceAbyss(Scene scene [[buffer(0)]],
                          Table table [[buffer(1)]],
                          constant ViewParams& view [[buffer(2)]],
                          texture2d<float, access::read> profiles [[texture(0)]],
                          texture2d<float, access::read> metas [[texture(1)]],
                          texture2d<float, access::read> attrTex [[texture(2)]],
                          texture3d<float, access::sample> radVol [[texture(3)]],
                          texture2d<float, access::write> hdrRaw [[texture(4)]],
                          uint2 pixel [[thread_position_in_grid]]) {
    uint2 size = uint2(view.viewGrid.xy);
    if (any(pixel >= size)) return;

    float2 jitter = view.jitterShock.xy;
    float2 uv = ((float2(pixel) + 0.5 + jitter) / float2(size) * 2.0 - 1.0) * float2(float(size.x) / float(size.y), -1.0);
    uv *= view.viewGrid.z;

    float3 ro = view.eyeTime.xyz;
    float3 rd = normalize(view.fwdAtmos.xyz + uv.x * view.rightBiolum.xyz + uv.y * view.upIrid.xyz);

    float time = view.eyeTime.w;
    float biolum = view.rightBiolum.w;
    float iridStrength = view.upIrid.w;
    float atmos = view.fwdAtmos.w;
    float shock = view.jitterShock.z;
    float volJitter = fract(hash21(float2(pixel)) + view.viewGrid.w * 0.61803398875);

    intersector<triangle_data, instancing, world_space_data> tracer;
    ray curRay(ro, rd, 0.01, 60.0);

    float3 accumColor = float3(0.0);
    float3 throughput = float3(1.0);
    float primaryDist = 40.0;
    bool gotPrimary = false;

    // Multi-layer refractive & translucent traversal (up to 5 transparent crossings).
    for (int bounce = 0; bounce < 5; bounce++) {
        auto hit = tracer.intersect(curRay, scene, 0xff, table);
        if (hit.type == intersection_type::none) {
            float3 bg = abyssalBackdrop(curRay.direction, time, atmos);
            float3 vol = integrateVolume(curRay.origin, curRay.direction, 14.0, volJitter, radVol, atmos);
            accumColor += throughput * (bg * waterAbsorb(8.0) + vol);
            break;
        }

        float3 hitPos = curRay.origin + hit.distance * curRay.direction;
        if (!gotPrimary) {
            primaryDist = length(hitPos - ro);
            gotPrimary = true;
        }

        // Integrate volumetric scattering along this underwater ray segment.
        float3 segVol = integrateVolume(curRay.origin, curRay.direction, hit.distance, volJitter, radVol, atmos);
        accumColor += throughput * segVol;
        throughput *= waterAbsorb(hit.distance * 0.42);

        uint4 meta = uint4(round(metas.read(uint2(hit.instance_id, 0u)) * 255.0));
        uint mat = meta.r;

        if (mat == 2u || mat == 3u) {
            // Opaque volcanic basalt or hydrothermal sulfide chimney terminates traversal.
            float3 surfaceCol = shadeOpaque(hit, curRay, scene, table, profiles, metas, view);
            accumColor += throughput * surfaceCol;
            break;
        }

        if (mat == 4u || mat == 5u) {
            // True refractive & reflective aragonite crystals (4u) and pelagic glass orbs (5u).
            float4x3 inv = hit.world_to_object_transform;
            float3 objP = inv * float4(hitPos, 1.0);
            float3 localN = (mat == 4u) ? hexCrystalNormal(objP) : normalize(objP);
            float3 n = normalize(localN * float3x3(inv[0], inv[1], inv[2]));
            bool frontFacing = dot(n, curRay.direction) < 0.0;
            if (!frontFacing) n = -n;

            float cosT = saturate(dot(-curRay.direction, n));
            float fres = 0.05 + 0.95 * pow(1.0 - cosT, 3.8);
            float3 irid = thinFilmIridescence(cosT, (mat == 4u ? 490.0 + objP.y * 140.0 : 510.0 + time * 35.0));

            if (bounce == 0) {
                float3 reflDir = reflect(curRay.direction, n);
                ray reflRay(hitPos + n * 0.008, reflDir, 0.008, 18.0);
                auto rHit = tracer.intersect(reflRay, scene, 0xff, table);
                float3 reflCol = abyssalBackdrop(reflDir, time, atmos);
                if (rHit.type != intersection_type::none) {
                    uint4 rMeta = uint4(round(metas.read(uint2(rHit.instance_id, 0u)) * 255.0));
                    if (rMeta.r == 2u || rMeta.r == 3u) {
                        reflCol = shadeOpaque(rHit, reflRay, scene, table, profiles, metas, view) * waterAbsorb(rHit.distance * 0.4);
                    } else {
                        reflCol = float3(0.16, 0.72, 1.02) * (0.45 + 0.65 * biolum);
                    }
                }
                accumColor += throughput * reflCol * fres * mix(float3(1.0), irid, 0.75 * iridStrength);
            }

            if (mat == 4u) {
                float3 internalGlow = float3(2.4, 0.58, 0.07) * exp(-max(0.0, objP.y) * 2.3) * (0.35 + 0.9 * atmos)
                                    + float3(0.10, 0.75, 1.0) * smoothstep(0.5, 1.25, objP.y) * 0.25 * biolum;
                accumColor += throughput * internalGlow;
                throughput *= float3(0.76, 0.92, 0.98) * (1.0 - 0.25 * fres);
            } else {
                float3 pearlGlow = float3(0.20, 0.90, 1.10) * pow(cosT, 14.0) * 0.35 * biolum
                                 + irid * fres * 0.35 * iridStrength;
                accumColor += throughput * pearlGlow;
                throughput *= float3(0.90, 0.96, 1.0) * (1.0 - 0.20 * fres);
            }

            float ior = (mat == 4u) ? 1.52 : 1.45;
            float eta = frontFacing ? (1.333 / ior) : (ior / 1.333);
            float3 refracted = refract(curRay.direction, n, eta);
            float3 nextDir = (length(refracted) > 0.01) ? normalize(refracted) : reflect(curRay.direction, n);
            curRay = ray(hitPos + curRay.direction * 0.014, nextDir, 0.01, 50.0);
            continue;
        }

        // Smooth C1 barycentric interpolation from live deformed medusaAttrTex!
        uint triID = hit.primitive_id;
        uint gx = triID & 127u;
        uint gy = triID >> 7u;
        uint baseX = gx * 4u;
        float4 a0 = attrTex.read(uint2(baseX + 0u, gy));
        float4 a1 = attrTex.read(uint2(baseX + 1u, gy));
        float4 a2 = attrTex.read(uint2(baseX + 2u, gy));
        float4 a3 = attrTex.read(uint2(baseX + 3u, gy));

        float2 bary = hit.triangle_barycentric_coord;
        float w0 = max(0.0, 1.0 - bary.x - bary.y);
        float3 n = normalize(a0.xyz * w0 + a1.xyz * bary.x + a2.xyz * bary.y);
        float sCoord = a0.w * w0 + a1.w * bary.x + a2.w * bary.y;
        float vCoord = a3.x * w0 + a3.y * bary.x + a3.z * bary.y;

        bool frontFacing = dot(n, curRay.direction) < 0.0;
        if (!frontFacing) n = -n;

        float cosTheta = saturate(dot(-curRay.direction, n));
        float fresnel = 0.04 + 0.96 * pow(1.0 - cosTheta, 4.2);

        uint rawCode = uint(round(a3.w));
        uint lowCode = rawCode & 31u;
        uint partKind = lowCode & 7u;
        float glow = float(rawCode >> 5u) * (1.0 / 64.0);
        float filmNm = 380.0 + 200.0 * sCoord + 65.0 * sin(vCoord * TAU * 8.0 + time * 1.4);

        float3 irid = thinFilmIridescence(cosTheta, filmNm);
        float3 comb = ctenophoreRainbow(sCoord, vCoord, time);

        float3 emission = float3(0.0);
        float3 transmitTint = float3(0.76, 0.93, 0.99);
        float opacity = 0.24;

        if (partKind == 0u) {
            // Outer bell mesoglea: crystal-clear sapphire glass in center, fine ciliary comb plates & Airy rim iridescence.
            float cilia = 0.55 + 0.45 * sin(sCoord * 150.0 - time * 8.0);
            float combWave = pow(max(0.0, cos(vCoord * TAU * 8.0)), 22.0) * cilia;
            float radialCanal = pow(max(0.0, cos(vCoord * TAU * 8.0)), 52.0);
            float rimMask = smoothstep(0.68, 1.0, sCoord);
            float scallopBorder = pow(max(0.0, sin(vCoord * TAU * 16.0)), 8.0) * smoothstep(0.78, 1.0, sCoord);
            float3 bodyBiolum = mix(float3(0.012, 0.32, 0.85), float3(0.45, 0.10, 0.92), sCoord);
            emission += bodyBiolum * glow * 0.24 * (0.25 + 0.85 * biolum) * (0.10 + 0.90 * rimMask);
            emission += comb * combWave * (0.78 + 1.25 * shock) * (0.2 + 0.90 * biolum);
            emission += float3(0.10, 0.80, 1.15) * radialCanal * 0.42 * (0.25 + 0.85 * biolum);
            emission += float3(0.08, 0.88, 1.12) * scallopBorder * 0.55 * (0.3 + 0.8 * biolum);
            emission += irid * fresnel * (0.95 * iridStrength + 0.34 * rimMask);
            transmitTint = mix(float3(0.86, 0.94, 1.0), float3(0.38, 0.74, 0.98), fresnel * 0.75);
            opacity = mix(0.05, 0.44, fresnel);
        } else if (partKind == 1u) {
            // Carved 4 cloverleaf/horseshoe gonads + central manubrium inside the clear subumbrella dome.
            float lobe4 = pow(max(0.0, cos(vCoord * TAU * 4.0)), 2.2);
            float ringS = exp(-pow((sCoord - 0.44) / 0.16, 2.0));
            float manubrium = smoothstep(0.28, 0.05, sCoord);
            float organMask = saturate(manubrium + ringS * lobe4 * 1.3) * (1.0 - smoothstep(0.68, 0.95, sCoord));
            float3 coreCol = mix(float3(1.55, 0.09, 0.50), float3(2.05, 0.62, 0.07), 0.35 + 0.45 * sin(vCoord * TAU * 4.0 + time));
            emission += coreCol * glow * 0.85 * (0.3 + 0.85 * biolum) * organMask;
            emission += irid * fresnel * 0.28 * iridStrength * organMask;
            transmitTint = mix(float3(1.0), float3(0.92, 0.42, 0.68), organMask);
            opacity = 0.58 * organMask;
        } else if (partKind == 2u) {
            // Sheer gossamer ruffled helical oral arms: translucent center fold + luminous lace edges.
            float wAbs = clamp(abs(vCoord * TAU), 0.0, 1.0);
            float gossamerEdge = pow(wAbs, 3.0);
            float silkRib = 0.70 + 0.30 * sin(wAbs * 26.0 + sCoord * 10.0);
            float3 armCol = mix(float3(0.06, 0.78, 1.10), float3(1.30, 0.16, 0.72), saturate(sCoord * 0.92));
            emission += armCol * glow * 0.72 * (0.12 + 0.88 * gossamerEdge) * silkRib * (0.3 + 0.85 * biolum);
            emission += irid * fresnel * 0.36 * iridStrength * (0.25 + 0.75 * gossamerEdge);
            transmitTint = mix(float3(0.90, 0.95, 1.0), float3(0.62, 0.80, 0.98), gossamerEdge);
            opacity = mix(0.05, 0.36, max(fresnel * 0.75, gossamerEdge));
        } else {
            // Delicate beaded marginal tentacles: glowing cyan filaments with rose-gold nematocyst pearls.
            float3 tentCol = mix(float3(0.10, 0.86, 1.08), float3(1.32, 0.34, 0.80), smoothstep(0.50, 1.10, glow));
            emission += tentCol * glow * 0.80 * (0.3 + 0.85 * biolum);
            opacity = 0.65;
        }

        // Secondary BVH glossy reflection on primary bell surface for sharp environmental reflections!
        if (bounce == 0 && (partKind == 0u || partKind == 1u)) {
            float3 reflDir = reflect(curRay.direction, n);
            ray reflRay(hitPos + n * 0.01, reflDir, 0.01, 20.0);
            auto rHit = tracer.intersect(reflRay, scene, 0xff, table);
            float3 reflCol = abyssalBackdrop(reflDir, time, atmos);
            if (rHit.type != intersection_type::none) {
                uint4 rMeta = uint4(round(metas.read(uint2(rHit.instance_id, 0u)) * 255.0));
                if (rMeta.r != 1u) {
                    reflCol = shadeOpaque(rHit, reflRay, scene, table, profiles, metas, view) * waterAbsorb(rHit.distance * 0.4);
                } else {
                    reflCol = float3(0.15, 0.65, 0.95) * (0.4 + 0.6 * biolum);
                }
            }
            emission += reflCol * fresnel * irid * (0.55 + 0.65 * iridStrength);
        }

        accumColor += throughput * emission;
        throughput *= transmitTint * (1.0 - opacity * 0.55);

        // Refract ray slightly through mesoglea membrane.
        float eta = frontFacing ? (1.333 / 1.385) : (1.385 / 1.333);
        float3 refracted = refract(curRay.direction, n, eta);
        float3 nextDir = (length(refracted) > 0.01 && partKind == 0u) ? normalize(mix(curRay.direction, refracted, 0.52)) : curRay.direction;
        curRay = ray(hitPos + curRay.direction * 0.012, nextDir, 0.01, 50.0);
    }

    hdrRaw.write(float4(max(accumColor, 0.0), primaryDist), pixel);
}
]=]

local postSource = [=[
#include <metal_stdlib>
using namespace metal;

kernel void accumResolve(texture2d<float, access::read> raw [[texture(0)]],
                         texture2d<float, access::read> plankton [[texture(1)]],
                         texture2d<float, access::read> history [[texture(2)]],
                         texture2d<float, access::write> outTex [[texture(3)]],
                         constant float4& params [[buffer(0)]],
                         uint2 p [[thread_position_in_grid]]) {
    float3 cur = raw.read(p).rgb + plankton.read(p).rgb;
    float count = max(1.0, params.x);
    float3 val = (count <= 1.5) ? cur : mix(history.read(p).rgb, cur, 1.0 / count);
    outTex.write(float4(val, 1.0), p);
}

kernel void bloomDown1(texture2d<float, access::sample> raw [[texture(0)]],
                       texture2d<float, access::sample> plankton [[texture(1)]],
                       texture2d<float, access::write> dst [[texture(2)]],
                       constant float4& info [[buffer(0)]],  // x: srcW, y: srcH, z: dstW, w: dstH
                       constant float4& flags [[buffer(1)]], // x: addPlankton
                       uint2 p [[thread_position_in_grid]]) {
    constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_edge);
    float2 srcSize = info.xy;
    float2 center = (float2(p) + 0.5) * srcSize / info.zw;
    float3 sum = float3(0.0);
    constexpr float2 offs[] = { {0,0}, {-1,-1}, {1,-1}, {-1,1}, {1,1} };
    constexpr float wts[] = { 0.4, 0.15, 0.15, 0.15, 0.15 };
    for (int i = 0; i < 5; i++) {
        float2 sp = clamp(center + offs[i] * 1.2, 0.5, srcSize - 0.5);
        float3 c = raw.sample(s, sp).rgb;
        if (flags.x > 0.5) c += plankton.sample(s, sp).rgb;
        c = max(c - 0.72, 0.0);
        // Karis firefly suppression.
        float luma = dot(c, float3(0.2126, 0.7152, 0.0722));
        sum += c * (wts[i] / (1.0 + luma * 0.25));
    }
    dst.write(float4(sum, 1.0), p);
}

kernel void bloomDown(texture2d<float, access::sample> src [[texture(0)]],
                      texture2d<float, access::write> dst [[texture(1)]],
                      constant float4& info [[buffer(0)]],
                      uint2 p [[thread_position_in_grid]]) {
    constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_edge);
    float2 srcSize = info.xy;
    float2 center = (float2(p) + 0.5) * srcSize / info.zw;
    float3 sum = float3(0.0);
    constexpr float2 offs[] = { {0,0}, {-1,-1}, {1,-1}, {-1,1}, {1,1} };
    constexpr float wts[] = { 0.36, 0.16, 0.16, 0.16, 0.16 };
    for (int i = 0; i < 5; i++) {
        sum += src.sample(s, clamp(center + offs[i] * 1.5, 0.5, srcSize - 0.5)).rgb * wts[i];
    }
    dst.write(float4(sum, 1.0), p);
}

kernel void anamorphicStreak(texture2d<float, access::sample> src [[texture(0)]],
                             texture2d<float, access::write> dst [[texture(1)]],
                             constant float4& info [[buffer(0)]],
                             uint2 p [[thread_position_in_grid]]) {
    constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_edge);
    float2 srcSize = info.xy;
    float2 center = (float2(p) + 0.5) * srcSize / info.zw;
    float3 sum = float3(0.0);
    float wSum = 0.0;
    for (int i = -6; i <= 6; i++) {
        float w = exp(-0.18 * float(i * i));
        sum += src.sample(s, clamp(center + float2(float(i) * 3.5, 0.0), 0.5, srcSize - 0.5)).rgb * w;
        wSum += w;
    }
    dst.write(float4(sum / wSum, 1.0), p);
}

kernel void bloomUp(texture2d<float, access::sample> base [[texture(0)]],
                    texture2d<float, access::sample> smaller [[texture(1)]],
                    texture2d<float, access::write> dst [[texture(2)]],
                    constant float4& info [[buffer(0)]], // x: smallW, y: smallH, z: dstW, w: dstH
                    uint2 p [[thread_position_in_grid]]) {
    constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_edge);
    float2 uv = (float2(p) + 0.5) / info.zw;
    float2 sPos = uv * info.xy;
    float3 up = float3(0.0);
    constexpr float2 offs[] = { {0,0}, {-1,0}, {1,0}, {0,-1}, {0,1} };
    constexpr float wts[] = { 0.36, 0.16, 0.16, 0.16, 0.16 };
    for (int i = 0; i < 5; i++) {
        up += smaller.sample(s, clamp(sPos + offs[i] * 1.4, 0.5, info.xy - 0.5)).rgb * wts[i];
    }
    float3 b = base.sample(s, clamp(float2(p) + 0.5, 0.5, info.zw - 0.5)).rgb;
    dst.write(float4(b + up * 0.72, 1.0), p);
}

struct DisplayVertex {
    float4 position [[position]];
    float2 uv;
};

vertex DisplayVertex fullscreen(uint i [[vertex_id]]) {
    constexpr float2 corners[] = { float2(-1,-1), float2(3,-1), float2(-1,3) };
    float2 p = corners[i];
    return {float4(p, 0.0, 1.0), p * float2(0.5, -0.5) + 0.5};
}

float3 agxTonemap(float3 val) {
    const float3x3 agxMat = float3x3(
        float3(0.84247906, 0.04232824, 0.04237565),
        float3(0.07843360, 0.87846864, 0.07843360),
        float3(0.07922375, 0.07916613, 0.87914297)
    );
    const float3x3 agxInv = float3x3(
        float3(1.19687900, -0.05289685, -0.05297163),
        float3(-0.09802088, 1.15190313, -0.09804345),
        float3(-0.09902974, -0.09896118, 1.15107368)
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
                           texture2d<float> plankton [[texture(1)]],
                           texture2d<float> bloom [[texture(2)]],
                           texture2d<float> anamorphic [[texture(3)]],
                           constant float4& regions [[buffer(0)]],
                           constant float4& flags [[buffer(1)]]) {
    constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_edge);
    float2 hiH = regions.xy - 0.5;
    float2 hiB = regions.zw - 0.5;
    float2 hiA = flags.xy - 0.5;

    float2 fromCenter = v.uv - 0.5;
    float2 disp = fromCenter * (0.0024 * dot(fromCenter, fromCenter));
    float3 scene = float3(
        hdr.sample(s, clamp((v.uv + disp) * regions.xy, 0.5, hiH)).r,
        hdr.sample(s, clamp(v.uv * regions.xy, 0.5, hiH)).g,
        hdr.sample(s, clamp((v.uv - disp) * regions.xy, 0.5, hiH)).b
    );
    if (flags.z > 0.5) {
        scene += plankton.sample(s, clamp(v.uv * regions.xy, 0.5, hiH)).rgb;
    }

    float3 glow = bloom.sample(s, clamp(v.uv * regions.zw, 0.5, hiB)).rgb;
    float3 streak = anamorphic.sample(s, clamp(v.uv * flags.xy, 0.5, hiA)).rgb;
    float3 c = scene + glow * 0.36 + streak * float3(0.18, 0.52, 0.85) * 0.20;
    c *= 1.0 - 0.18 * dot(fromCenter, fromCenter);

    float3 mapped = agxTonemap(c * 0.98);
    float lum = dot(mapped, float3(0.2126, 0.7152, 0.0722));
    mapped = saturate(mix(float3(lum), mapped, 1.18));
    return float4(pow(mapped, float3(1.0 / 2.2)), 1.0);
}
]=]

local function tex2D(w, h, format)
    return metal.makeTextureDescriptor{width = w, height = h, pixelFormat = format, shaderWrite = true}
end

local turbulenceBake = metal.makeComputePipelineState(simSource, "bakeTurbulence")
local deformPipe = metal.makeComputePipelineState(simSource, "deformMedusa")
local planktonSeedPipe = metal.makeComputePipelineState(simSource, "seedPlankton")
local planktonStepPipe = metal.makeComputePipelineState(simSource, "stepPlankton")
local planktonRenderPipe = metal.makeRenderPipelineState(simSource, "planktonVertex", "planktonFragment", {
    colorFormats = {"rgba16Float"}, blend = "premultipliedAlpha",
})
local volumePipe = metal.makeComputePipelineState(simSource, "injectVolumeRadiance")

local raytracePipe = metal.makeComputePipelineState(raytraceSource, "raytraceAbyss", "unitSphere")

local accumPipe = metal.makeComputePipelineState(postSource, "accumResolve")
local bloomDown1Pipe = metal.makeComputePipelineState(postSource, "bloomDown1")
local bloomDownPipe = metal.makeComputePipelineState(postSource, "bloomDown")
local anamorphicPipe = metal.makeComputePipelineState(postSource, "anamorphicStreak")
local bloomUpPipe = metal.makeComputePipelineState(postSource, "bloomUp")
local displayPipe = metal.makeRenderPipelineState(postSource, "fullscreen", "displayFrame")

local turbulence3D = metal.makeTextureDescriptor{
    type = "3d", width = 64, height = 64, depth = 64, pixelFormat = "bgra8Unorm", shaderWrite = true,
}
local radianceVol3D = metal.makeTextureDescriptor{
    type = "3d", width = 64, height = 64, depth = 64, pixelFormat = "rgba16Float", shaderWrite = true,
}
local medusaAttrTex = tex2D(512, 96, "rgba16Float")

local hdrRaw = tex2D(maxWidth, maxHeight, "rgba16Float")
local hdrHistory = tex2D(maxWidth, maxHeight, "rgba16Float")
local hdrScratch = tex2D(maxWidth, maxHeight, "rgba16Float")
local planktonLayer = metal.makeRenderTexture(maxWidth, maxHeight, "rgba16Float")

local bw1, bh1 = (maxWidth + 1) // 2, (maxHeight + 1) // 2
local bw2, bh2 = (bw1 + 1) // 2, (bh1 + 1) // 2
local bw3, bh3 = (bw2 + 1) // 2, (bh2 + 1) // 2
local awMax, ahMax = bw2, bh3

local bloom1 = tex2D(bw1, bh1, "rgba16Float")
local bloom2 = tex2D(bw2, bh2, "rgba16Float")
local bloom3 = tex2D(bw3, bh3, "rgba16Float")
local bloomUp2 = tex2D(bw2, bh2, "rgba16Float")
local bloomUp1 = tex2D(bw1, bh1, "rgba16Float")
local anamorphic = tex2D(awMax, ahMax, "rgba16Float")

local medusaPositions = metal.makeComputeBuffer(string.rep("\0", 12288 * 36))
local planktonBuf = metal.makeComputeBuffer(string.rep("\0", planktonCount * 32))

local biolum = 0.85
local iridescence = 0.85
local cadence = 0.72
local atmosphere = 0.75

local yaw, pitch, distance, focusY = 0.08, 0.10, 5.65, 0.35
local paused = false
local simTime, lastElapsed = 0.0, nil
local shockStart = nil
local accumCount = 0
local lastCameraKey = ""
local dragX, dragY, dragW, dragH

local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end

local function heroPosition(t)
    return 0.16 * sin(t * 0.25), 1.08 + 0.16 * sin(t * cadence * 2.15 - 0.8), 0.12 * cos(t * 0.21)
end

local function comp1Position(t)
    return -2.15 + 0.22 * sin(t * 0.31 + 1.0), 1.48 + 0.14 * sin(t * cadence * 2.15 + 1.4), -1.65 + 0.18 * cos(t * 0.23)
end

local function comp2Position(t)
    return 1.95 + 0.20 * cos(t * 0.29), 0.22 + 0.12 * sin(t * cadence * 2.15 + 3.2), -1.95 + 0.16 * sin(t * 0.27)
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
    local lensScale = 0.42 * math.max(1.0, 1.0 / aspect)
    return eyeX, eyeY, eyeZ, rightX, rightY, rightZ, upX, upY, upZ, fwdX, fwdY, fwdZ, lensScale
end

local function packSimUniforms(t, dt, w, h)
    local hx, hy, hz = heroPosition(t)
    local c1x, c1y, c1z = comp1Position(t)
    local c2x, c2y, c2z = comp2Position(t)
    local eyeX, eyeY, eyeZ, rx, ry, rz, ux, uy, uz, fx, fy, fz, lensScale = cameraBasis(w, h)
    local shockAge = shockStart and (t - shockStart) or 100.0
    local shockPower = shockAge < 2.6 and math.exp(-shockAge * 1.35) or 0.0
    return string.pack("<ffffffffffffffffffffffffffffffffffff",
        t, dt, cadence, shockAge,
        biolum, iridescence, atmosphere, shockPower,
        hx, hy, hz, t * cadence * 2.15,
        c1x, c1y, c1z, 0.42,
        c2x, c2y, c2z, 0.34,
        eyeX, eyeY, eyeZ, lensScale,
        rx, ry, rz, w,
        ux, uy, uz, h,
        fx, fy, fz, distance
    ), shockPower
end

local function placement(x, y, z, sx, sy, sz, tilt, roll, spin)
    local c, s = cos(tilt or 0), sin(tilt or 0)
    local u, v = cos(roll or 0), sin(roll or 0)
    local a, b = cos(spin or 0), sin(spin or 0)
    return string.pack("<ffffffffffff",
        sx * (u * a - v * s * b), sx * (v * a + u * s * b), -sx * c * b,
        -sy * v * c, sy * u * c, sy * s,
        sz * (u * b + v * s * a), sz * (v * b - u * s * a), sz * c * a,
        x, y, z
    )
end

-- Seed initial deformed medusa geometry BEFORE constructing medusaMesh BLAS!
local initSimBytes = packSimUniforms(0.0, 1 / 30, 960, 600)
metal.compute3D(turbulenceBake, 64, 64, 64, {}, {[0] = turbulence3D})
metal.compute2D(deformPipe, 128, 96, {[0] = medusaPositions, [1] = initSimBytes}, {[0] = medusaAttrTex})
local medusaMesh = {
    as = metal.makeTriangleAccelerationStructure(medusaPositions),
    row = 0,
    slices = 1,
}

local function buildScenePose(t, setup)
    local transforms, instances, metas = {}, {}, {}
    local function add(mesh, material, detail, x, y, z, sx, sy, sz, tilt, roll, spin)
        transforms[#transforms + 1] = placement(x, y, z, sx, sy, sz, tilt, roll, spin)
        if setup then
            instances[#instances + 1] = mesh.as
            metas[#metas + 1] = string.char(detail, mesh.row, material, mesh.slices)
        end
    end

    -- 1. Hero + Companion deformed medusae (already in world space inside medusaPositions).
    add(medusaMesh, MAT_MEDUSA, DET_NONE, 0, 0, 0, 1, 1, 1)

    -- 2. Hadal volcanic caldera trench basin.
    add(trenchBasinMesh, MAT_BASALT, DET_TRENCH, 0, 0, 0, 1, 1, 1)

    -- 3. Six hydrothermal smoker chimneys + 18 glowing aragonite crystal clusters (flanking +Z cleanly).
    for k = 0, 5 do
        local a = k * (tau / 6.0)
        local vr = (k % 2 == 0) and 3.85 or 4.65
        local vx, vz = vr * cos(a), vr * sin(a)
        local vy = (k % 2 == 0) and -1.96 or -1.68
        local s = (k % 2 == 0) and 0.94 or 1.08
        add(chimneyMesh, MAT_CHIMNEY, DET_CHIMNEY, vx, vy, vz, s, s * 1.05, s, 0, 0, -a)

        for c = 0, 2 do
            local ca = a + (c - 1) * 0.55
            local cr = 0.88 + 0.16 * (c % 2)
            local cx, cz = vx + cr * cos(ca), vz + cr * sin(ca)
            local tilt = 0.24 + 0.10 * c
            local roll = (c - 1) * 0.24
            local cs = 0.82 + 0.28 * ((k + c) % 3)
            add(crystalSpireMesh, MAT_CRYSTAL, DET_NONE, cx, vy - 0.04, cz, cs, cs * 1.18, cs, tilt, roll, ca)
        end
    end

    -- 4. Six towering columnar basalt sea-stacks framing the sanctuary outside camera orbit.
    for k = 0, 5 do
        local a = k * (tau / 6.0) + 0.16
        local bx, bz = 8.0 * cos(a), 8.0 * sin(a)
        local bs = 1.05 + 0.20 * (k % 2)
        add(basaltArchMesh, MAT_BASALT, DET_ARCH, bx, 0.0, bz, bs, bs * 1.05, bs, 0.05 * sin(a), -0.05 * cos(a), a)
    end

    -- 5. Twelve drifting pelagic refractive zoea spheres (mid-ground ring, delicate scale).
    for b = 0, 11 do
        local ba = b * (tau / 12.0) + t * (0.10 + 0.02 * (b % 3))
        local br = 2.0 + 1.4 * ((b * 7 % 11) / 10.0)
        local by = -0.35 + 2.05 * ((b * 5 % 9) / 8.0) + 0.15 * sin(t * 0.8 + b)
        local bs = 0.024 + 0.016 * ((b % 4) / 3.0)
        add(sphereBoxMesh, MAT_ORB, DET_NONE, br * cos(ba), by, br * sin(ba), bs, bs, bs)
    end

    return table.concat(transforms), instances, table.concat(metas)
end

local initTransforms, sceneChildren, sceneMetaBytes = buildScenePose(0.0, true)
local scene = metal.makeInstanceAccelerationStructure(sceneChildren, initTransforms)
local instanceMeta = metal.makeTexture(#sceneChildren, 1, sceneMetaBytes)

-- Warm up 24 plankton vortex steps + initial 3D volumetric radiance field at load time.
metal.compute(planktonSeedPipe, planktonCount, {[0] = planktonBuf, [1] = initSimBytes})
for step = 1, 24 do
    local warmupBytes = packSimUniforms(step / 30.0, 1 / 30.0, 960, 600)
    metal.compute(planktonStepPipe, planktonCount, {[0] = planktonBuf, [1] = warmupBytes})
end
metal.compute3D(volumePipe, 64, 64, 64, {[0] = initSimBytes}, {[0] = radianceVol3D, [1] = turbulence3D})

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

local function triggerBioluminescence()
    shockStart = simTime
    paused = false
    accumCount = 0
end

local function expose(width, height, dt)
    local budget = paused and 576000 or 460000
    local scale = math.min(1, maxWidth / width, maxHeight / height, math.sqrt(budget / (width * height)))
    local w = math.max(8, math.floor(width * scale))
    local h = math.max(8, math.floor(height * scale))

    local bw, bh = math.max(4, (w + 1) // 2), math.max(4, (h + 1) // 2)
    local b2w, b2h = math.max(2, (bw + 1) // 2), math.max(2, (bh + 1) // 2)
    local b3w, b3h = math.max(1, (b2w + 1) // 2), math.max(1, (b2h + 1) // 2)
    local awLocal, ahLocal = b2w, b3h

    local key = string.format("%.4f:%.4f:%.3f:%.3f:%.3f:%.3f:%.3f:%.3f:%d:%d",
        yaw, pitch, distance, focusY, biolum, iridescence, cadence, atmosphere, w, h)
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

    local simBytes, shockPower = packSimUniforms(simTime, dt, w, h)
    if not paused then
        metal.compute2D(deformPipe, 128, 96, {[0] = medusaPositions, [1] = simBytes}, {[0] = medusaAttrTex})
        metal.refitTriangles(medusaMesh.as)
        metal.refitInstances(scene, (buildScenePose(simTime, false)))
        metal.compute(planktonStepPipe, planktonCount, {[0] = planktonBuf, [1] = simBytes})
        metal.compute3D(volumePipe, 64, 64, 64, {[0] = simBytes}, {[0] = radianceVol3D, [1] = turbulence3D})
    end

    local eyeX, eyeY, eyeZ, rx, ry, rz, ux, uy, uz, fx, fy, fz, lensScale = cameraBasis(w, h)
    local hx, hy, hz = heroPosition(simTime)
    local viewBytes = string.pack("<ffffffffffffffffffffffffffff",
        eyeX, eyeY, eyeZ, simTime,
        rx, ry, rz, biolum,
        ux, uy, uz, iridescence,
        fx, fy, fz, atmosphere,
        w, h, lensScale, accumCount,
        jx, jy, shockPower, cadence,
        hx, hy, hz, 0.0
    )

    -- Note: slot [1] (intersection_function_table) is auto-bound by LuaMetal and must be omitted from the Lua table.
    metal.compute2D(raytracePipe, w, h, {[0] = scene, [2] = viewBytes}, {
        [0] = profiles, [1] = instanceMeta, [2] = medusaAttrTex, [3] = radianceVol3D, [4] = hdrRaw,
    })

    metal.renderInto(planktonRenderPipe, planktonLayer, function(e)
        e:setViewport(0, 0, w, h)
        e:setScissorRect(0, 0, w, h)
        e:setVertexBuffer(0, planktonBuf)
        e:setVertexBytes(1, simBytes)
        e:setFragmentTexture(0, hdrRaw)
        e:drawPrimitives("triangle", 0, 6, planktonCount)
    end, "clear")

    local bloomSrc = hdrRaw
    local addPlanktonInBloom = 1.0
    local addPlanktonInDisplay = 1.0

    if paused then
        metal.compute2D(accumPipe, w, h, {[0] = string.pack("<ffff", accumCount, 0, 0, 0)}, {
            [0] = hdrRaw, [1] = planktonLayer, [2] = hdrHistory, [3] = hdrScratch,
        })
        hdrHistory, hdrScratch = hdrScratch, hdrHistory
        bloomSrc = hdrHistory
        addPlanktonInBloom = 0.0
        addPlanktonInDisplay = 0.0
    end

    metal.compute2D(bloomDown1Pipe, bw, bh, {
        [0] = string.pack("<ffff", w, h, bw, bh),
        [1] = string.pack("<ffff", addPlanktonInBloom, 0, 0, 0),
    }, {
        [0] = bloomSrc, [1] = planktonLayer, [2] = bloom1,
    })
    metal.compute2D(bloomDownPipe, b2w, b2h, {[0] = string.pack("<ffff", bw, bh, b2w, b2h)}, {[0] = bloom1, [1] = bloom2})
    metal.compute2D(bloomDownPipe, b3w, b3h, {[0] = string.pack("<ffff", b2w, b2h, b3w, b3h)}, {[0] = bloom2, [1] = bloom3})
    metal.compute2D(anamorphicPipe, awLocal, ahLocal, {[0] = string.pack("<ffff", b2w, b2h, awLocal, ahLocal)}, {
        [0] = bloom2, [1] = anamorphic,
    })
    metal.compute2D(bloomUpPipe, b2w, b2h, {[0] = string.pack("<ffff", b3w, b3h, b2w, b2h)}, {
        [0] = bloom2, [1] = bloom3, [2] = bloomUp2,
    })
    metal.compute2D(bloomUpPipe, bw, bh, {[0] = string.pack("<ffff", b2w, b2h, bw, bh)}, {
        [0] = bloom1, [1] = bloomUp2, [2] = bloomUp1,
    })

    local dispRegions = string.pack("<ffff", w, h, bw, bh)
    local dispFlags = string.pack("<ffff", awLocal, ahLocal, addPlanktonInDisplay, 0.0)

    return function(encoder)
        encoder:setFragmentTexture(0, bloomSrc)
        encoder:setFragmentTexture(1, planktonLayer)
        encoder:setFragmentTexture(2, bloomUp1)
        encoder:setFragmentTexture(3, anamorphic)
        encoder:setFragmentBytes(0, dispRegions)
        encoder:setFragmentBytes(1, dispFlags)
        encoder:drawPrimitives("triangle", 0, 3)
    end
end

local function animate(frame)
    local dt = lastElapsed and clamp(frame.elapsed - lastElapsed, 0.0, 0.08) or (1 / 30)
    lastElapsed = frame.elapsed

    local input = frame.input
    if input and input.captured then
        if input.keys.pressed.space then paused = not paused end
        if input.keys.pressed.b then triggerBioluminescence() end
        distance = clamp(distance * math.exp(-0.028 * input.scrollY), 2.3, 12.0)

        if (input.buttons.pressed.left and input.shift) or input.buttons.pressed.right then
            triggerBioluminescence()
            dragX = nil
        elseif input.buttons.down.left then
            if dragX and not input.buttons.pressed.left and dragW == frame.width and dragH == frame.height then
                yaw = yaw - (input.x - dragX) * 2.8 / frame.height
                pitch = clamp(pitch + (input.y - dragY) * 2.1 / frame.height, -0.55, 1.10)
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
    end

    metal.present(displayPipe, expose(frame.width, frame.height, dt))
end

function render()
    return ui.vstack{spacing = 10,
        ui.canvas{id = "abyssal-bloom", height = 470, interactive = true, on_frame = animate},
        ui.hstack{spacing = 8,
            ui.button{"Abyssal Sanctuary", id = "sanctuary", on_tap = function() setCamera(0.08, 0.10, 5.65, 0.35) end},
            ui.button{"Crown Bell Macro", id = "crown", on_tap = function() setCamera(-0.32, 0.24, 3.10, 1.04) end},
            ui.button{"Hydrothermal Spires", id = "vents", on_tap = function() setCamera(0.36, 0.12, 2.85, -1.30) end},
            ui.button{"Subumbrella Canopy", id = "canopy", on_tap = function() setCamera(-0.14, -0.34, 4.05, 0.12) end},
            ui.spacer{},
            ui.button{"Trigger Bioluminescence", id = "pulse", symbol = "sparkles", style = "prominent", on_tap = triggerBioluminescence},
        },
        ui.grid{columns = 4, spacing = 12,
            ui.slider{"Bioluminescence", id = "biolum", min = 0.15, max = 1.40, step = 0.05, value = biolum,
                on_change = function(v) biolum = v; accumCount = 0 end},
            ui.slider{"Thin-Film Iridescence", id = "iridescence", min = 0.0, max = 1.40, step = 0.05, value = iridescence,
                on_change = function(v) iridescence = v; accumCount = 0 end},
            ui.slider{"Pulse Cadence", id = "cadence", min = 0.25, max = 1.40, step = 0.05, value = cadence,
                on_change = function(v) cadence = v; accumCount = 0 end},
            ui.slider{"Vent & Shafts", id = "atmosphere", min = 0.15, max = 1.35, step = 0.05, value = atmosphere,
                on_change = function(v) atmosphere = v; accumCount = 0 end},
        },
        ui.text{"Drag to orbit · Shift-click or B for bioluminescent pulse · Scroll to zoom · Space to supersample · Esc to release"}
    }
end
