# lua-metal

A native Lua 5.4 module for offscreen rendering on macOS 15 and later. It uses the system Metal device. Pipelines, buffers, textures, and render encoders are Lua userdata.

For a standard Lua 5.4 interpreter, run `make` in this directory, then run `local metal = require("metal")` from that directory. Swift and Objective-C hosts can link the SwiftPM product `LuaMetal` and register `luaopen_metal` with their own Lua 5.4 state. The private headers match stock Lua 5.4.8 with its default number types. The host supplies the interpreter. Applets already have a global `metal` module.

```lua
local shader = [=[
#include <metal_stdlib>
using namespace metal;
vertex float4 position(uint i [[vertex_id]]) {
    constexpr float2 corners[] = {float2(-1,-1), float2(3,-1), float2(-1,3)};
    return float4(corners[i], 0, 1);
}
fragment float4 color(constant float4& tint [[buffer(0)]]) { return tint; }
]=]
local pipeline = metal.makeRenderPipelineState(shader, "position", "color")
local tint = metal.makeBuffer(string.pack("ffff", 1, 0, 0, 1))
local texture = metal.render(pipeline, 64, 64, function(encoder)
    encoder:setFragmentBuffer(0, tint)
    encoder:drawPrimitives("triangle", 0, 3)
end)

-- In swift-lua-applet
function render()
    return ui.canvas{ texture = texture, height = 120 }
end
```

`metal.render(pipeline, width, height, encode)` clears a new BGRA8Unorm texture, calls the Lua function with a live Metal render command encoder, then submits the command buffer and waits for completion. An encoding error discards the pass. The encoder expires when the callback returns. The resulting texture can be displayed by an applet or retrieved by an embedding host using `lm_texture`. Lua can call `texture:readPixels()` for a tightly packed BGRA byte string in Metal row order. Reuse textures and pipelines across UI redraws.

| Encoder method | Arguments |
|---|---|
| `setVertexBytes`, `setFragmentBytes` | Zero-based slot and a packed binary string of 1–4096 bytes |
| `setVertexBuffer`, `setFragmentBuffer` | Slot, buffer created by `metal.makeBuffer(bytes)`, optional 256-byte-aligned byte offset |
| `drawPrimitives` | Primitive name, zero-based vertex start, vertex count |

Primitives are `point`, `line`, `lineStrip`, `triangle`, and `triangleStrip`. Each stage supports slots 0–7 for fixed-size, read-only shader inputs up to 4096 bytes each. A draw checks the bound data against Metal pipeline reflection.

Each state allows 32 live pipelines and separate 32 MiB budgets for buffers and render targets. One buffer accepts up to 4 MiB. Each target is at most 2048 × 2048. A pass allows 4096 encoder commands, 256 draws, 262144 total vertices, and 1 MiB of inline uploads. Source is limited to 65536 bytes. This version covers color rendering. Compute, depth attachments, indexed drawing, and shader texture sampling are outside this initial API.
