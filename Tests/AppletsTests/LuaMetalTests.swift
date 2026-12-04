import CoreGraphics
import LuaMetal
import LuaSandbox
import Metal
import Testing
@testable import Applets

@MainActor
struct LuaMetalTests {
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func writesTextureRegionsOffscreenAndRejectsInvalidUpdatesAtomically() throws {
        let lua = try LuaState()
        try lua.installModule("metal", open: luaopen_metal)
        try lua.run("""
            local source = [=[
            #include <metal_stdlib>
            using namespace metal;
            vertex float4 v(uint i [[vertex_id]]) { return float4(0); }
            fragment float4 f() { return float4(1); }
            ]=]
            local pipeline = metal.makeRenderPipelineState(source, "v", "f")
            local image = metal.render(pipeline, 5, 3, function() end)
            local original = image:readPixels()
            local patch = string.char(2, 4, 8, 16, 32, 64, 128, 255)
            image:writeRegion(3, 2, 2, 1, patch)
            local expected = original:sub(1, -9) .. patch
            assert(image:readPixels() == expected)

            local function rejects(message, ...)
                local ok, err = pcall(image.writeRegion, image, ...)
                assert(not ok and tostring(err):find(message, 1, true), tostring(err))
            end
            rejects("bounds", -1, 0, 1, 1, "abcd")
            rejects("bounds", 3, 2, 3, 1, string.rep("a", 12))
            rejects("bounds", 3, 2, 1, 2, patch)
            rejects("bounds", 0, math.maxinteger, 1, 1, "abcd")
            rejects("dimension", 0, 0, 0, 1, "")
            rejects("packed BGRA", 0, 0, 1, 1, "abc")
            rejects("packed BGRA", 0, 0, 1, 1, "abcde")
            rejects("string", 0, 0, 1, 1, 1234)
            metal.renderInto(pipeline, image, function()
                rejects("between Metal render passes", 0, 0, 1, 1, "abcd")
            end)

            local buffers = {}
            local chunk = string.rep("x", 4 << 20)
            for i = 1, 8 do buffers[i] = metal.makeBuffer(chunk) end
            rejects("buffer limit", 0, 0, 1, 1, "abcd")
            assert(image:readPixels() == expected)
            buffers[8] = nil
            image:writeRegion(0, 0, 1, 1, "abcd")
            assert(image:readPixels() == "abcd" .. expected:sub(5))
            """, name: "texture region bounds and staging budget")
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func writesPreserveExistingBindingsAndRespectTheBufferBudget() throws {
        let lua = try LuaState()
        try lua.installModule("metal", open: luaopen_metal)
        try lua.run("""
            local source = [=[
            #include <metal_stdlib>
            using namespace metal;
            struct V { float2 p [[attribute(0)]]; };
            vertex float4 v(V in [[stage_in]]) { return float4(in.p, 0, 1); }
            fragment float4 f(constant uchar4& rgba [[buffer(0)]]) { return float4(rgba) / 255; }
            ]=]
            local pipeline = metal.makeRenderPipelineState(source, "v", "f", {
                vertexLayout = {stride = 8, attributes = {{format = "float2"}}}
            })
            local mesh = string.pack("<ffffff", -1, -1, 3, -1, -1, 3)
            local indices = metal.makeBuffer(string.pack("<I2I2I2", 0, 1, 2))
            local color = metal.makeBuffer(string.char(255, 0, 0, 255))
            local function rejects(message, fn)
                local ok, err = pcall(fn)
                assert(not ok and tostring(err):find(message, 1, true), tostring(err))
            end
            local function bind(e)
                e:setVertexBytes(0, mesh)
                e:setFragmentBuffer(0, color)
            end
            local function draw(e) e:drawIndexedPrimitives("triangle", 3, "uint16", indices) end
            local function pixel(fn) return metal.render(pipeline, 1, 1, fn):readPixels() end

            color:write(4, "")
            rejects("bounds", function() color:write(5, "") end)
            rejects("bounds", function() color:write(-1, "x") end)
            rejects("bounds", function() color:write(math.maxinteger, "x") end)
            rejects("bounds", function() color:write(3, "xy") end)
            rejects("string", function() color:write(0, 123) end)
            local first = pixel(function(e)
                bind(e)
                color:write(1, string.char(200, 80))
                draw(e)
                indices:write(4, string.pack("<I2", 8))
                rejects("vertex index", function() draw(e) end)
            end)
            assert(first == string.char(0, 0, 255, 255))
            indices:write(4, string.pack("<I2", 2))
            assert(pixel(function(e) bind(e) draw(e) end) == string.char(80, 200, 255, 255))

            -- Two small buffers occupy one 4 KiB page each. Fill the rest of the 32 MiB budget.
            local kept = {}
            local chunk = string.rep("x", 4 << 20)
            for i = 1, 7 do kept[i] = metal.makeBuffer(chunk) end
            kept[8] = metal.makeBuffer(chunk:sub(1, #chunk - 8192))
            local function atCapacity(e)
                bind(e)
                bind(e)
                color:write(4, "")
                rejects("buffer limit", function() color:write(1, "y") end)
                draw(e)
            end
            assert(pixel(atCapacity) == string.char(80, 200, 255, 255))
            color:write(1, string.char(123))
            rejects("aborted", function()
                pixel(function(e) atCapacity(e) error("aborted") end)
            end)
            color:write(2, string.char(14))
            assert(pixel(function(e) bind(e) draw(e) end) == string.char(14, 123, 255, 255))
            assert(#kept == 8)
            """, name: "mutable buffer bounds")
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func rendersBoundColorAndRecoversFromAbortedPass() async throws {
        let folder = try TemporaryFolder()
        let url = try folder.write("""
            local source = [=[
            #include <metal_stdlib>
            using namespace metal;
            vertex float4 v(uint i [[vertex_id]]) {
                constexpr float2 p[] = {float2(-1,-1), float2(3,-1), float2(-1,3)};
                return float4(p[i], 0, 1);
            }
            fragment float4 f(float4 position [[position]], constant float4& color [[buffer(1)]]) {
                return position.y < 2 ? color : float4(0, 0, 1, 1);
            }
            ]=]
            local pipeline = metal.makeRenderPipelineState(source, "v", "f")
            local escaped
            assert(not pcall(metal.render, pipeline, 4, 4, function(e)
                escaped = e
                e:drawPrimitives("triangle", 0, 3)
            end))
            assert(not pcall(escaped.drawPrimitives, escaped, "triangle", 0, 3))

            local red = metal.makeBuffer(string.pack("ffff", 1, 0, 0, 1))
            local output = metal.render(pipeline, 4, 4, function(e)
                e:setFragmentBytes(1, string.pack("ffff", 0, 1, 0, 1))
                e:drawPrimitives("triangle", 0, 3)
                e:setFragmentBuffer(1, red)
                e:drawPrimitives("triangle", 0, 3)
            end)
            local top = string.rep(string.char(0, 0, 255, 255), 8)
            local bottom = string.rep(string.char(255, 0, 0, 255), 8)
            assert(output:readPixels() == top .. bottom)
            function render() return ui.canvas{texture = output} end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: url, files: folder.url)
        defer { session.stop() }
        await session.reload()
        #expect(session.problem == nil)
        let image = try #require(session.tree?.canvasImage)
        #expect(image.width == 4 && image.height == 4)
        let context = try #require(CGContext(
            data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 4, height: 4))
        let pixel = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        #expect(pixel[48] < 15 && pixel[50] > 240)
        #expect(pixel[0] > 240 && pixel[1] < 15 && pixel[2] < 15 && pixel[3] == 255)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func blendsAndFiltersUploadedPixelsInTwoPasses() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let example = try String(contentsOf: root.appending(path: "Packages/lua-metal/Examples/TwoPass.lua"),
                                 encoding: .utf8)
        let checks = """
            compose()
            local result = metal.render(filter, 64, 64, function(e) drawFiltered(e, 0) end)
            function render() return ui.canvas{texture = result} end
            local mixed = string.char(127, 0, 128, 255)
            assert(composite:readPixels() == mixed .. blue .. string.char(0, 255, 0, 255, 0, 0, 255, 255))
            local pixels = result:readPixels()
            assert(pixels:sub(1, 4) == string.char(127, 128, 0, 255))
            assert(pixels:sub(-4) == string.char(0, 255, 0, 255))
            local b, g = pixels:byte(32 * 4 + 1, 32 * 4 + 2)
            assert(b > 127 and b < 255 and g > 0 and g < 128) -- linear interpolation

            local function rejects(expected, fn)
                local ok, err = pcall(fn)
                assert(not ok and tostring(err):find(expected, 1, true), tostring(err))
            end
            rejects("packed BGRA", function() metal.makeTexture(2, 2, "short") end)
            rejects("active render target", function()
                metal.renderInto(blend, composite, function(e) e:setFragmentTexture(0, composite) end)
            end)
            rejects("missing Metal shader texture", function()
                metal.renderInto(blend, composite, function(e)
                    e:setFragmentSamplerState(0, nearest)
                    e:drawPrimitives("triangle", 0, 3)
                end)
            end)
            rejects("missing Metal shader sampler", function()
                metal.renderInto(blend, composite, function(e)
                    e:setFragmentTexture(0, sprite)
                    e:drawPrimitives("triangle", 0, 3)
                end)
            end)
            local before = composite:readPixels()
            rejects("cancel", function()
                metal.renderInto(blend, composite, function(e)
                    e:setFragmentTexture(0, sprite)
                    e:setFragmentSamplerState(0, nearest)
                    e:drawPrimitives("triangle", 0, 3)
                    error("cancel")
                end, "clear")
            end)
            assert(composite:readPixels() == before)
            assert(metal.renderInto(blend, composite, function() end, "clear") == composite)
            assert(composite:readPixels() ~= before)
            """
        let folder = try TemporaryFolder()
        let url = try folder.write(example + "\n" + checks, to: "Applets/Main.lua")
        let session = AppletSession(script: url, files: folder.url)
        defer { session.stop() }
        await session.reload()
        #expect(session.problem == nil)
        let image = try #require(session.tree?.canvasImage)
        #expect(image.width == 64 && image.height == 64)
        let context = try #require(CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 64))
        let pixel = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let bottomLeft = 63 * 256
        #expect(pixel[bottomLeft] > 240 && pixel[bottomLeft + 1] < 15 && pixel[bottomLeft + 2] < 15)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func validatesIndexedMeshRangesAndClearsDepthForEachPass() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let example = try String(
            contentsOf: root.appending(path: "Packages/lua-metal/Examples/IndexedCubes.lua"),
            encoding: .utf8
        )
        let checks = """
            local function rejects(expected, fn)
                local ok, err = pcall(fn)
                assert(not ok and tostring(err):find(expected, 1, true), tostring(err))
            end
            local function renderCubes(shaders, reverse)
                local first = reverse and shaders.stripes or shaders.checker
                return metal.render(first, 64, 64, function(e) drawCubes(e, 64, 64, reverse, shaders) end):readPixels()
            end
            local flat = makeMaterials("none")
            assert(renderCubes(flat, true) ~= renderCubes(flat, false))
            assert(renderCubes(materials, true) == renderCubes(materials, false))
            rejects("stride", function()
                metal.makeRenderPipelineState(source, "project", "checkerboard", {vertexLayout = {stride = -4}})
            end)
            rejects("attribute", function()
                metal.makeRenderPipelineState(source, "project", "checkerboard", {
                    vertexLayout = { stride = 4, attributes = {{format = "float3"}} }
                })
            end)

            local shader = [=[
            #include <metal_stdlib>
            using namespace metal;
            struct V { float2 p [[attribute(0)]]; };
            vertex float4 v(V in [[stage_in]]) { return float4(in.p, 0.5, 1); }
            fragment float4 f(constant float4& tint [[buffer(0)]]) { return tint; }
            ]=]
            local pass = metal.makeRenderPipelineState(shader, "v", "f", {
                depth = "less", vertexLayout = {slot = 2, stride = 8, attributes = {{format = "float2"}}}
            })
            local points = metal.makeBuffer(string.pack("ffffff", -1, -1, 3, -1, -1, 3))
            local wide = metal.makeBuffer(string.pack("<I4I4I4I4I4", 77, 2, 0, 1, 99))
            local short = metal.makeBuffer(string.pack("<I2I2I2I2", 99, 2, 0, 1))
            local coral = string.pack("ffff", 0.95, 0.3, 0.2, 1)
            local teal = string.pack("ffff", 0.15, 0.8, 0.85, 1)
            local function paint(e, tint)
                e:setFragmentBytes(0, tint)
                e:setVertexBuffer(2, points)
            end
            local image = metal.render(pass, 4, 4, function(e)
                paint(e, coral)
                e:drawIndexedPrimitives("triangle", 3, "uint32", wide, 4)
                e:setFragmentBytes(0, teal)
                e:drawIndexedPrimitives("triangle", 3, "uint16", short, 2)
            end)
            local first = image:readPixels()
            assert(first:byte(3) > first:byte(1))
            metal.renderInto(pass, image, function(e)
                paint(e, teal)
                e:drawIndexedPrimitives("triangle", 3, "uint16", short, 2)
            end, "load")
            local second = image:readPixels()
            assert(second:byte(1) > second:byte(3))
            local function check(expected, attempt)
                rejects(expected, function()
                    metal.renderInto(pass, image, function(e)
                        paint(e, coral)
                        attempt(e)
                    end)
                end)
                assert(image:readPixels() == second)
            end
            check("alignment", function(e) e:drawIndexedPrimitives("triangle", 3, "uint32", wide, 2) end)
            check("range", function(e) e:drawIndexedPrimitives("triangle", 3, "uint32", wide, 16) end)
            check("range", function(e) e:drawIndexedPrimitives("triangle", 3, "uint32", wide, -4) end)
            check("index count", function(e) e:drawIndexedPrimitives("triangle", 0, "uint32", wide) end)
            check("vertex index", function(e) e:drawIndexedPrimitives("triangle", 3, "uint32", wide) end)
            check("vertex index", function(e) e:drawPrimitives("triangle", 1, 3) end)
            function render() return ui.canvas{texture = image} end
            """
        let folder = try TemporaryFolder()
        let url = try folder.write(example + "\n" + checks, to: "Applets/Main.lua")
        let session = AppletSession(script: url, files: folder.url)
        defer { session.stop() }
        await session.reload()
        #expect(session.problem == nil)
        #expect(session.tree?.canvasImage?.width == 4)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func switchingPipelinesUpdatesDepthComparisonAndValidatesNewBindings() async throws {
        let folder = try TemporaryFolder()
        let url = try folder.write("""
            local source = [=[
            #include <metal_stdlib>
            using namespace metal;
            vertex float4 fullscreen(uint i [[vertex_id]]) {
                constexpr float2 p[] = {float2(-1,-1), float2(3,-1), float2(-1,3)};
                return float4(p[i], 0.5, 1);
            }
            struct Vertex { float2 p [[attribute(0)]]; };
            vertex float4 mesh(Vertex in [[stage_in]]) { return float4(in.p, 0.5, 1); }
            fragment float4 red() { return float4(1, 0, 0, 1); }
            fragment float4 tinted(constant float4& tint [[buffer(3)]]) { return tint; }
            ]=]
            local strict = metal.makeRenderPipelineState(source, "fullscreen", "red", {depth = "less"})
            local equal = metal.makeRenderPipelineState(source, "mesh", "tinted", {
                depth = "lessEqual", vertexLayout = {slot = 2, stride = 8, attributes = {{format = "float2"}}}
            })
            local flat = metal.makeRenderPipelineState(source, "fullscreen", "red")
            local function rejects(message, fn)
                local ok, err = pcall(fn)
                assert(not ok and tostring(err):find(message, 1, true), tostring(err))
            end
            local saved
            local image = metal.render(strict, 2, 2, function(e)
                saved = e
                local function draw() e:drawPrimitives("triangle", 0, 3) end
                rejects("depth attachment", function() e:setRenderPipelineState(flat) end)
                draw()
                e:setRenderPipelineState(equal)
                e:setVertexBytes(2, string.pack("ff", -1, -1))
                rejects("shader buffer at slot 3", draw)
                e:setFragmentBytes(3, string.pack("ffff", 0, 1, 0, 1))
                rejects("vertex index", draw)
                e:setVertexBytes(2, string.pack("ffffff", -1, -1, 3, -1, -1, 3))
                draw() -- Equal depth overwrites red with green.
                e:setRenderPipelineState(strict)
                draw() -- Strict comparison preserves green.
            end)
            rejects("encoder has ended", function() saved:setRenderPipelineState(strict) end)
            local green = string.rep(string.char(0, 255, 0, 255), 4)
            assert(image:readPixels() == green)
            rejects("depth attachment", function()
                metal.renderInto(flat, image, function(e)
                    e:drawPrimitives("triangle", 0, 3)
                    e:setRenderPipelineState(strict)
                end)
            end)
            assert(image:readPixels() == green)
            function render() return ui.canvas{texture = image} end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: url, files: folder.url)
        defer { session.stop() }
        await session.reload()
        try #require(session.problem == nil, "\(session.problem?.message ?? "")")
        #expect(session.tree?.canvasImage?.width == 2)
    }

    @Test
    func rejectsNonTextureCanvasInput() async throws {
        let folder = try TemporaryFolder()
        let url = try folder.write("function render() return ui.canvas{texture = 1} end", to: "Applets/Main.lua")
        let session = AppletSession(script: url, files: folder.url)
        defer { session.stop() }
        await session.reload()
        #expect(session.problem?.message.contains("Expected a Metal texture") == true)
    }
}
