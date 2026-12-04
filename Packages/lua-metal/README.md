# lua-metal

A native Lua 5.4 module for offscreen and host-driven live rendering on macOS 15 and later. It uses the system Metal device. Pipelines, buffers, textures, samplers, acceleration structures, and render encoders are Lua userdata.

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

Outside a live frame, `metal.render(pipeline, width, height, encode)` clears a new texture in the pipeline’s declared color format (BGRA8Unorm by default), calls the Lua function with a live Metal render command encoder, then submits the command buffer and waits for completion. An encoding error discards the pass. The encoder expires when the callback returns. The resulting texture can be displayed by an applet or retrieved by an embedding host using `lm_texture`. On this BGRA target, `texture:readPixels()` returns tightly packed BGRA bytes in Metal row order. Reuse textures and pipelines across UI redraws.

## Viewport and scissor

Use `encoder:setViewport(x, y, width, height)` to map scene coordinates into a rectangle on the target. It accepts fractional pixel values and positive dimensions. The depth range is 0 to 1. Use `encoder:setScissorRect(x, y, width, height)` to clip subsequent draws to a rectangle of whole pixels. A scissor with zero width or height clips the entire draw.

Both rectangles use top-left target coordinates and must fit inside the current attachment. Each pass starts with both covering the full target. You can change either between draws, including across pipeline switches. For example, on a 320 × 180 texture, this draws a minimap and preserves its border and the surrounding scene:

```lua
metal.renderInto(mapPipeline, sceneTexture, function(e)
    e:setViewport(208, 8, 104, 72)
    e:setScissorRect(210, 10, 100, 68)
    drawMap(e)
end, "load")
```

## Textures and two-pass rendering

[TwoPass.lua](Examples/TwoPass.lua) is a complete applet. It uploads a four-pixel sprite, blends it over blue, then samples the composite with linear filtering and animates its red and green channels directly on a MetalKit drawable.

| Lua API | Behavior |
|---|---|
| `metal.makeTexture(width, height, bgraBytes)` | Upload exactly four bytes per pixel in B, G, R, A order, with the top row first and no row padding. Both uploaded and rendered textures can be sampled or reused as destinations. |
| `texture:writeRegion(x, y, width, height, bytes)` | Replace a rectangle in an uploaded or rendered texture. Coordinates start at (0, 0) in the top left. Supply positive dimensions and tightly packed rows in the texture’s native format. Invalid arguments raise a Lua error and preserve the texture. |
| `metal.makeSamplerState(filter, address)` | Use `"nearest"` (default) or `"linear"` filtering. Both axes use `"clampToEdge"` (default), `"repeat"`, or `"mirrorRepeat"`. Coordinates are normalized. |
| `metal.makeRenderPipelineState(source, vertex, fragment, blend)` | The default `"replace"` overwrites destination pixels. Choose `"alpha"` for straight-alpha shader output or `"premultipliedAlpha"` for premultiplied output. Both composite source over destination. |
| `metal.renderInto(pipeline, target, encode, loadAction)` | Draw into an existing texture and return the same userdata. The default `"load"` preserves existing pixels for blending. Use `"clear"` to start over. An error in the callback discards its unsubmitted draws. |

Use separate input and output textures within a pass. A later pass may sample a completed destination. Outside a live frame, each render call waits for completion. Intermediate textures stay on the GPU.

For example, `atlas:writeRegion(8, 4, 2, 1, string.char(0, 0, 255, 255, 255, 0, 0, 255))` paints a red pixel and a blue pixel side by side. Call it between render passes. Outside a live frame the copy completes before the call returns. Inside a live frame, earlier draws see the original pixels and later draws see the update. Discarding the frame also discards its uploads. Upload staging counts toward the buffer budget, with rows aligned to 256 bytes and the allocation rounded up to 4 KiB.

## Multiple render targets and deferred lighting

[DeferredLighting.lua](Examples/DeferredLighting.lua) renders 37 hexagonal columns and their plinth in one instanced camera draw. Its fragment shader writes base color and a world-space normal with camera-space depth. A full-screen pass reconstructs world positions and applies two moving point lights and a shadowed directional light. The fixed camera lets the applet reuse both geometry textures and the shadow map on every frame.

```lua
local geometry = metal.makeRenderPipelineState(source, "camera", "record", {
    colorFormats = {"bgra8Unorm", "rgba16Float"}, depth = "less"
})
local albedo = metal.makeRenderTexture(width, height, "bgra8Unorm")
local normalDepth = metal.makeRenderTexture(width, height, "rgba16Float")
metal.renderInto(geometry, {albedo, normalDepth}, drawGeometry, "clear")
```

Declare one or two formats in `colorFormats`. The first Lua entry corresponds to MSL `[[color(0)]]`, the second to `[[color(1)]]`. Each uses the pipeline's blend mode. Supply distinct, equally sized textures in that order. Both share the pass's depth test, viewport, scissor and load action. Pipeline switches require the same ordered formats and depth attachment. Both targets become sampleable when the pass ends.

Use `"clear"` on the first pass into a fresh render texture. The default `"load"` preserves both colors on later passes. `renderInto` returns the supplied texture or list. A two-target pass uses one live-frame pass slot. `render` allocates one target and `present` requires one BGRA8 output.

RGBA16Float readback and region uploads use eight bytes per texel, four little-endian IEEE binary16 values in R, G, B, A order. The texture budget accounts for that larger row size. BGRA8 uses four bytes per texel. Run `lua Tests/DeferredLighting.lua` after building the module to check depth ordering, both packed outputs and the lighting change.

## Indexed meshes and depth

[IndexedCubes.lua](Examples/IndexedCubes.lua) draws two intersecting cubes from one vertex buffer and one index buffer. One fragment shader samples a coral checkerboard and another draws teal stripes. The applet reverses their submission order every second. Both draws share depth, so the same faces stay visible.

```lua
local pipeline = metal.makeRenderPipelineState(shader, "project", "surface", {
    depth = "less",
    vertexLayout = {slot = 0, stride = 32, attributes = {
        {format = "float3", offset = 0},  -- [[attribute(0)]] position
        {format = "float2", offset = 12}, -- [[attribute(1)]] UV
        {format = "float3", offset = 20}  -- [[attribute(2)]] normal
    }}
})
-- Inside the render callback, after binding any shader uniforms and textures:
encoder:setVertexBuffer(0, vertices)
encoder:drawIndexedPrimitives("triangle", 36, "uint16", indices)
```

The fourth pipeline argument accepts an options table with optional `blend`, `depth`, `colorFormats`, `vertexLayout`, and `instanceLayout` fields. The original blend-string form still works. The vertex layout describes one interleaved per-vertex stream bound at `slot` (default 0). List 1–8 attributes in shader attribute order. Formats are `float`, `float2`, `float3`, and `float4`. Attribute offsets and stride are in bytes and must be multiples of four. Each attribute must fit inside the stride (4–2048 bytes). Supply complete vertex records. Uniforms can use other vertex buffer slots.

Index buffers are ordinary `metal.makeBuffer` objects. Pack zero-based indices with `string.pack("<I2", index)` or `string.pack("<I4", index)`. Each indexed draw takes 1–65535 indices. The optional byte offset must align to the index size. The module checks the selected index range and, for declared vertex layouts, checks that every referenced vertex fits the bound stream. Indexed and non-indexed draws share a pass budget.

Depth defaults to `"none"`. With `"less"` or `"lessEqual"`, passing fragments write depth to a private Depth32Float attachment sized to the color target. Each pass clears depth to 1.0, including `renderInto(..., "load")`, which loads color. Submit objects that should occlude each other in the same pass. Depth storage counts toward the texture budget for both live and offscreen rendering.

Call `encoder:setRenderPipelineState(otherPipeline)` between draws in `render`, `renderInto`, or `present`. The switch preserves color, depth, and bound resources. Each draw checks the current bindings against its pipeline’s shader arguments and vertex layout. The first pipeline determines whether the pass has a depth attachment. Within a depth-tested pass you can switch between `"less"` and `"lessEqual"`. In a color-only pass every pipeline must use `"none"`. An incompatible switch raises a Lua error and leaves the previous pipeline active.

## Shadow mapping

[ShadowGarden.lua](Examples/ShadowGarden.lua) draws nine instanced cubes onto a 512 × 512 shadow map, then lights the cubes and floor using that map. The directional light moves with the frame clock.

```lua
local shadow = metal.makeDepthTexture(512, 512)
local caster = metal.makeDepthPipelineState(source, "lightVertex", meshOptions)
local compare = metal.makeSamplerState("linear", "clampToEdge", "lessEqual")

-- Each frame, draw the geometry in light space before the camera pass.
metal.renderDepth(caster, shadow, drawCasters)
metal.present(camera, function(e)
    e:setFragmentTexture(0, shadow)
    e:setFragmentSamplerState(0, compare)
    drawScene(e)
end)
```

`makeDepthPipelineState(source, vertexName[, options])` takes a vertex function and the same vertex and instance layouts as a color pipeline. Depth comparison defaults to `"less"` and also accepts `"lessEqual"`. `renderDepth` clears the supplied Depth32Float texture to 1, draws, stores depth, and returns the same texture. Render into a new depth texture before sampling it. Its contents persist between frames and it counts against the texture budget. During a live frame the depth pass occupies one of the 16 passes and is discarded if the frame is abandoned. Outside a frame it waits for GPU completion.

Declare the shader argument as `depth2d<float>`. With normalized top-left UV coordinates, `shadow.sample_compare(compare, uv, receiverDepth - bias)` gives visibility. Use a small bias in light-space depth units to prevent a surface from shadowing itself. The optional third sampler argument selects `"less"` or `"lessEqual"` comparison. Nearest filtering tests one texel. Linear filtering interpolates neighboring comparison results. Bind a separate depth texture as the input when drawing to a shadow map.

To check the same scene in standalone Lua, run `make` and `lua Tests/ShadowGarden.lua` from the package directory using Lua 5.4. The test reads the final camera image at two predicted shadow positions.

## Instanced drawing

[InstancedCubes.lua](Examples/InstancedCubes.lua) draws a grid of 100 colored cubes in one indexed call. The mesh supplies each corner and its shade. A second buffer supplies one center and color per cube.

```lua
local pipeline = metal.makeRenderPipelineState(shader, "project", "surface", {
    vertexLayout = {stride = 12, attributes = {{format = "float3"}}},
    instanceLayout = {stride = 20, attributes = {
        {format = "float2"},             -- [[attribute(1)]] center
        {format = "float3", offset = 8}  -- [[attribute(2)]] color
    }}
})
-- Inside the render callback:
encoder:setVertexBuffer(0, mesh)
encoder:setVertexBuffer(1, instances)
encoder:drawIndexedPrimitives("triangle", 36, "uint16", indices, 0, 100)
```

`instanceLayout` uses the same formats, offsets, and stride rules as `vertexLayout`. Its slot defaults to 1 and must differ from the vertex stream's slot. Its attributes follow all per-vertex attributes in MSL numbering, with up to eight attributes across both layouts. The stream advances once per instance, starting at its bound offset. Shaders can also use `[[instance_id]]` without declaring an instance stream.

Both draw methods accept an optional positive integer instance count, defaulting to 1. For indexed draws, pass zero or `nil` for the index byte offset when specifying only the instance count. Each instanced call counts as one draw. Its vertex or index count multiplied by its instance count is charged to the pass's 262144-vertex budget.

## Compute pipelines

[Particles.lua](Examples/Particles.lua) simulates 16,384 particles around a moving attractor. Each frame a kernel advances their positions and velocities in one buffer. A single instanced draw reads that same buffer as its instance stream.

```lua
local advance = metal.makeComputePipelineState(source, "advance")
local particles = metal.makeComputeBuffer(initialRecords)

-- Run once per frame, before the draw.
metal.compute(advance, particleCount, {
    [0] = particles,                          -- device Particle* at [[buffer(0)]]
    [1] = string.pack("<f", deltaSeconds)      -- constant float& at [[buffer(1)]]
})
metal.present(drawPipeline, function(e)
    e:setVertexBuffer(1, particles)
    e:drawPrimitives("point", 0, 1, particleCount)
end)
```

`metal.compute(pipeline, threadCount, bindings)` dispatches a one-dimensional grid of 1–262144 threads. Index a record with `uint i [[thread_position_in_grid]]`. The module chooses the threadgroup width. Provide every active MSL buffer slot (0–7) in the bindings table, using its zero-based number as the key.

| Lua binding | Kernel access |
|---|---|
| `metal.makeComputeBuffer(packedBytes)` | Initialize persistent GPU data. Kernels may read and write it. Render encoders can bind it as vertex, instance, or fragment data. |
| `metal.makeBuffer(packedBytes)` | Read-only input to a kernel. The dispatch retains the version current at encoding time, so later Lua writes preserve the submitted input. |
| Packed Lua string | Read-only uniform shared by all threads, up to 4096 bytes. Supply enough bytes for the reflected MSL value. |

For a buffer binding, supply at least one complete MSL record per dispatched thread. Kernels are responsible for keeping their accesses in range. Compute buffers are initialized once from Lua and updated on the GPU. Use ordinary buffers for Lua `buffer:write` and index data. Both kinds share the same allocation limits.

Call `metal.compute` between passes. In a live frame it consumes one pass and runs in submission order on the same command buffer as presentation. If the host discards the frame before submission, its kernels never update the buffers. Outside a live frame the call waits for completion, so standalone Lua can use the same kernel followed by `metal.render`.

## Ray-traced reflections

[MirrorGallery.lua](Examples/MirrorGallery.lua) reflects three interlocking rings that stand behind a moving camera. Each pixel inside the arched mirror launches one reflected ray. The kernel uses the closest hit’s primitive ID to look up that triangle’s normal and material.

```lua
if metal.supportsRaytracing() then
    -- Three float3 vertices per triangle, in world coordinates.
    local vertices = string.pack("<fffffffff", -1,-1,1, 1,-1,1, 0,1,1)
    local scene = metal.makeTriangleAccelerationStructure(vertices)
    -- In the frame callback, with a compiled kernel and a writable color texture:
    -- metal.compute2D(trace, width, height, {[0] = scene}, {[0] = color})
end
```

Check `metal.supportsRaytracing()` on the rendering device before building a scene. Supply a nonempty string of tightly packed little-endian float32 XYZ positions, 36 bytes per triangle and up to 4 MiB total. All coordinates must be finite. With packed string input, the constructor builds an immutable primitive acceleration structure synchronously outside any frame or pass. Triangle order determines the zero-based primitive ID.

Declare `metal::raytracing::primitive_acceleration_structure scene [[buffer(0)]]` in the MSL kernel and supply the handle at that slot in either compute dispatch API. The scene belongs to the Metal context that created it. The 32 MiB buffer budget covers the structure, vertex staging, and build scratch together at peak. Only the structure stays charged after construction. A live frame keeps each bound structure alive until the host releases the frame.

### Moving mesh instances

[KineticMirror.lua](Examples/KineticMirror.lua) holds the camera still while copper and teal rings cross in its reflection. Both rings use one triangle mesh. The kernel selects a material from the closest hit’s instance ID.

```lua
local function translate(x, y, z)
    return string.pack("<ffffffffffff", 1,0,0, 0,1,0, 0,0,1, x,y,z)
end

local ring = metal.makeTriangleAccelerationStructure(vertices)
local scene = metal.makeInstanceAccelerationStructure(
    {ring, ring}, translate(-0.65,0,0.7)..translate(0.65,0,1.4))

-- Between passes, before the compute kernel traces this pose.
metal.refitInstances(scene, translate(x,0,0.7)..translate(0.65,y,1.4))
metal.compute2D(trace, width, height, {[0]=scene}, {[0]=image})
```

Create the scene outside a frame with a dense Lua array of 1–4096 triangle or bounding-box structure handles from the same Metal context. The scene retains those handles and fixes their order. Supply one affine transform per instance, both at creation and on each refit. Each transform contains 12 little-endian float32 values (48 bytes). Pack the X, Y and Z basis columns followed by the translation column, three values each. All entries must be finite and the basis must be invertible.

Bind the scene to an MSL `instance_acceleration_structure` in either compute API. Use an `intersector<triangle_data, instancing>` with ray mask `0xff`. The hit’s zero-based `instance_id` identifies the entry in the original array. Its `primitive_id` identifies the primitive within that entry’s geometry.

A live refit consumes one pass on the frame command buffer. The next dispatch sees the new pose, and discarding the frame also discards its refit. Each refit uses fresh instance descriptors and scratch storage within the shared 32 MiB buffer budget. Live frames retain that storage until release. Outside a frame, refitting waits for GPU completion.

### GPU-deformed triangle meshes

[FoldingBanner.lua](Examples/FoldingBanner.lua) lifts a cloth banner in a mirror. A compute kernel writes each vertex position. The lifted cloth reveals a terracotta tile and extends beyond the scene’s original bounds.

```lua
-- During setup. Each triangle occupies 36 bytes, three packed float32 XYZ positions.
local positions = metal.makeComputeBuffer(restVertices)
local mesh = metal.makeTriangleAccelerationStructure(positions)
local scene = metal.makeInstanceAccelerationStructure({mesh}, transform)

-- Between passes. This kernel writes one packed_float3 per thread.
metal.compute(deform, #restVertices / 12, {[0]=positions, [1]=pose})
metal.refitTriangles(mesh)
metal.refitInstances(scene, transform)
metal.compute2D(trace, width, height, {[0]=scene}, {[0]=image})
```

A mesh built from a same-context compute buffer retains that buffer’s storage for its lifetime. The entire buffer defines the triangle count and order. The deformation kernel must produce finite positions in the original packed layout. Metal consumes the GPU-written positions directly.

Call `metal.refitTriangles(mesh)` after the last vertex write. Before tracing an instance scene that contains that mesh, call `metal.refitInstances(scene, transforms)` to refresh its bounds, even when the transforms are unchanged. Refit a shared mesh once, then refit each enclosing scene you intend to trace. A kernel tracing the primitive mesh directly needs only the triangle refit.

Each refit consumes one live pass and retains its scratch allocation within the 32 MiB buffer budget until frame release. Deformation, refits and tracing follow command-buffer order. Discarding an unsubmitted frame preserves the previously submitted geometry.

### Procedural ray tracing

[Billiards.lua](Examples/Billiards.lua) instances a single analytic sphere three times above a triangle felt surface. Camera and shadow rays use the same scene. A ray that enters the local box only hits a ball if the intersection function accepts a sphere root within the ray’s distance interval.

```lua
local ball = metal.makeBoundingBoxAccelerationStructure(string.pack("<ffffff", -1,-1,-1, 1,1,1))
local scene = metal.makeInstanceAccelerationStructure({felt, ball}, transforms)
local trace = metal.makeComputePipelineState(source, "billiards", "unitSphere")
metal.compute2D(trace, width, height, {[0]=scene, [1]=view}, {[0]=image})
```

Build boxes during setup on a device with `supportsRaytracing()`. Each 24-byte record contains the local minimum XYZ then maximum XYZ as finite little-endian float32 values, ordered on each axis. Supply one or more complete records up to 4 MiB. Their order defines zero-based primitive IDs. Bounds stay fixed. Move or scale instances with `refitInstances`.

The optional third pipeline argument names one MSL bounding-box intersection function in the same source as the compute kernel. Declare an `intersection_function_table` at a free buffer slot (0–7), and pass it to the intersector. Match the intersection tags on the function, table and intersector. LuaMetal binds the table automatically at dispatch. Omit that slot from the Lua input table. Use intersection built-ins such as object-space origin, direction, ray limits, and primitive ID. Function-table buffer arguments are unsupported. For a scaled instance, keep the local direction’s length when solving for hit distance.

Both compute APIs accept a box structure directly at a primitive acceleration structure slot, or a mixed scene at an instance slot. Bind a pipeline with a linked function whenever the geometry includes boxes. The pipeline owns its table. Dispatch retains both through live-frame completion, and the table allocation shares the buffer budget.

## GPU-driven indirect drawing

[AsteroidField.lua](Examples/AsteroidField.lua) flies through 3,584 asteroids. A compute kernel tests each bounding sphere against the camera view and compacts visible rocks into two instance streams. The frame draws nearby rocks as faceted meshes and distant rocks as camera-facing quads. Both draws consume GPU-generated counts from the same frame.

```lua
-- Create once. The initial instance count is zero.
local rocks = metal.makeIndirectDraw(0, 60, capacity) -- vertexStart, vertexCount, maxInstances

-- After your culling kernel writes a uint32 into counts, and before the render pass:
metal.updateIndirectDraw(rocks, counts, 0)           -- optional byte offset, default zero
metal.present(pipeline, function(e)
    e:setVertexBuffer(0, mesh)
    e:setVertexBuffer(1, visibleInstances)
    e:drawPrimitivesIndirect("triangle", rocks)
end)
```

`counts` must be a compute buffer with four bytes available at the aligned offset. The GPU copies the smaller of the unsigned count and the declared maximum into an opaque argument buffer. A zero count draws nothing. Updating consumes one compute pass. Live updates follow command-buffer order and take effect on submission. Standalone updates wait for completion. Reuse the handle across draws and frames.

An indirect draw uses a fixed, non-indexed vertex range and starts at instance zero. Each call reserves one draw and `vertexCount * maxInstances` vertices, even when the GPU selects zero. Bind enough mesh and instance data for the declared range and capacity. Each handle is charged to the buffer budget. The instance stream and count are independent: the culling kernel must keep its own writes inside the stream capacity.

## Mesh shaders and adaptive terrain

[MountainTerrain.lua](Examples/MountainTerrain.lua) flies down a mountain valley. Each mesh threadgroup covers one terrain patch and culls it against the camera. Nearby patches generate 112 triangles and distant patches generate 16. Both detail levels sample the same sixteen boundary vertices, so adjoining patches share an edge as the camera moves.

```lua
if metal.supportsMeshShaders() then
    local pipeline = metal.makeMeshPipelineState(source, "terrain", "rock", {depth = "less"})
    metal.present(pipeline, function(e)
        e:setMeshBytes(0, cameraAndGrid)
        e:drawMeshThreadgroups(patchCount, 32)
    end)
end
```

Supply a Metal 3.0 mesh entry point (`[[mesh]]`) and a fragment entry point. The shader receives a one-dimensional grid directly, with one threadgroup per group ID. Both draw arguments must be positive. The threadgroup width must fit the compiled pipeline. Use `metal.supportsMeshShaders()` before constructing a mesh pipeline on an unfamiliar device.

Mesh pipelines work with `render`, `renderInto`, and `present`, and use the same color, depth, and blend options as vertex pipelines. Bind reflected mesh inputs with `setMeshBytes`, `setMeshBuffer`, `setMeshTexture`, and `setMeshSamplerState` (slots 0–7). Fragment bindings use the usual fragment methods. When switching between compatible vertex and mesh pipelines, each geometry stage has its own bindings.

A mesh can emit up to 512 triangles per group. LuaMetal reserves 1,536 vertex references per group against the shared 262,144-vertex pass budget, including groups the shader culls. One otherwise empty pass can therefore draw up to 170 groups. Each call consumes one draw. [Metal mesh shader limits](https://developer.apple.com/videos/play/wwdc2022/10162/)

## 2D compute and writable textures

[ReactionDiffusion.lua](Examples/ReactionDiffusion.lua) evolves two chemical concentrations on a 256 × 256 grid. Four Gray–Scott steps alternate between two RG16Float textures, then a fragment shader samples the result. The even step count puts each completed frame back in the same texture. Discarding an unsubmitted frame preserves the last displayed field.

```lua
local initial = string.rep(string.pack("<I2I2", 0x3c00, 0), width * height) -- A = 1, B = 0
local field = metal.makeComputeTexture(width, height, "rg16Float", initial)
local scratch = metal.makeComputeTexture(width, height, "rg16Float", initial)
local rates = {[0] = string.pack("<ff", 0.029, 0.057)}
metal.compute2D(kernel, width, height, rates, {[0] = field, [1] = scratch})
```

`metal.compute2D(pipeline, width, height, buffers, textures)` runs one thread per grid point. Use `uint2 p [[thread_position_in_grid]]` in the kernel. Both dimensions must be positive, with at most 262144 threads in total. The existing per-thread buffer length check uses the total grid size. Each dispatch uses one pass regardless of dimensions.

The two tables use independent zero-based slots 0–7 for MSL `[[buffer(n)]]` and `[[texture(n)]]`. Supply an empty buffer table for a texture-only kernel. The texture table is optional for buffer-only kernels and is also accepted as the fourth argument to 1D `metal.compute`. Bind every active slot. Use separate read and write texture arguments of type `texture2d<float>` or `texture2d<half>` with the appropriate MSL access qualifier. Each output must be writable, cover the dispatch grid, and be distinct from every other texture binding. Inputs may be uploaded, rendered, or compute textures. The kernel chooses valid read coordinates for each input.

`metal.makeComputeTexture(width, height, format, bytes)` accepts these formats. Upload rows top to bottom without padding. Region writes and readback use the same layout.

| Format | Channel order | Bytes per texel |
|---|---|---:|
| `bgra8Unorm` | B, G, R, A as unsigned bytes | 4 |
| `rg16Float` | R, G as little-endian IEEE binary16 | 4 |
| `rgba16Float` | R, G, B, A as little-endian IEEE binary16 | 8 |

Render shaders can sample all three formats. BGRA compute textures also support render-target use. All formats share the texture budget.

[Cornell Box](Examples/CornellBox.lua) accumulates one light path per pixel per submitted frame, up to 512 samples at a maximum of 320 pixels on the longest side. Its ceiling light casts soft shadows. Diffuse surfaces scatter light onto neighboring walls and the polished sphere reflects the room. The running average stays in linear HDR until the display shader tone-maps it. Moving the camera or light, toggling indirect lighting, or changing the tracing dimensions starts at sample one. A discarded live frame preserves the previous image and sample count.

Run `lua Tests/CornellBox.lua` with the stock module to check convergence, color bleed and resets. An optional output path receives the 48 × 48 BGRA image at sample 64. Set `LUA_METAL_CORNELL_REFERENCE` to that file when running the Swift tests on the same GPU to compare it byte for byte with the live canvas.

## Partial buffer updates

`buffer:write(byteOffset, packedBytes)` replaces a byte range in a buffer created by `metal.makeBuffer`. The offset is zero-based and can be unaligned. The buffer keeps its length. An empty string is valid at any offset through the end. An out-of-range write raises a Lua error and preserves the buffer contents.

For example, the grid applet changes one cube's RGB color in a 20-byte instance record. The first eight bytes hold its position.

```lua
local cube = 45 -- zero-based
instances:write(cube * 20 + 8, string.pack("<fff", 1, 0.9, 0.15))
encoder:setVertexBuffer(1, instances)
encoder:drawIndexedPrimitives("triangle", 36, "uint16", indices, 0, 100)
```

Vertex and fragment buffer bindings capture the bytes at bind time. Bind again after a write to use the update in the same pass. Indexed draws capture their index buffer when the draw is encoded. Earlier draws keep their original bytes even while frames overlap. A write normally updates storage in place. If a pass still holds the storage, the first write creates a full copy charged to the same 32 MiB buffer budget. If the copy cannot be allocated, the write raises an error and the previous bytes remain available.

## Live applet frames

```lua
function render()
    return ui.canvas{ id = "scene", on_frame = function(frame)
        -- frame.elapsed is seconds since this surface was created.
        -- frame.width and frame.height are the current drawable dimensions in pixels.
        metal.present(pipeline, function(encoder)
            encoder:setFragmentBuffer(0, tint)
            encoder:drawPrimitives("triangle", 0, 3)
        end)
    end }
end
```

The view requests 30 frames per second and skips ticks while its previous frame is outstanding. Lua runs on its interpreter thread. Within the callback, `render`, `renderDepth` and `renderInto` append intermediate passes to the frame. Finish with one `metal.present(pipeline, encode)` pass. The host submits the whole command buffer asynchronously and presents the drawable. A failed encoding callback discards the frame, including earlier passes. Use `readPixels` outside the frame callback.

Each frame allows 16 passes, including one per compute dispatch, region upload, and presentation. Lua-created textures have the limits below. The host supplies the final drawable at its actual pixel size. Native hosts can use `lm_begin_frame`, `lm_end_frame` and `lm_release_frame`; their lifetime and threading contract is in the [public header](Sources/LuaMetal/include/LuaMetal.h).

## Encoder methods

| Encoder method | Arguments |
|---|---|
| `setRenderPipelineState` | A pipeline with the same color and depth attachment formats as the initial pipeline |
| `setVertexBytes`, `setFragmentBytes` | Zero-based slot and a packed binary string of 1–4096 bytes |
| `setVertexBuffer`, `setFragmentBuffer` | Slot, buffer created by `metal.makeBuffer(bytes)`, optional 256-byte-aligned byte offset |
| `setVertexTexture`, `setFragmentTexture` | Slot and a texture for a read-only MSL `texture2d<float>` or `texture2d<half>`, or a depth texture for `depth2d<float>` |
| `setVertexSamplerState`, `setFragmentSamplerState` | Slot and a sampler from `metal.makeSamplerState` |
| `drawPrimitives` | Primitive name, zero-based vertex start, vertex count, optional instance count |
| `drawIndexedPrimitives` | Primitive name, index count, `"uint16"` or `"uint32"`, index buffer, optional byte offset (default 0), optional instance count |

Primitives are `point`, `line`, `lineStrip`, `triangle`, and `triangleStrip`. Each stage has independent buffer, texture, and sampler slots 0–7. Explicit MSL buffer arguments are fixed-size, read-only, and at most 4096 bytes each. A vertex layout can fetch attributes from a larger buffer. A draw checks the bound data against Metal pipeline reflection.

Each state allows 32 live render and compute pipelines combined, 32 live samplers, and separate 32 MiB budgets for buffers and textures. One buffer accepts up to 4 MiB. Each Lua-created target is at most 2048 × 2048. A pass allows 4096 encoder commands, 256 draws, 262144 total vertices, and 1 MiB of inline uploads. Source is limited to 65536 bytes.
