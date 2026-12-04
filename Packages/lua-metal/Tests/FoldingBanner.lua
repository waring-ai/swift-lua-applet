-- Stock Lua loads the applet; the embedded tests append this fixture to its source.
local standalone = metal == nil
if standalone then
    metal = require("metal")
    if not metal.supportsRaytracing() then print("Metal ray tracing unavailable"); return end
    local path = arg[0]:gsub("Tests/FoldingBanner.lua$", "Examples/FoldingBanner.lua")
    local file = assert(io.open(path))
    local code = file:read("*a")
    file:close()
    update,reflect,draw,display,cloth,tile = assert(load(code .. "\nreturn update,reflect,draw,display,cloth,tile"))()
end

function bannerPixels(elapsed,size)
    if elapsed then update(elapsed) end
    reflect(320,320,1)
    return metal.render(display,size,size,draw):readPixels()
end

function bannerHex(elapsed,size)
    return (bannerPixels(elapsed,size):gsub(".",function(c) return string.format("%02x",c:byte()) end))
end

function bannerFrame(elapsed)
    update(elapsed)
    reflect(320,320,1)
    metal.present(display,draw)
end

-- Trace the same mesh directly, with no instance hierarchy or tile in the way.
local function checkPrimitiveRefit()
    local probe = metal.makeComputePipelineState([=[
        #include <metal_stdlib>
        #include <metal_raytracing>
        using namespace metal;
        using namespace metal::raytracing;
        kernel void probe(primitive_acceleration_structure cloth [[buffer(0)]],
                          texture2d<float,access::write> image [[texture(0)]],
                          uint i [[thread_position_in_grid]]) {
            float2 p = i == 0 ? float2(-0.22,-0.36) : float2(0.62,0.15);
            intersector<triangle_data> tracer;
            auto hit = tracer.intersect(ray(float3(p,-1),float3(0,0,1),0.001,8),cloth);
            float red = hit.type == intersection_type::triangle ? 1.0 : 0.0;
            image.write(float4(red,0,0,1),uint2(i,0));
        }
    ]=],"probe")
    local output = metal.makeComputeTexture(2,1,"bgra8Unorm",string.rep("\0",8))
    for _,time in ipairs({0,math.pi}) do
        update(time)
        metal.compute(probe,2,{[0]=cloth},{[0]=output})
        local pixels = output:readPixels()
        assert(pixels:byte(3) == (time == 0 and 255 or 0))
        assert(pixels:byte(7) == (time == 0 and 0 or 255))
    end
end

if standalone then
    local size = 65
    local down, up = bannerPixels(0,size), bannerPixels(math.pi,size)
    local function pixel(bytes,x,y)
        local pos = (y*size+x)*4+1
        return bytes:byte(pos,pos+2)
    end
    local function teal(bytes,x,y)
        local b,g,r = pixel(bytes,x,y)
        return b > 2*r and g > 2*r
    end
    assert(teal(down,25,44), "expected hanging fabric over the tile")
    local b,g,r = pixel(up,25,44)
    assert(r > 1.6*g and g > b, "expected exposed terracotta tile")
    b,g,r = pixel(down,52,27)
    assert(math.abs(r-g)<12 and math.abs(g-b)<12, "expected mirror background beyond the rest bounds")
    assert(teal(up,52,27), "expected lifted fabric beyond the original scene bounds")
    assert(down == bannerPixels(0,size), "returning the vertices to rest must reproduce the image")

    checkPrimitiveRefit()

    local vertices = string.pack("<fffffffff", -1,-1,0, 1,-1,0, 0,1,0)
    assert(not pcall(metal.makeTriangleAccelerationStructure,metal.makeBuffer(vertices)))
    assert(not pcall(metal.makeTriangleAccelerationStructure,metal.makeComputeBuffer(vertices:sub(2))))
    assert(not pcall(metal.refitTriangles,tile))
    local other = assert(package.loadlib(assert(package.searchpath("metal",package.cpath)),"luaopen_metal"))()
    assert(not pcall(other.refitTriangles,cloth))
    assert(not pcall(other.makeTriangleAccelerationStructure,metal.makeComputeBuffer(vertices)))
    local function onlyMesh()
        return other.makeTriangleAccelerationStructure(other.makeComputeBuffer(vertices))
    end
    local retained = onlyMesh()
    collectgarbage()
    other.refitTriangles(retained)
    -- The mesh keeps both its acceleration structure and originating buffer charged.
    local blocks, block = {}, string.rep("\0",4 << 20)
    for i = 1,7 do blocks[i] = other.makeBuffer(block) end
    local ok, err = pcall(other.makeBuffer,block:sub(4097))
    assert(not ok and err:match("buffer limit") and retained)
    retained = nil
    assert(other.makeBuffer(block))

    print("Folding banner passed reveal, expanded bounds, repeat pose, ownership and retained vertex checks")
end
