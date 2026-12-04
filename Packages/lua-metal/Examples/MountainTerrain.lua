if not metal.supportsMeshShaders() then
    function render() return ui.text{"This terrain requires a GPU with Metal mesh shader support."} end
    return
end

local source = [=[
#include <metal_stdlib>
using namespace metal;

struct Frame {
    float4 camera; // xyz position, w distance at which a patch gains interior rings
    float4 right, up, forward, projection; // projection contains horizontal and vertical focal scales
    int4 grid; // first tile x and z, tiles across
};
struct Surface { float4 position [[position]]; float3 world; float detail; };

float valley(float z) { return 5.0*sin(0.055*z) + 2.0*sin(0.13*z); }
float heightAt(float2 p) {
    float wall = smoothstep(2.0, 27.0, abs(p.x-valley(p.y)));
    float ridge = 0.5 + 0.5*cos(0.19*p.x + 0.10*p.y + 1.8*sin(0.09*p.y));
    float ledges = sin(0.42*p.x-0.24*p.y) + 0.46*cos(0.56*p.y+0.29*p.x);
    return 0.6 + 0.5*cos(0.16*p.y) + wall*(7.5 + 10.0*ridge + 1.5*ledges);
}
float4 project(float3 p, constant Frame& f) {
    float3 d = p-f.camera.xyz;
    float z = dot(d,f.forward.xyz);
    return float4(dot(d,f.right.xyz)*f.projection.x, dot(d,f.up.xyz)*f.projection.y,
                  (z-0.3)*(100.0/99.7), z);
}
// Every patch uses the same sixteen boundary samples, including across detail transitions.
float2 perimeter(uint i) {
    uint side = i/4;
    float t = float(i%4)*0.25;
    if (side == 0) return float2(t,0);
    if (side == 1) return float2(1,t);
    if (side == 2) return float2(1-t,1);
    return float2(0,1-t);
}
bool outside(float2 origin, constant Frame& f) {
    // All possible terrain heights lie in [-2, 24]. Reject only when every corner is beyond one plane.
    uint common = 63;
    for (uint i=0; i<8; ++i) {
        float4 p = project(float3(origin.x + (i&1)*8, (i&2) ? 24 : -2, origin.y + ((i>>2)&1)*8), f);
        uint planes = uint(p.x < -p.w) | uint(p.x > p.w)<<1 | uint(p.y < -p.w)<<2 |
                      uint(p.y > p.w)<<3 | uint(p.z < 0)<<4 | uint(p.z > p.w)<<5;
        common &= planes;
    }
    return common != 0;
}
using Patch = mesh<Surface,void,65,112,topology::triangle>;
[[mesh]] void terrain(Patch output, uint group [[threadgroup_position_in_grid]],
                      uint lane [[thread_index_in_threadgroup]], uint3 width [[threads_per_threadgroup]],
                      constant Frame& f [[buffer(0)]]) {
    int2 tile = f.grid.xy + int2(group%uint(f.grid.z),group/uint(f.grid.z));
    float2 origin = float2(tile)*8;
    if (outside(origin,f)) {
        if (lane==0) output.set_primitive_count(0);
        return;
    }
    bool fine = distance(origin+4, f.camera.xz) < f.camera.w;
    uint rings = fine ? 4 : 1;
    uint triangles = 16 + (rings-1)*32;
    if (lane==0) output.set_primitive_count(triangles);
    for (uint i=lane; i<=rings*16; i+=width.x) {
        float2 local = float2(0.5);
        if (i) {
            uint ring = (i-1)/16 + 1;
            local += (perimeter((i-1)%16)-0.5)*(float(ring)/float(rings));
        }
        float2 xz = origin + local*8;
        float3 world = float3(xz.x, heightAt(xz), xz.y);
        output.set_vertex(i, Surface{project(world,f),world,float(fine)});
    }
    for (uint i=lane; i<triangles; i+=width.x) {
        uint3 idx;
        if (i<16) idx = uint3(0,1+i,1+(i+1)%16);
        else {
            uint cell=(i-16)/2, inner=1+(cell/16)*16, a=inner+cell%16, b=inner+(cell+1)%16;
            idx = (i&1) ? uint3(a,b+16,b) : uint3(a,a+16,b+16);
        }
        output.set_index(i*3,idx.x);
        output.set_index(i*3+1,idx.y);
        output.set_index(i*3+2,idx.z);
    }
}
float3 haze() { return float3(0.72,0.77,0.83); }
fragment float4 rock(Surface s [[stage_in]], constant float4& camera [[buffer(0)]]) {
    float3 n = normalize(cross(dfdx(s.world),dfdy(s.world)));
    if (n.y<0) n = -n;
    float sun = saturate(dot(n,normalize(float3(-0.67,0.52,0.4))));
    float grain = sin(s.world.x*2.7 + 1.8*sin(1.7*s.world.z))*cos(s.world.z*2.1);
    float snow = smoothstep(13.5,15.2,s.world.y + 3*n.y + 0.46*grain);
    float3 base = mix(float3(0.20,0.31,0.27),float3(0.54,0.36,0.29),smoothstep(2.5,9.0,s.world.y));
    base *= 0.94 + 0.06*grain;
    base = mix(base,float3(0.94,0.95,0.96),snow);
    float3 lit = base*(float3(0.52,0.60,0.73) + float3(1.03,0.87,0.65)*sun);
    return float4(mix(lit,haze(),1-exp(-0.009*distance(s.world,camera.xyz))),1);
}
]=]

local mesh = metal.makeMeshPipelineState(source, "terrain", "rock", {depth="less"})
local skySource = [=[
#include <metal_stdlib>
using namespace metal;
struct Sky { float4 p [[position]]; float2 uv; };
vertex Sky skyVertex(uint i [[vertex_id]]) {
    constexpr float2 corners[] = {{-1,-1},{3,-1},{-1,3}};
    return {float4(corners[i],0.99999,1), corners[i]};
}
fragment float4 sky(Sky s [[stage_in]]) {
    return float4(mix(float3(0.72,0.77,0.83),float3(0.30,0.52,0.74),smoothstep(-0.16,1.15,s.uv.y)),1);
}
]=]
local sky = metal.makeRenderPipelineState(skySource,"skyVertex","sky",{depth="less"})

local function fly(frame)
    local z = frame.elapsed*2
    local x = 5*math.sin(0.055*z) + 2*math.sin(0.13*z)
    local camera = string.pack("<ffff",x,12.5+1.5*math.sin(z*0.055),z,26)
    local pitch = -0.21
    local c, s = math.cos(pitch), math.sin(pitch)
    local uniforms = camera .. string.pack("<ffffffffffffffff",
        1,0,0,0, 0,c,-s,0, 0,s,c,0, 1.55*frame.height/frame.width,1.55,0,0)
        .. string.pack("<i4i4i4i4", math.floor(x/8)-6,math.floor(z/8)-1,13,0)
    metal.present(sky,function(e)
        e:drawPrimitives("triangle",0,3)
        e:setRenderPipelineState(mesh)
        e:setMeshBytes(0,uniforms)
        e:setFragmentBytes(0,camera)
        e:drawMeshThreadgroups(13*12,32)
    end)
end

function render()
    return ui.canvas{id="mountains",height=320,on_frame=fly}
end
