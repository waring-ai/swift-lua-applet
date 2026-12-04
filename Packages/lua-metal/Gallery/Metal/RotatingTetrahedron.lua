local shader = [=[
#include <metal_stdlib>
using namespace metal;
struct Vertex { float4 position [[position]]; float4 color; };

vertex Vertex canvas_vertex(uint i [[vertex_id]], constant float4& frame [[buffer(0)]]) {
    constexpr float3 points[] = {float3(0,1,0), float3(-1,-0.6,0.6),
                                 float3(1,-0.6,0.6), float3(0,-0.6,-1)};
    constexpr uint indices[] = {0,1,2, 0,2,3, 0,3,1, 1,3,2};
    constexpr float4 colors[] = {float4(1,0.4,0.2,1), float4(0.1,0.7,1,1),
                                 float4(0.2,0.9,0.5,1), float4(1,0.8,0.3,1)};
    float3 p = points[indices[i]];
    float angle = frame.z + frame.w;
    float x = cos(angle)*p.x + sin(angle)*p.z;
    float distance = 3 + sin(angle)*p.x - cos(angle)*p.z;
    return {float4(2*x*frame.y/frame.x, 2*p.y, distance-1, distance), colors[i/3]};
}

fragment float4 canvas_fragment(Vertex v [[stage_in]]) { return v.color; }
]=]
function render()
  return ui.canvas{ shader = shader, vertices = 12, animated = true, height = 300 }
end
