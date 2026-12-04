-- Run from Packages/lua-metal after building the standalone Lua 5.4 module.
metal = require("metal")
ui = {canvas = function(spec) return spec end}
dofile("Examples/ShadowGarden.lua")
local frame = render().on_frame
local size = 180
local function renderAt(elapsed)
    local target
    frame({elapsed = elapsed, width = size, height = size}, function(camera, encode)
        target = metal.render(camera, size, size, encode)
    end)
    return target:readPixels()
end

-- Floor probes on either side of the center cube, in camera coordinates.
local function blue(image, worldX)
    local column = math.floor((1 + worldX/4.5) * size/2)
    local row = math.floor((1 - 0.18/4.5) * size/2)
    return image:byte((row*size + column)*4 + 1)
end
local east = renderAt(0)
local west = renderAt(math.pi/0.6)
assert(blue(east, 1.15) < 65 and blue(east, -1.15) > 110, "expected the shadow east of the cube")
assert(blue(west, 1.15) > 110 and blue(west, -1.15) < 65, "expected the shadow west of the cube")
