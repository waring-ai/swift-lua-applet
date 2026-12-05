-- This fixture also runs appended to the applet in the embedded Lua interpreter.
local standalone = metal == nil
if standalone then
    metal = require("metal")
    -- Exact native storage, including a non-square region and values above display white.
    local a = string.pack("<I2I2I2I2",0x4200,0x3c00,0x3800,0x3c00)
    local b = string.pack("<I2I2I2I2",0x4400,0x4000,0x3400,0x3c00)
    local t = metal.makeComputeTexture(3,2,"rgba16Float",a:rep(6))
    assert(t:readPixels() == a:rep(6))
    assert(not pcall(metal.makeComputeTexture,3,2,"rgba16Float",a:rep(3)))
    assert(not pcall(t.writeRegion,t,1,1,2,1,b))
    t:writeRegion(1,1,2,1,b:rep(2))
    assert(t:readPixels() == a:rep(4)..b:rep(2))

    if not metal.supportsRaytracing() then print("Metal ray tracing unavailable"); return end
    local path = arg[0]:gsub("Tests/CornellBox.lua$", "Examples/CornellBox.lua")
    local file = assert(io.open(path))
    local code = file:read("*a")
    file:close()
    display,sample,activeCount = assert(load(code.."\nreturn display,sample,activeCount"))()
end

function cornellFrame(size,settings)
    metal.present(display,sample(size,size,settings))
end

local function pixels(size,settings,count)
    local draw
    for _=1,count do draw = sample(size,size,settings) end
    return metal.render(display,size,size,draw):readPixels()
end

function cornellHex(size,settings,count)
    return (pixels(size,settings,count):gsub(".",function(c) return string.format("%02x",c:byte()) end))
end

function cornellAdaptiveCoverage()
    local probe = metal.makeComputePipelineState([=[
        #include <metal_stdlib>
        using namespace metal;
        kernel void report(const device uint& count [[buffer(0)]], texture2d<float,access::write> t [[texture(0)]]) {
            t.write(float4(0, (count >> 8) & 255, count & 255, 255)/255.0, uint2(0));
        }
    ]=], "report")
    local result = metal.makeComputeTexture(1,1,"bgra8Unorm",string.rep("\0",4))
    local function active()
        metal.compute(probe,1,{[0]=activeCount},{[0]=result})
        return string.unpack("<I2",result:readPixels())
    end
    -- Exercise partial tiles at both edges and verify the full image after a reset.
    local w,h = 65,47
    local function image(settings,adaptive)
        return metal.render(display,w,h,sample(w,h,settings,nil,adaptive)):readPixels()
    end
    local uniform = image(4,false)
    assert(image(4,true) == uniform,"adaptive reset must trace every pixel including edge tiles")
    local full = active()
    assert(full > 1)
    local reduced = false
    for i=2,144 do
        sample(w,h,4)
        if i%4 == 0 and active() < full then reduced = true; break end
    end
    assert(reduced,"steady views must eventually dispatch fewer tile groups")
    local moved = image(5,true)
    assert(active() == full,"changing camera must reactivate every tile")
    assert(moved == image(5,false),"reactivated tiles must discard their earlier samples")
end

if standalone then
    cornellAdaptiveCoverage()
    local size = 48
    local first = pixels(size,4,1)
    local sixtyFour = pixels(size,4,63)
    local reference = pixels(size,4,192)
    local direct = pixels(size,0,256)
    local function meanError(image)
        local total = 0
        for i=1,#image,4 do
            for c=0,2 do total = total+(image:byte(i+c)-reference:byte(i+c))^2 end
        end
        return math.sqrt(total/(size*size*3))
    end
    local early,late = meanError(first),meanError(sixtyFour)
    assert(late < early*0.5,string.format("RMSE after 1 and 64 frames: %.3f, %.3f",early,late))

    -- Interior white floor patch between the red wall and the front of the block.
    local function patch(image)
        local red,green = 0,0
        for y=42,45 do
            for x=10,14 do
                local i = 1+4*(size*y+x)
                green,red = green+image:byte(i+1),red+image:byte(i+2)
            end
        end
        return red/20,green/20
    end
    local r,g = patch(reference)
    local dr,dg = patch(direct)
    assert(r-dr > 8 and (r-g)-(dr-dg) > 5,string.format("floor R/G: %.1f/%.1f vs %.1f/%.1f",r,g,dr,dg))
    assert(first == pixels(size,4,1),"changing lighting mode must reset accumulation")
    for _,settings in ipairs({5,6}) do
        assert(first ~= pixels(size,settings,1))
        assert(first == pixels(size,4,1),"restoring the camera or light must reproduce sample one")
    end
    local final = pixels(8,4,512)
    assert(final == pixels(8,4,2),"a converged view must stay fixed at the sample limit")
    if arg[1] then
        local file = assert(io.open(arg[1],"wb"))
        file:write(sixtyFour)
        file:close()
    end
    print(string.format("Cornell Box passed. RMSE %.2f -> %.2f, floor R/G %.1f/%.1f direct and %.1f/%.1f indirect.",
        early,late,dr,dg,r,g))
end
