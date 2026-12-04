-- The fixture runs with the gallery's actual reflection kernel and display pass.
local kernel, screen = trace, display
local standalone = metal == nil
if standalone then
    metal = require("metal")
    if not metal.supportsRaytracing() then print("Metal ray tracing unavailable"); return end
    local path = arg[0]:gsub("Tests/MirrorGallery.lua$", "Examples/MirrorGallery.lua")
    local file = assert(io.open(path))
    local applet = file:read("*a")
    file:close()
    local fallback = {metal = {supportsRaytracing = function() return false end}, ui = {text = function(t) return t[1] end}}
    assert(load(applet, "gallery fallback", "t", fallback))()
    assert(fallback.render():match("requires a GPU"))
    kernel, screen = assert(load(applet .. "\nreturn trace, display"))()
end

local function face(x,z)
    return string.pack("<fffffffff", x-1,-1,z, x+1,-1,z, x,1,z)
end
local near, far = face(0,1), face(0,3)
local copper, teal = string.char(0,128,128,1), string.char(0,128,128,2)
local function geometry(vertices, materials)
    return {metal.makeTriangleAccelerationStructure(vertices), metal.makeTexture(2,1,materials)}
end
local scenes = {
    geometry(near..far, copper..teal),
    geometry(far..near, teal..copper),
    geometry(face(5,1)..far, copper..teal),
    geometry(face(5,1)..face(5,3), copper..teal)
}
local image = metal.makeComputeTexture(1,1,"bgra8Unorm",string.rep("\0",4))
local view = string.pack("<ff",0,1)

function checkTriangleInputs()
    local make = metal.makeTriangleAccelerationStructure
    for _, data in ipairs({"", near:sub(2), near.."x", face(math.huge,1), face(0/0,1), 36}) do
        assert(not pcall(make,data))
    end
    local textureSlots = {[0]=image,[1]=scenes[1][2]}
    for _, buffers in ipairs({{[1]=view},{[0]=near,[1]=view},{[0]=metal.makeBuffer(near),[1]=view},
                              {[0]=scenes[1][1],[1]=scenes[1][1]}}) do
        assert(not pcall(metal.compute2D,kernel,1,1,buffers,textureSlots))
    end
end

function drawMirrorProbe(index, live)
    if live then assert(not pcall(metal.makeTriangleAccelerationStructure,near)) end
    local g = scenes[index]
    metal.compute2D(kernel,1,1,{[0]=g[1],[1]=view},{[0]=image,[1]=g[2]})
    local function draw(e)
        e:setFragmentTexture(0,image)
        e:drawPrimitives("triangle",0,3)
    end
    if live then metal.present(screen,draw)
    else return metal.render(screen,1,1,draw):readPixels() end
end

function mirrorProbeBytes(index)
    return drawMirrorProbe(index,false):byte(1,4)
end

if standalone then
    checkTriangleInputs()
    local nearFirst = drawMirrorProbe(1,false)
    assert(nearFirst == drawMirrorProbe(2,false))
    local b,g,r,a = nearFirst:byte(1,4)
    assert(r > g and g > b and a == 255, "expected copper near triangle")
    b,g,r,a = drawMirrorProbe(3,false):byte(1,4)
    assert(g > r*2 and b > r*2 and a == 255, "expected teal far triangle")
    b,g,r,a = drawMirrorProbe(4,false):byte(1,4)
    assert(g > r and g < r*2 and a == 255, "expected gallery wall on miss")

    local other = assert(package.loadlib(assert(package.searchpath("metal",package.cpath)),"luaopen_metal"))()
    local foreign = other.makeTriangleAccelerationStructure(near)
    assert(not pcall(metal.compute2D,kernel,1,1,{[0]=foreign,[1]=view},{[0]=image,[1]=scenes[1][2]}))
    -- Leave only one 4 KiB page for the build. Its three simultaneous resources exceed that.
    local buffers, block = {}, string.rep("\0",4 << 20)
    foreign = nil
    collectgarbage()
    for i = 1,7 do buffers[i] = other.makeBuffer(block) end
    buffers[8] = other.makeBuffer(block:sub(4097))
    local ok, err = pcall(other.makeTriangleAccelerationStructure,near)
    assert(not ok and err:match("buffer limit"))
    buffers[8] = nil
    local retained = other.makeTriangleAccelerationStructure(near)
    ok, err = pcall(other.makeBuffer,block)
    assert(not ok and err:match("buffer limit") and retained)
    retained = nil
    assert(other.makeBuffer(block))
    print("Mirror gallery passed nearest-hit, occlusion, miss, binding and build-budget checks")
end
