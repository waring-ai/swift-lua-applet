-- Event Horizon: Kerr black hole geodesic ray-tracer with live GPU polar MHD
-- accretion simulation, GPU-simulated orbital plasma knots lensed in 3D,
-- relativistic polar synchrotron jets, and multi-pass AgX HDR bloom.

local fluidW, fluidH = 256, 128
local particleCount = 2048
local maxWidth, maxHeight = 1088, 680

local simSource = [=[
#include <metal_stdlib>
using namespace metal;

constant float TAU = 6.28318530718;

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

struct SimParams {
    float4 timeSpinAccretion; // x: dt, y: elapsed, z: spin, w: accretionRate
    float4 burst;             // x: burstAge, y: burstAngle, z: burstPower, w: isco
};

float polarNoise(float theta, float u, float phase) {
    float2 ring = float2(cos(theta), sin(theta));
    float a = noise2(ring * (3.0 + 4.0 * u) + float2(u * 10.0 - phase, phase * 0.4));
    float b = noise2(ring * (8.0 + 10.0 * u) + float2(u * 22.0 + phase * 0.7, -phase * 0.6));
    return 0.62 * a + 0.38 * b;
}

kernel void seedFluid(texture2d<float, access::write> dst [[texture(0)]],
                      uint2 p [[thread_position_in_grid]]) {
    float2 size = float2(dst.get_width(), dst.get_height());
    float2 uv = (float2(p) + 0.5) / size;
    float theta = uv.x * TAU;
    float u = uv.y;
    float n = polarNoise(theta, u, 0.0);
    float spiral1 = 0.5 + 0.5 * sin(theta * 2.0 - u * 22.0 + 2.4 * n);
    float spiral2 = 0.5 + 0.5 * sin(theta * 5.0 - u * 44.0 + 3.1 * n);
    float rings = 0.5 + 0.5 * sin(u * 48.0 + 2.5 * spiral1);
    float radialEnv = smoothstep(0.0, 0.10, u) * pow(1.0 - smoothstep(0.38, 0.96, u), 1.4);
    float density = radialEnv * pow(0.30 + 0.55 * spiral1 + 0.38 * rings * spiral2, 1.45);
    float temp = radialEnv * (0.28 + 0.72 * pow(1.0 - u, 1.4) + 0.35 * spiral2);
    float fil = saturate(0.35 + 0.65 * spiral2);
    float dust = saturate(0.2 + 0.8 * u * (1.0 - 0.5 * spiral1));
    dst.write(float4(density, temp, fil, dust), p);
}

kernel void stepFluid(texture2d<float, access::sample> src [[texture(0)]],
                      texture2d<float, access::write> dst [[texture(1)]],
                      constant SimParams& sim [[buffer(0)]],
                      uint2 p [[thread_position_in_grid]]) {
    constexpr sampler polar(coord::normalized, filter::linear,
                            s_address::repeat, t_address::clamp_to_edge);
    float dt = sim.timeSpinAccretion.x;
    float elapsed = sim.timeSpinAccretion.y;
    float spin = sim.timeSpinAccretion.z;
    float accretion = sim.timeSpinAccretion.w;
    float rIsco = sim.burst.w;
    float rOuter = 8.8;

    float2 size = float2(dst.get_width(), dst.get_height());
    float2 uv = (float2(p) + 0.5) / size;
    float u = uv.y;
    float r = rIsco * pow(rOuter / rIsco, u);

    // Keplerian differential shear + inward radial viscous drift.
    float omega = 2.4 / (pow(max(r, 0.5), 1.5) + 0.3 * spin);
    float drift = (0.036 + 0.05 * accretion) / (0.35 + r * 0.45);
    float2 backUV = uv - float2((omega * dt) / TAU, -drift * dt);

    float4 c = src.sample(polar, backUV);
    float2 eps = 0.55 / size;
    float4 blur = 0.25 * (src.sample(polar, backUV + float2(eps.x, 0)) +
                          src.sample(polar, backUV - float2(eps.x, 0)) +
                          src.sample(polar, backUV + float2(0, eps.y)) +
                          src.sample(polar, backUV - float2(0, eps.y)));
    c = mix(c, blur, 0.045);

    float theta = uv.x * TAU;
    float mri = polarNoise(theta, u, elapsed * 0.48);
    float wave = 0.5 + 0.5 * sin(theta * 3.0 - u * 34.0 + elapsed * 1.25 + 3.4 * mri);
    float bands = 0.5 + 0.5 * sin(u * 52.0 - elapsed * 0.6 + 2.2 * mri);
    float radialEnv = smoothstep(0.0, 0.09, u) * pow(1.0 - smoothstep(0.40, 0.96, u), 1.4);

    float targetDensity = radialEnv * pow(0.26 + 0.58 * wave * (0.5 + 0.5 * bands), 1.4) * (0.55 + 0.72 * accretion);
    float targetTemp = radialEnv * (0.25 + 0.75 * pow(1.0 - u, 1.45) + 0.35 * wave) * (0.6 + 0.6 * accretion);
    c.r = mix(c.r, targetDensity, saturate(dt * 0.70));
    c.g = mix(c.g, targetTemp, saturate(dt * 0.65));
    c.b = mix(c.b, saturate(0.2 + 0.8 * mri * wave), saturate(dt * 0.85));
    c.a = mix(c.a, saturate(0.18 + 0.82 * u * (1.0 - 0.55 * wave)), saturate(dt * 0.5));

    if (sim.burst.z > 0.001) {
        float dTheta = atan2(sin(theta - sim.burst.y), cos(theta - sim.burst.y));
        float dU = (u - 0.50 + dTheta * 0.22) * 8.0;
        float packet = exp(-(dTheta * dTheta * 2.8 + dU * dU * 20.0)) * sim.burst.z;
        c.r = min(4.5, c.r + packet * 2.6 * dt * 12.0);
        c.g = min(5.0, c.g + packet * 3.4 * dt * 12.0);
        c.b = min(2.8, c.b + packet * 1.4 * dt * 12.0);
    }

    float innerFade = smoothstep(0.0, 0.05, u);
    c.rg *= mix(0.45, 1.0, innerFade);
    dst.write(clamp(c, 0.0, 5.0), p);
}

// Polar orbital plasma knots advected in curved potential and splatted into the live MHD texture.
struct PlasmaKnot {
    float4 state; // x: theta [0..TAU], y: u [0..1], z: radialVel, w: life [0..1]
    float4 props; // x: temp, y: size, z: burstFlag, w: unused
};

float hash11(uint n) {
    n = (n ^ 61u) ^ (n >> 16);
    n *= 9u;
    n ^= (n >> 4);
    n *= 0x27d4eb2du;
    n ^= (n >> 15);
    return float(n) * (1.0 / 4294967296.0);
}

PlasmaKnot spawnKnot(uint id, uint seed, bool isBurst, float burstAngle) {
    uint base = id * 17u + seed * 977u;
    float u0 = hash11(base + 1u);
    float u1 = hash11(base + 3u);
    float u2 = hash11(base + 7u);
    float u3 = hash11(base + 11u);
    PlasmaKnot k;
    if (isBurst) {
        float theta = fmod(burstAngle + (u0 - 0.5) * 0.42 + TAU, TAU);
        float u = clamp(0.52 + (u1 - 0.5) * 0.20, 0.06, 0.94);
        k.state = float4(theta, u, -0.08 - 0.09 * u2, 0.7 + 0.3 * u3);
        k.props = float4(1.4 + 0.9 * u3, 0.018 + 0.014 * u2, 1.0, 0.0);
    } else {
        float theta = u0 * TAU;
        float u = 0.06 + 0.86 * pow(u1, 0.85);
        k.state = float4(theta, u, -0.015 - 0.03 * u2, 0.15 + 0.85 * u3);
        k.props = float4(0.45 + 0.85 * (1.0 - u), 0.010 + 0.012 * u2, 0.0, 0.0);
    }
    return k;
}

kernel void seedKnots(device PlasmaKnot* knots [[buffer(0)]],
                      uint i [[thread_position_in_grid]]) {
    knots[i] = spawnKnot(i, 42u, false, 0.0);
}

kernel void stepKnots(device PlasmaKnot* knots [[buffer(0)]],
                      constant SimParams& sim [[buffer(1)]],
                      uint i [[thread_position_in_grid]]) {
    float dt = sim.timeSpinAccretion.x;
    float spin = sim.timeSpinAccretion.z;
    float accretion = sim.timeSpinAccretion.w;
    float rIsco = sim.burst.w;
    float rOuter = 8.8;

    PlasmaKnot k = knots[i];
    float theta = k.state.x;
    float u = k.state.y;
    float vr = k.state.z;
    float life = k.state.w;

    float r = rIsco * pow(rOuter / rIsco, saturate(u));
    float omega = 2.45 / (pow(max(r, 0.5), 1.5) + 0.3 * spin);
    theta = fmod(theta + omega * dt, TAU);

    // Inspiral accelerates sharply near the ISCO plunge.
    float plunge = 1.0 + 2.5 * exp(-u * 8.0);
    u += (vr * (0.6 + 0.8 * accretion) * plunge) * dt;
    life -= dt * (k.props.z > 0.5 ? 0.14 : 0.11);

    // If a tidal disruption burst just fired, draft ~20% of knots into the tidal stream!
    bool freshBurst = (sim.burst.z > 0.85) && ((i % 5u) == 0u) && (k.props.z < 0.5);
    if (freshBurst) {
        k = spawnKnot(i, uint(sim.timeSpinAccretion.y * 120.0) + i, true, sim.burst.y);
    } else if (u <= 0.01 || life <= 0.0) {
        k = spawnKnot(i, uint(sim.timeSpinAccretion.y * 120.0) + i, false, 0.0);
    } else {
        k.state = float4(theta, u, vr, life);
    }
    knots[i] = k;
}

struct KnotSplat {
    float4 position [[position]];
    float2 uv;
    float4 payload;
};

vertex KnotSplat splatVertex(device const PlasmaKnot* knots [[buffer(0)]],
                             uint vid [[vertex_id]], uint iid [[instance_id]]) {
    constexpr float2 quad[] = { {-1,-1}, {1,-1}, {1,1}, {-1,-1}, {1,1}, {-1,1} };
    float2 q = quad[vid];
    // Duplicate wrap across theta = 0 / TAU using even/odd or offset in instance stream?
    // Keep x wrapped cleanly in [0..1]; knots near seam still cover cleanly with generous radius.
    PlasmaKnot k = knots[iid];
    float x = k.state.x / TAU;
    float y = k.state.y;
    float size = k.props.y;
    float2 p = float2(x, y) + q * float2(size * 1.4, size * 0.85);
    float2 clip = float2(p.x * 2.0 - 1.0, 1.0 - p.y * 2.0);
    float fade = sin(saturate(k.state.w) * 3.14159265);
    float boost = (k.props.z > 0.5 ? 1.55 : 0.42) * fade;
    return {float4(clip, 0.0, 1.0), q, float4(boost, k.props.x * boost, 0.0, fade)};
}

fragment float4 splatFragment(KnotSplat s [[stage_in]]) {
    float r2 = dot(s.uv, s.uv);
    if (r2 > 1.0) discard_fragment();
    float g = exp(-r2 * 3.4) * (1.0 - r2);
    return float4(s.payload.xy * g, 0.0, g * 0.55);
}
]=]

local traceAndDisplaySource = [=[
#include <metal_stdlib>
using namespace metal;

constant float TAU = 6.28318530718;

struct Camera {
    float4 eyeTime;    // xyz eye, w elapsed
    float4 right;      // xyz right, w spin
    float4 up;         // xyz up, w accretionRate
    float4 forward;    // xyz forward, w dopplerAmount
    float4 viewInfo;   // x width, y height, z lensScale, w sampleOrdinal
    float4 extra;      // x isco, y horizon, z jitterX, w jitterY
};

float hash21(float2 p) {
    float3 q = fract(p.xyx * float3(0.1031, 0.1030, 0.0973));
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

float hash31(float3 p) {
    p = fract(p * float3(0.1031, 0.1030, 0.0973));
    p += dot(p, p.yxz + 33.33);
    return fract((p.x + p.y) * p.z);
}

// Physically motivated Planckian blackbody color ramp with rich fiery midtones.
float3 blackbody(float temp) {
    float t = clamp(temp, 0.04, 5.0);
    if (t < 0.70) {
        return mix(float3(0.38, 0.015, 0.002), float3(1.0, 0.22, 0.015), t / 0.70);
    } else if (t < 1.50) {
        return mix(float3(1.0, 0.22, 0.015), float3(1.0, 0.62, 0.16), (t - 0.70) / 0.80);
    } else if (t < 2.65) {
        return mix(float3(1.0, 0.62, 0.16), float3(1.0, 0.92, 0.82), (t - 1.50) / 1.15);
    } else {
        return mix(float3(1.0, 0.92, 0.82), float3(0.62, 0.82, 1.0), (t - 2.65) / 2.35);
    }
}

// Crisp gravitationally lensed starfield and subtle cosmic dust nebula.
float3 deepSpace(float3 d) {
    float3 galNormal = normalize(float3(0.32, 0.84, -0.44));
    float lat = dot(d, galNormal);
    float band = exp(-lat * lat * 12.0);
    float coreBand = exp(-lat * lat * 55.0);
    float az = atan2(d.z, d.x);

    float cloud = 0.5 + 0.5 * sin(az * 3.0 + d.y * 5.5) * cos(az * 5.0 - d.x * 4.5);
    float rift = 0.62 + 0.38 * smoothstep(0.0, 0.12, abs(lat + 0.025 * sin(az * 4.0)));
    float3 sky = float3(0.003, 0.004, 0.009);
    sky += band * float3(0.018, 0.024, 0.052) * (0.45 + 0.55 * cloud) * rift;
    sky += coreBand * float3(0.042, 0.028, 0.024) * cloud * rift;

    for (int layer = 0; layer < 2; layer++) {
        float scale = layer == 0 ? 140.0 : 255.0;
        float3 p = d * scale;
        float3 cell = floor(p);
        float3 f = fract(p) - 0.5;
        float rnd = hash31(cell + float(layer) * 41.7);
        float threshold = layer == 0 ? 0.966 : 0.952;
        if (rnd > threshold) {
            float3 center = (float3(hash31(cell + 1.3), hash31(cell + 7.9), hash31(cell + 19.1)) - 0.5) * 0.50;
            float dist = length(f - center);
            float mag = pow((rnd - threshold) / (1.0 - threshold), 1.9);
            float core = exp(-dist * dist * (layer == 0 ? 105.0 : 140.0));
            float3 starTint = mix(float3(1.0, 0.78, 0.56), float3(0.70, 0.86, 1.0), hash31(cell + 53.2));
            sky += starTint * core * mag * (layer == 0 ? 3.8 : 1.8);
        }
    }
    return sky;
}

float4 sampleDiskField(texture2d<float, access::sample> fluid,
                       texture2d<float, access::sample> splats,
                       texture3d<float, access::sample> vol,
                       float3 p, float r, float rIsco, float rOuter, float elapsed) {
    constexpr sampler polar(coord::normalized, filter::linear, s_address::repeat, t_address::clamp_to_edge);
    constexpr sampler tile3(coord::normalized, filter::linear, address::repeat);

    float theta = atan2(p.z, p.x);
    if (theta < 0.0) theta += TAU;
    float u = saturate(log(max(r, rIsco) / rIsco) / log(rOuter / rIsco));

    float2 puv = float2(theta / TAU, u);
    float4 mhd = fluid.sample(polar, puv);
    float4 knots = splats.sample(polar, puv);

    float shear = elapsed * 0.30 / (0.35 + r * 0.45);
    float3 q = float3(p.x * cos(shear) - p.z * sin(shear), p.y * 1.6, p.x * sin(shear) + p.z * cos(shear));
    float4 t3 = vol.sample(tile3, q * 0.22 + float3(0.0, elapsed * 0.025, 0.0));
    float detail = vol.sample(tile3, q * 0.55 - float3(elapsed * 0.02, 0.0, 0.0)).a;

    float wisps = 0.35 + 0.75 * t3.r * detail;
    float density = mhd.r * wisps + knots.r * 0.85;
    float temp = mhd.g * (0.72 + 0.55 * t3.g) + knots.g * 0.90;
    return float4(density, temp, mhd.b, mhd.a);
}

float3 diskEmission(float3 p, float r, float3 rayDir,
                    texture2d<float, access::sample> fluid,
                    texture2d<float, access::sample> splats,
                    texture3d<float, access::sample> vol,
                    constant Camera& cam,
                    thread float& outAlpha) {
    float accretion = cam.up.w;
    float dopplerAmt = cam.forward.w;
    float rIsco = cam.extra.x;
    float rH = cam.extra.y;
    float rOuter = 8.8;

    float4 fld = sampleDiskField(fluid, splats, vol, p, r, rIsco, rOuter, cam.eyeTime.w);
    float density = fld.x;
    if (density < 0.002) { outAlpha = 0.0; return float3(0.0); }

    float2 xz = p.xz / max(length(p.xz), 1e-4);
    float3 phiHat = float3(xz.y, 0.0, -xz.x);
    float betaMag = min(0.75, 0.92 / sqrt(max(1.25, 2.0 * (r - 0.6 * rH))));
    float3 beta = phiHat * betaMag;

    float gamma = rsqrt(max(0.08, 1.0 - betaMag * betaMag));
    float doppler = 1.0 / (gamma * max(0.24, 1.0 - dot(beta, -rayDir)));
    float gravRedshift = sqrt(max(0.10, 1.0 - rH / max(r, rH * 1.02)));
    float shift = mix(1.0, doppler * gravRedshift, dopplerAmt);

    float radialHeat = pow(rIsco / max(r, rIsco), 0.82);
    float temp = (0.42 + 1.80 * radialHeat + 0.95 * fld.y) * shift;
    float3 color = blackbody(temp);

    float beam = pow(max(0.18, doppler), mix(0.0, 2.55, dopplerAmt));
    float innerEdge = smoothstep(rIsco * 0.92, rIsco * 1.10, r);
    float innerBoost = 1.0 + 1.65 * exp(-max(0.0, r - rIsco) * 1.8);
    float radiance = density * innerEdge * (0.72 + 1.40 * accretion) * beam * gravRedshift * innerBoost;

    outAlpha = saturate(density * innerEdge * (0.65 + 0.55 * fld.w));
    return color * radiance;
}

kernel void geodesicTrace(texture2d<float, access::sample> fluid [[texture(0)]],
                          texture2d<float, access::sample> splats [[texture(1)]],
                          texture3d<float, access::sample> vol [[texture(2)]],
                          texture2d<float, access::write> hdrOut [[texture(3)]],
                          constant Camera& cam [[buffer(0)]],
                          uint2 pixel [[thread_position_in_grid]]) {
    uint w = uint(cam.viewInfo.x);
    uint h = uint(cam.viewInfo.y);
    if (pixel.x >= w || pixel.y >= h) return;

    float2 uv = ((float2(pixel) + 0.5 + cam.extra.zw) / float2(w, h) * 2.0 - 1.0)
                * float2(float(w) / float(h), -1.0) * cam.viewInfo.z;

    float3 pos = cam.eyeTime.xyz;
    float3 dir0 = normalize(cam.forward.xyz + uv.x * cam.right.xyz + uv.y * cam.up.xyz);
    float3 vel = dir0;
    float spin = cam.right.w;
    float rIsco = cam.extra.x;
    float rH = cam.extra.y;
    float rOuter = 8.8;

    // Exact conserved null angular momentum vector h = x0 x v0 for Schwarzschild/Kerr geodesic.
    // Using conservative Kerr effective potential keeps every ray inside r_ph spiraling smoothly into rH.
    float3 L0 = cross(pos, vel);
    float L2 = dot(L0, L0);
    float progradeBias = clamp(L0.y / 2.6, -1.0, 1.0);
    float rEff = 1.0 + 0.16 * spin * progradeBias;

    constexpr sampler tile3(coord::normalized, filter::linear, address::repeat);

    float3 accumColor = float3(0.0);
    float transmittance = 1.0;
    bool captured = false;
    float dither = hash21(float2(pixel) + fract(cam.eyeTime.w * 7.13));

    for (int step = 0; step < 230; step++) {
        float r = length(pos);
        if (r < max(0.84, rH * 1.06)) {
            captured = true;
            break;
        }
        if (r > 30.0 && dot(pos, vel) > 0.0) {
            break;
        }

        // Spatial step scaled by speed |vel| so Velocity Verlet stays rock-solid near photon sphere.
        float vMag = length(vel);
        float spatialStep = clamp(0.028 * (r - 0.72 * rH) + 0.010, 0.012, 0.42);
        if (r < rOuter + 1.0 && abs(pos.y) < 0.65) {
            spatialStep = min(spatialStep, 0.044 + 0.009 * r);
        }
        if (step == 0) spatialStep *= (0.55 + 0.45 * dither);
        float dt = spatialStep / max(vMag, 0.5);

        float invR = 1.0 / max(r, 0.15);
        float invR5 = invR * invR * invR * invR * invR;
        float3 acc = (-1.5 * rEff * L2 * invR5) * pos;
        // Pure tangential Lense-Thirring twist outside the inner photon region avoids fighting radial capture.
        float dragWeight = smoothstep(1.35, 2.8, r);
        acc += (0.28 * spin * dragWeight * invR * invR * invR) * float3(vel.z, 0.0, -vel.x);

        float3 prevPos = pos;
        pos = pos + vel * dt + 0.5 * acc * (dt * dt);
        float rNext = length(pos);
        float invRN = 1.0 / max(rNext, 0.15);
        float invRN5 = invRN * invRN * invRN * invRN * invRN;
        float3 velHalf = vel + acc * dt;
        float dragWeightN = smoothstep(1.35, 2.8, rNext);
        float3 accNext = (-1.5 * rEff * L2 * invRN5) * pos
                       + (0.28 * spin * dragWeightN * invRN * invRN * invRN) * float3(velHalf.z, 0.0, -velHalf.x);
        vel = vel + 0.5 * (acc + accNext) * dt;

        float rMid = 0.5 * (r + rNext);
        float3 rayDir = normalize(vel);

        // 1. Exact equatorial crossing captures primary disk, secondary Einstein arch, and photon ring!
        if ((prevPos.y > 0.0 && pos.y <= 0.0) || (prevPos.y < 0.0 && pos.y >= 0.0)) {
            float tCross = abs(prevPos.y) / (abs(prevPos.y) + abs(pos.y) + 1e-6);
            float3 pCross = mix(prevPos, pos, tCross);
            float rCross = length(pCross.xz);
            if (rCross >= rIsco * 0.90 && rCross <= rOuter) {
                float sheetAlpha = 0.0;
                float3 sheetEmit = diskEmission(pCross, rCross, rayDir, fluid, splats, vol, cam, sheetAlpha);
                float wSheet = saturate(sheetAlpha * 0.85);
                accumColor += transmittance * sheetEmit * wSheet * 1.65;
                transmittance *= (1.0 - wSheet * 0.72);
            }
        }

        // 2. Crisp flared 3D volumetric plasma corona around the disk plane.
        if (rMid >= rIsco * 0.90 && rMid <= rOuter) {
            float halfH = 0.026 + 0.022 * pow(max(0.0, rMid - rIsco * 0.85), 0.68);
            if (abs(pos.y) < halfH) {
                float vert = exp(-pow(abs(pos.y) / (halfH * 0.40), 2.0));
                float vAlpha = 0.0;
                float3 vEmit = diskEmission(pos, rMid, rayDir, fluid, splats, vol, cam, vAlpha);
                float ds = spatialStep * vert;
                accumColor += transmittance * vEmit * ds * 1.35;
                transmittance *= exp(-vAlpha * ds * 0.85);
            }
        }

        // 3. Relativistic Blandford-Znajek hollow magnetic polar synchrotron sheath.
        if (spin > 0.30 && abs(pos.y) > 1.85 && abs(pos.y) < 10.5) {
            float rCyl = length(pos.xz);
            float jetRadius = 0.20 + 0.11 * pow(abs(pos.y), 0.80);
            if (rCyl < jetRadius) {
                float sheath = exp(-pow((rCyl - jetRadius * 0.36) / (jetRadius * 0.30), 2.0));
                float heightFade = smoothstep(1.85, 3.0, abs(pos.y)) * (1.0 - smoothstep(4.5, 10.5, abs(pos.y)));
                float3 jCoord = float3(pos.x * 0.55, pos.y * 0.30 - sign(pos.y) * cam.eyeTime.w * 0.75, pos.z * 0.55);
                float turb = vol.sample(tile3, jCoord).r;
                float jetStrength = smoothstep(0.30, 0.98, spin) * (0.35 + 0.65 * cam.up.w);
                float3 jetCol = mix(float3(0.20, 0.48, 1.0), float3(0.72, 0.46, 1.0), turb);
                accumColor += transmittance * jetCol * (sheath * heightFade * turb * jetStrength * spatialStep * 0.12);
            }
        }

        if (transmittance < 0.008) break;
        if (step == 229 && rNext < 2.6) captured = true;
    }

    if (!captured && transmittance > 0.008) {
        accumColor += transmittance * deepSpace(normalize(vel));
    }

    hdrOut.write(float4(accumColor, 1.0 - transmittance), pixel);
}

kernel void accumResolve(texture2d<float, access::read> current [[texture(0)]],
                         texture2d<float, access::read> prev [[texture(1)]],
                         texture2d<float, access::write> history [[texture(2)]],
                         constant float& ordinal [[buffer(0)]],
                         uint2 p [[thread_position_in_grid]]) {
    float4 c = current.read(p);
    if (ordinal > 1.5) {
        float4 h = prev.read(p);
        c = mix(h, c, 1.0 / ordinal);
    }
    history.write(c, p);
}

kernel void bloomDown1(texture2d<float, access::sample> src [[texture(0)]],
                       texture2d<float, access::write> dst [[texture(1)]],
                       constant float4& sizes [[buffer(0)]],
                       uint2 p [[thread_position_in_grid]]) {
    uint dw = uint(sizes.z), dh = uint(sizes.w);
    if (p.x >= dw || p.y >= dh) return;
    constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_edge);
    float2 pos = (float2(p) + 0.5) * sizes.xy / sizes.zw;
    float2 lo = float2(0.5), hi = sizes.xy - 0.5;

    float3 sum = src.sample(s, clamp(pos, lo, hi)).rgb * 4.0;
    sum += src.sample(s, clamp(pos + float2(-1.0, -1.0), lo, hi)).rgb * 2.0;
    sum += src.sample(s, clamp(pos + float2( 1.0, -1.0), lo, hi)).rgb * 2.0;
    sum += src.sample(s, clamp(pos + float2(-1.0,  1.0), lo, hi)).rgb * 2.0;
    sum += src.sample(s, clamp(pos + float2( 1.0,  1.0), lo, hi)).rgb * 2.0;
    sum += src.sample(s, clamp(pos + float2(-2.0,  0.0), lo, hi)).rgb;
    sum += src.sample(s, clamp(pos + float2( 2.0,  0.0), lo, hi)).rgb;
    sum += src.sample(s, clamp(pos + float2( 0.0, -2.0), lo, hi)).rgb;
    sum += src.sample(s, clamp(pos + float2( 0.0,  2.0), lo, hi)).rgb;
    float3 c = sum * (1.0 / 16.0);

    float lum = max(c.r, max(c.g, c.b));
    float threshold = 0.72, knee = 0.45;
    float soft = clamp(lum - threshold + knee, 0.0, 2.0 * knee);
    soft = (soft * soft) / (4.0 * knee + 1e-5);
    float contrib = max(soft, lum - threshold) / max(lum, 1e-5);
    dst.write(float4(c * max(0.0, contrib), 1.0), p);
}

kernel void bloomDown(texture2d<float, access::sample> src [[texture(0)]],
                      texture2d<float, access::write> dst [[texture(1)]],
                      constant float4& sizes [[buffer(0)]],
                      uint2 p [[thread_position_in_grid]]) {
    uint dw = uint(sizes.z), dh = uint(sizes.w);
    if (p.x >= dw || p.y >= dh) return;
    constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_edge);
    float2 pos = (float2(p) + 0.5) * sizes.xy / sizes.zw;
    float2 lo = float2(0.5), hi = sizes.xy - 0.5;
    float3 c = src.sample(s, clamp(pos, lo, hi)).rgb * 0.25
             + 0.125 * (src.sample(s, clamp(pos + float2(-1.0, 0.0), lo, hi)).rgb
                      + src.sample(s, clamp(pos + float2( 1.0, 0.0), lo, hi)).rgb
                      + src.sample(s, clamp(pos + float2( 0.0,-1.0), lo, hi)).rgb
                      + src.sample(s, clamp(pos + float2( 0.0, 1.0), lo, hi)).rgb)
             + 0.0625 * (src.sample(s, clamp(pos + float2(-1.0,-1.0), lo, hi)).rgb
                       + src.sample(s, clamp(pos + float2( 1.0,-1.0), lo, hi)).rgb
                       + src.sample(s, clamp(pos + float2(-1.0, 1.0), lo, hi)).rgb
                       + src.sample(s, clamp(pos + float2( 1.0, 1.0), lo, hi)).rgb);
    dst.write(float4(c, 1.0), p);
}

kernel void anamorphicStreak(texture2d<float, access::sample> src [[texture(0)]],
                             texture2d<float, access::write> dst [[texture(1)]],
                             constant float4& sizes [[buffer(0)]],
                             uint2 p [[thread_position_in_grid]]) {
    uint dw = uint(sizes.z), dh = uint(sizes.w);
    if (p.x >= dw || p.y >= dh) return;
    constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_edge);
    float2 pos = (float2(p) + 0.5) * sizes.xy / sizes.zw;
    float2 lo = float2(0.5), hi = sizes.xy - 0.5;
    float3 sum = float3(0.0);
    float wSum = 0.0;
    for (int k = -12; k <= 12; k++) {
        float w = exp(-0.045 * float(k * k));
        sum += src.sample(s, clamp(pos + float2(float(k) * 2.5, 0.0), lo, hi)).rgb * w;
        wSum += w;
    }
    dst.write(float4(sum / wSum, 1.0), p);
}

kernel void bloomUp(texture2d<float, access::sample> base [[texture(0)]],
                    texture2d<float, access::sample> coarse [[texture(1)]],
                    texture2d<float, access::write> dst [[texture(2)]],
                    constant float4& sizes [[buffer(0)]],
                    uint2 p [[thread_position_in_grid]]) {
    uint dw = uint(sizes.z), dh = uint(sizes.w);
    if (p.x >= dw || p.y >= dh) return;
    constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_edge);
    float2 basePos = float2(p) + 0.5;
    float2 pos = basePos * sizes.xy / sizes.zw;
    float2 lo = float2(0.5), hi = sizes.xy - 0.5;
    float3 up = (coarse.sample(s, clamp(pos, lo, hi)).rgb * 4.0
               + (coarse.sample(s, clamp(pos + float2(-1.0, 0.0), lo, hi)).rgb
                + coarse.sample(s, clamp(pos + float2( 1.0, 0.0), lo, hi)).rgb
                + coarse.sample(s, clamp(pos + float2( 0.0,-1.0), lo, hi)).rgb
                + coarse.sample(s, clamp(pos + float2( 0.0, 1.0), lo, hi)).rgb) * 2.0
               + (coarse.sample(s, clamp(pos + float2(-1.0,-1.0), lo, hi)).rgb
                + coarse.sample(s, clamp(pos + float2( 1.0,-1.0), lo, hi)).rgb
                + coarse.sample(s, clamp(pos + float2(-1.0, 1.0), lo, hi)).rgb
                + coarse.sample(s, clamp(pos + float2( 1.0, 1.0), lo, hi)).rgb))
              * (1.0 / 16.0);
    dst.write(float4(base.read(p).rgb + up * 0.85, 1.0), p);
}

struct Vertex { float4 position [[position]]; float2 uv; };
vertex Vertex fullscreen(uint i [[vertex_id]]) {
    constexpr float2 corners[] = {float2(-1, -1), float2(3, -1), float2(-1, 3)};
    float2 p = corners[i];
    return {float4(p, 0, 1), p * float2(0.5, -0.5) + 0.5};
}

float3 agxTonemap(float3 x) {
    const float3x3 m = float3x3(
        float3(0.842479, 0.042328, 0.042376),
        float3(0.078434, 0.878469, 0.078434),
        float3(0.079224, 0.079166, 0.879143)
    );
    x = max(x, 0.0);
    x = m * x;
    float3 a = x * (x + 0.0245786) - 0.000090537;
    float3 b = x * (0.983729 * x + 0.432951) + 0.238081;
    return saturate(a / b);
}

fragment float4 displayFrame(Vertex v [[stage_in]],
                           texture2d<float> hdr [[texture(0)]],
                           texture2d<float> bloom [[texture(1)]],
                           texture2d<float> anamorphic [[texture(2)]],
                           constant float4& regions [[buffer(0)]],
                           constant float4& streakSize [[buffer(1)]]) {
    constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_edge);
    float2 lo = float2(0.5);
    float2 hiH = regions.xy - 0.5;
    float2 hiB = regions.zw - 0.5;
    float2 hiA = streakSize.xy - 0.5;

    float2 fromCenter = v.uv - 0.5;
    float2 disp = fromCenter * dot(fromCenter, fromCenter) * 0.008;
    float3 scene = float3(
        hdr.sample(s, clamp((v.uv + disp) * regions.xy, lo, hiH)).r,
        hdr.sample(s, clamp(v.uv * regions.xy, lo, hiH)).g,
        hdr.sample(s, clamp((v.uv - disp) * regions.xy, lo, hiH)).b
    );

    float3 glow = bloom.sample(s, clamp(v.uv * regions.zw, lo, hiB)).rgb;
    float3 streak = anamorphic.sample(s, clamp(v.uv * streakSize.xy, lo, hiA)).rgb;
    float3 c = scene + glow * 0.44 + streak * float3(0.30, 0.38, 0.58) * 0.24;

    c *= 1.0 - 0.20 * dot(fromCenter, fromCenter);
    float3 mapped = agxTonemap(c * 1.18);
    // Subtle post-tonemap saturation punch keeps molten gold and sapphire vibrant.
    float lum = dot(mapped, float3(0.2126, 0.7152, 0.0722));
    mapped = saturate(mix(float3(lum), mapped, 1.16));
    return float4(pow(mapped, float3(1.0 / 2.2)), 1.0);
}
]=]

local turbulenceBake = metal.makeComputePipelineState(simSource, "bakeTurbulence")
local fluidSeed = metal.makeComputePipelineState(simSource, "seedFluid")
local fluidStep = metal.makeComputePipelineState(simSource, "stepFluid")
local knotSeed = metal.makeComputePipelineState(simSource, "seedKnots")
local knotStep = metal.makeComputePipelineState(simSource, "stepKnots")
local splatPipeline = metal.makeRenderPipelineState(simSource, "splatVertex", "splatFragment", {
    colorFormats = {"rgba16Float"}, blend = "alpha"
})

local geodesicTrace = metal.makeComputePipelineState(traceAndDisplaySource, "geodesicTrace")
local accumResolve = metal.makeComputePipelineState(traceAndDisplaySource, "accumResolve")
local bloomDown1 = metal.makeComputePipelineState(traceAndDisplaySource, "bloomDown1")
local bloomDown = metal.makeComputePipelineState(traceAndDisplaySource, "bloomDown")
local anamorphicPass = metal.makeComputePipelineState(traceAndDisplaySource, "anamorphicStreak")
local bloomUp = metal.makeComputePipelineState(traceAndDisplaySource, "bloomUp")
local displayPipeline = metal.makeRenderPipelineState(traceAndDisplaySource, "fullscreen", "displayFrame")

local function tex2D(w, h, format)
    return metal.makeTextureDescriptor{width = w, height = h, pixelFormat = format, shaderWrite = true}
end

local turbulence3D = metal.makeTextureDescriptor{
    type = "3d", width = 64, height = 64, depth = 64, pixelFormat = "bgra8Unorm", shaderWrite = true
}
local fluidA = tex2D(fluidW, fluidH, "rgba16Float")
local fluidB = tex2D(fluidW, fluidH, "rgba16Float")
local fluidSplats = metal.makeRenderTexture(fluidW, fluidH, "rgba16Float")

local hdrCurrent = tex2D(maxWidth, maxHeight, "rgba16Float")
local hdrHistory = tex2D(maxWidth, maxHeight, "rgba16Float")
local hdrScratch = tex2D(maxWidth, maxHeight, "rgba16Float")

local bw1, bh1 = (maxWidth + 1) // 2, (maxHeight + 1) // 2
local bw2, bh2 = (bw1 + 1) // 2, (bh1 + 1) // 2
local bw3, bh3 = (bw2 + 1) // 2, (bh2 + 1) // 2
local aw, ah = bw2, bh3

local bloom1 = tex2D(bw1, bh1, "rgba16Float")
local bloom2 = tex2D(bw2, bh2, "rgba16Float")
local bloom3 = tex2D(bw3, bh3, "rgba16Float")
local bloomUp2 = tex2D(bw2, bh2, "rgba16Float")
local bloomUp1 = tex2D(bw1, bh1, "rgba16Float")
local anamorphic = tex2D(aw, ah, "rgba16Float")

local knots = metal.makeComputeBuffer(string.rep("\0", particleCount * 32))

local function isco(spin)
    local a2 = spin * spin
    local c = (math.max(1e-5, 1.0 - a2)) ^ (1 / 3)
    local z1 = 1.0 + c * ((1.0 + spin) ^ (1 / 3) + math.max(1e-5, 1.0 - spin) ^ (1 / 3))
    local z2 = math.sqrt(3.0 * a2 + z1 * z1)
    return 0.5 * (3.0 + z2 - math.sqrt(math.max(0.0, (3.0 - z1) * (3.0 + z1 + 2.0 * z2))))
end

local function packSim(dt, elapsed, spin, accretion, burstAge, burstAngle, burstPower)
    return string.pack("<ffffffff", dt, elapsed, spin, accretion, burstAge, burstAngle, burstPower, isco(spin))
end

local spin = 0.88
local accretion = 0.65
local doppler = 1.00

local yaw, pitch, distance = 0.22, 0.13, 18.5
local paused = false
local simTime, lastElapsed = 0.0, nil
local burstStart, burstAngle = nil, 0.4
local fluidFrontIsA = true

-- Bake 3D volumetric turbulence, seed 2,048 plasma knots, and warm up 48 fluid shear steps.
metal.compute3D(turbulenceBake, 64, 64, 64, {}, {[0] = turbulence3D})
metal.compute2D(fluidSeed, fluidW, fluidH, {}, {[0] = fluidA})
metal.compute(knotSeed, particleCount, {[0] = knots})
for step = 1, 48 do
    local src = fluidFrontIsA and fluidA or fluidB
    local dst = fluidFrontIsA and fluidB or fluidA
    metal.compute2D(fluidStep, fluidW, fluidH, {[0] = packSim(1 / 30, step / 30, spin, accretion, 100, 0, 0)}, {[0] = src, [1] = dst})
    fluidFrontIsA = not fluidFrontIsA
end
metal.renderInto(splatPipeline, fluidSplats, function(e)
    e:setVertexBuffer(0, knots)
    e:drawPrimitives("triangle", 0, 6, particleCount)
end, "clear")

local accumCount = 0
local lastCameraKey = ""
local dragX, dragY, dragW, dragH

local function halton(index, base)
    local f, r, i = 1.0, 0.0, index
    while i > 0 do
        f = f / base
        r = r + f * (i % base)
        i = i // base
    end
    return r - 0.5
end

local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end

local function setCamera(newYaw, newPitch, newDist, newSpin)
    yaw, pitch, distance = newYaw, newPitch, newDist
    if newSpin ~= nil then spin = newSpin end
    dragX = nil
    accumCount = 0
end

local function triggerDisruption()
    burstStart = simTime
    burstAngle = (burstAngle + 2.15) % (2 * math.pi)
    paused = false
    accumCount = 0
end

local function expose(width, height)
    local budget = paused and 739840 or 600000
    local scale = math.min(1, maxWidth / width, maxHeight / height, math.sqrt(budget / (width * height)))
    local w = math.max(8, math.floor(width * scale))
    local h = math.max(8, math.floor(height * scale))

    local bw, bh = math.max(4, (w + 1) // 2), math.max(4, (h + 1) // 2)
    local b2w, b2h = math.max(2, (bw + 1) // 2), math.max(2, (bh + 1) // 2)
    local b3w, b3h = math.max(1, (b2w + 1) // 2), math.max(1, (b2h + 1) // 2)
    local awLocal, ahLocal = b2w, b3h

    local key = string.format("%.4f:%.4f:%.3f:%.3f:%.3f:%.3f:%d:%d", yaw, pitch, distance, spin, accretion, doppler, w, h)
    if not paused or key ~= lastCameraKey then
        accumCount = 1
        lastCameraKey = key
    else
        accumCount = math.min(192, accumCount + 1)
    end

    local jx, jy = 0.0, 0.0
    if paused and accumCount > 1 then
        jx = halton(accumCount, 2)
        jy = halton(accumCount, 3)
    end

    local rIsco = isco(spin)
    local rH = 0.5 * (1.0 + math.sqrt(math.max(0.0, 1.0 - spin * spin)))
    local cy, sy = math.cos(yaw), math.sin(yaw)
    local cp, sp = math.cos(pitch), math.sin(pitch)
    local eyeX, eyeY, eyeZ = distance * sy * cp, distance * sp, distance * cy * cp
    local fwdX, fwdY, fwdZ = -sy * cp, -sp, -cy * cp
    local rightX, rightY, rightZ = cy, 0.0, -sy
    local upX = rightY * fwdZ - rightZ * fwdY
    local upY = rightZ * fwdX - rightX * fwdZ
    local upZ = rightX * fwdY - rightY * fwdX

    local aspect = width / height
    local lensScale = 0.36 * math.max(1.0, 0.90 / aspect)

    local camBytes = string.pack("<ffffffffffffffffffffffff",
        eyeX, eyeY, eyeZ, simTime,
        rightX, rightY, rightZ, spin,
        upX, upY, upZ, accretion,
        fwdX, fwdY, fwdZ, doppler,
        w, h, lensScale, accumCount,
        rIsco, rH, jx, jy
    )

    local fluidTex = fluidFrontIsA and fluidA or fluidB
    metal.compute2D(geodesicTrace, w, h, {[0] = camBytes}, {[0] = fluidTex, [1] = fluidSplats, [2] = turbulence3D, [3] = hdrCurrent})

    local sourceForBloom = hdrCurrent
    if paused then
        metal.compute2D(accumResolve, w, h, {[0] = string.pack("<f", accumCount)},
            {[0] = hdrCurrent, [1] = hdrHistory, [2] = hdrScratch})
        hdrHistory, hdrScratch = hdrScratch, hdrHistory
        sourceForBloom = hdrHistory
    end

    metal.compute2D(bloomDown1, bw, bh, {[0] = string.pack("<ffff", w, h, bw, bh)}, {[0] = sourceForBloom, [1] = bloom1})
    metal.compute2D(bloomDown, b2w, b2h, {[0] = string.pack("<ffff", bw, bh, b2w, b2h)}, {[0] = bloom1, [1] = bloom2})
    metal.compute2D(bloomDown, b3w, b3h, {[0] = string.pack("<ffff", b2w, b2h, b3w, b3h)}, {[0] = bloom2, [1] = bloom3})
    metal.compute2D(anamorphicPass, awLocal, ahLocal, {[0] = string.pack("<ffff", b2w, b2h, awLocal, ahLocal)},
        {[0] = bloom2, [1] = anamorphic})
    metal.compute2D(bloomUp, b2w, b2h, {[0] = string.pack("<ffff", b3w, b3h, b2w, b2h)},
        {[0] = bloom2, [1] = bloom3, [2] = bloomUp2})
    metal.compute2D(bloomUp, bw, bh, {[0] = string.pack("<ffff", b2w, b2h, bw, bh)},
        {[0] = bloom1, [1] = bloomUp2, [2] = bloomUp1})

    local dispRegions = string.pack("<ffff", w, h, bw, bh)
    local streakRegions = string.pack("<ffff", awLocal, ahLocal, 0, 0)

    return function(encoder)
        encoder:setFragmentTexture(0, sourceForBloom)
        encoder:setFragmentTexture(1, bloomUp1)
        encoder:setFragmentTexture(2, anamorphic)
        encoder:setFragmentBytes(0, dispRegions)
        encoder:setFragmentBytes(1, streakRegions)
        encoder:drawPrimitives("triangle", 0, 3)
    end
end

local function animate(frame)
    local dt = lastElapsed and clamp(frame.elapsed - lastElapsed, 0.0, 0.08) or (1 / 30)
    lastElapsed = frame.elapsed

    local input = frame.input
    if input and input.captured then
        if input.keys.pressed.space then paused = not paused end
        if input.keys.pressed.t then triggerDisruption() end
        distance = clamp(distance * math.exp(-0.028 * input.scrollY), 5.0, 28.0)
        if input.buttons.down.left then
            if dragX and not input.buttons.pressed.left and dragW == frame.width and dragH == frame.height then
                yaw = yaw - (input.x - dragX) * 3.0 / frame.height
                pitch = clamp(pitch + (input.y - dragY) * 2.4 / frame.height, -1.35, 1.35)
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
        local age = burstStart and (simTime - burstStart) or 100.0
        local power = age < 3.5 and math.exp(-age * 1.4) or 0.0
        local simBytes = packSim(dt, simTime, spin, accretion, age, burstAngle, power)

        local src = fluidFrontIsA and fluidA or fluidB
        local dst = fluidFrontIsA and fluidB or fluidA
        metal.compute2D(fluidStep, fluidW, fluidH, {[0] = simBytes}, {[0] = src, [1] = dst})
        fluidFrontIsA = not fluidFrontIsA

        metal.compute(knotStep, particleCount, {[0] = knots, [1] = simBytes})
        metal.renderInto(splatPipeline, fluidSplats, function(e)
            e:setVertexBuffer(0, knots)
            e:drawPrimitives("triangle", 0, 6, particleCount)
        end, "clear")
    end

    metal.present(displayPipeline, expose(frame.width, frame.height))
end

function render()
    return ui.vstack{spacing = 10,
        ui.canvas{id = "event-horizon", height = 460, interactive = true, on_frame = animate},
        ui.hstack{spacing = 8,
            ui.button{"Edge-On Ring", id = "edge", on_tap = function() setCamera(0.22, 0.13, 18.5, 0.88) end},
            ui.button{"Inclined Disk", id = "inclined", on_tap = function() setCamera(0.26, 0.36, 17.2, 0.88) end},
            ui.button{"Polar Funnel", id = "polar", on_tap = function() setCamera(0.10, 1.24, 18.0, 0.96) end},
            ui.button{"Photon Grazing", id = "grazing", on_tap = function() setCamera(-0.35, 0.07, 8.8, 0.96) end},
            ui.spacer{},
            ui.button{"Trigger Tidal Disruption", id = "disrupt", symbol = "sparkles", style = "prominent", on_tap = triggerDisruption},
        },
        ui.grid{columns = 3, spacing = 12,
            ui.slider{"Kerr Spin (a/M)", id = "spin", min = 0.0, max = 0.98, step = 0.01, value = spin,
                on_change = function(v) spin = v; accumCount = 0 end},
            ui.slider{"Accretion Rate", id = "accretion", min = 0.15, max = 1.40, step = 0.05, value = accretion,
                on_change = function(v) accretion = v; accumCount = 0 end},
            ui.slider{"Doppler Beaming", id = "doppler", min = 0.0, max = 1.0, step = 0.05, value = doppler,
                on_change = function(v) doppler = v; accumCount = 0 end},
        },
        ui.text{"Drag to orbit · Scroll to zoom · Space to pause & supersample · T for tidal disruption · Esc to release"}
    }
end
