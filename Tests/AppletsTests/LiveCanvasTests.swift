import AppKit
import LuaMetal
import LuaSandbox
import MetalKit
import os
import SwiftUI
import Testing
@testable import Applets

@MainActor
struct LiveCanvasTests {
    private let folder: TemporaryFolder

    init() throws {
        folder = try TemporaryFolder()
    }

    func exampleSource(name: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let example = root.appending(path: "Packages/lua-metal/Examples/\(name).lua")
        return try String(contentsOf: example, encoding: .utf8)
    }

    func loadExample(
        name: String = "TwoPass",
        extra: String = "",
        configure: @escaping AppletConfiguration = { _, _ in }
    ) async throws -> AppletSession {
        let code = try exampleSource(name: name)
        let script = try folder.write(code + "\n" + extra, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url, configure: configure)
        await session.reload()
        try #require(session.problem == nil, "\(session.problem?.message ?? "")")
        return session
    }

    func target(width: Int, height: Int) throws -> MTLTexture {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
        )
        descriptor.usage = .renderTarget
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        return try #require(device.makeTexture(descriptor: descriptor))
    }

    func pixels(_ texture: MTLTexture, width: Int, height: Int) throws -> [UInt8] {
        // Use a GPU copy into shared storage, including on discrete devices.
        let queue = try #require(texture.device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let rowBytes = (width * 4 + 255) & ~255
        let buffer = try #require(texture.device.makeBuffer(length: rowBytes * height, options: .storageModeShared))
        let copy = try #require(command.makeBlitCommandEncoder())
        copy.copy(
            from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: width, height: height, depth: 1), to: buffer, destinationOffset: 0,
            destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * height
        )
        copy.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        try #require(command.status == .completed)
        let start = buffer.contents().assumingMemoryBound(to: UInt8.self)
        return (0..<height).flatMap { row in
            UnsafeBufferPointer(start: start.advanced(by: row * rowBytes), count: width * 4)
        }
    }

    private func firstPixel(_ texture: MTLTexture) throws -> [UInt8] {
        try pixels(texture, width: 1, height: 1)
    }

    func encodeFrame(
        _ state: OpaquePointer,
        to texture: MTLTexture,
        waitingFor gate: MTLSharedEvent? = nil,
        draw: () throws -> Void
    ) throws -> MTLCommandBuffer {
        let command = try #require(lm_begin_frame(state, texture))
        if let gate { command.encodeWaitForEvent(gate, value: 1) }
        do {
            try draw()
        } catch {
            _ = lm_end_frame(state)
            lm_release_frame(state, command)
            throw error
        }
        let complete = lm_end_frame(state)
        if !complete { lm_release_frame(state, command) }
        try #require(complete)
        return command
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func viewportAndScissorMatchAcrossLiveAndOffscreenPasses() throws {
        let width = 16
        let height = 12
        let lua = try LuaState()
        try lua.installModule("metal", open: luaopen_metal)
        try lua.run("""
            local source = [=[
            #include <metal_stdlib>
            using namespace metal;
            struct Vertex { float4 position [[position]]; float2 uv; };
            vertex Vertex v(uint i [[vertex_id]]) {
                constexpr float2 corners[] = {float2(-1,-1), float2(3,-1), float2(-1,3)};
                float2 p = corners[i];
                return {float4(p, 0, 1), p * float2(0.5, -0.5) + 0.5};
            }
            fragment float4 background() { return float4(1, 0, 1, 1); }
            fragment float4 quadrants(Vertex in [[stage_in]]) {
                return float4(step(0.5, in.uv.x), step(0.5, in.uv.y), 0, 1);
            }
            ]=]
            local solid = metal.makeRenderPipelineState(source, "v", "background")
            local pattern = metal.makeRenderPipelineState(source, "v", "quadrants")
            local function draw(e) e:drawPrimitives("triangle", 0, 3) end
            local escaped
            local function drawPanel(e)
                escaped = e
                e:setViewport(5.75, 1.75, 8, 6)
                e:setScissorRect(16, 12, 0, 0)
                e:setRenderPipelineState(pattern)
                draw(e)
                e:setScissorRect(7, 2, 5, 4)
                assert(not pcall(e.setViewport, e, 0/0, 0, 2, 2))
                assert(not pcall(e.setViewport, e, 0, 0, math.huge, 2))
                assert(not pcall(e.setViewport, e, 15, 0, 2, 2))
                assert(not pcall(e.setScissorRect, e, 0.5, 0, 1, 1))
                assert(not pcall(e.setScissorRect, e, -1, 0, 1, 1))
                assert(not pcall(e.setScissorRect, e, 0, 1, 1, math.maxinteger))
                draw(e)
            end
            scene = {image = metal.render(solid, 16, 12, draw)}
            function offscreen(panel)
                metal.renderInto(panel and solid or pattern, scene.image, panel and drawPanel or draw, "load")
            end
            function live(panel)
                metal.present(panel and solid or pattern, function(e)
                    draw(e)
                    if panel then drawPanel(e) end
                end)
            end
            function checkExpired()
                assert(not pcall(escaped.setViewport, escaped, 0, 0, 1, 1))
                assert(not pcall(escaped.setScissorRect, escaped, 0, 0, 1, 1))
            end
            """, name: "viewport and scissor")

        let drawable = try target(width: width, height: height)
        let offscreen = try #require(lua.withNativeField(in: "scene", key: "image", lm_texture) ?? nil)
        for panel in [true, false] {
            try lua.call("offscreen", [.bool(panel)])
            try lua.withNativeState { state in
                let command = try encodeFrame(state, to: drawable) { try lua.call("live", [.bool(panel)]) }
                command.commit()
                command.waitUntilCompleted()
                defer { lm_release_frame(state, command) }
                try #require(command.status == .completed)
            }
            var expected: [UInt8] = []
            // Pixel centers first cross the panel's quadrant boundaries at (10.5, 5.5).
            let midX = panel ? 10 : width / 2
            let midY = panel ? 5 : height / 2
            for y in 0..<height {
                for x in 0..<width {
                    if panel && (!(7..<12).contains(x) || !(2..<6).contains(y)) {
                        expected += [255, 0, 255, 255]
                    } else {
                        expected += [0, y >= midY ? 255 : 0, x >= midX ? 255 : 0, 255]
                    }
                }
            }
            #expect(try pixels(offscreen, width: width, height: height) == expected)
            #expect(try pixels(drawable, width: width, height: height) == expected)
        }
        try lua.call("checkExpired")
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func atlasRegionChangesOnlyInTheFrameThatUploadsIt() throws {
        let width = 8, height = 5
        let before = try target(width: width, height: height)
        let after = try target(width: width, height: height)
        let lua = try LuaState()
        try lua.installModule("metal", open: luaopen_metal)
        try lua.run("""
            local source = [=[
            #include <metal_stdlib>
            using namespace metal;
            vertex float4 v(uint i [[vertex_id]]) {
                constexpr float2 p[] = {float2(-1,-1), float2(3,-1), float2(-1,3)};
                return float4(p[i], 0, 1);
            }
            fragment float4 f(float4 p [[position]], texture2d<float, access::read> atlas [[texture(0)]]) {
                return atlas.read(uint2(p.xy));
            }
            ]=]
            local pipeline = metal.makeRenderPipelineState(source, "v", "f")
            local original = {}
            for i = 0, 39 do original[#original + 1] = string.char(i, 2*i, 3*i, 255) end
            local atlas = metal.makeTexture(8, 5, table.concat(original))
            function presentAtlas()
                metal.present(pipeline, function(e)
                    e:setFragmentTexture(0, atlas)
                    e:drawPrimitives("triangle", 0, 3)
                end)
            end
            function patch()
                local rows = {}
                for i = 0, 5 do rows[#rows + 1] = string.char(200+i, 100+i, 50+i, 240+i) end
                atlas:writeRegion(2, 1, 3, 2, table.concat(rows))
            end
            function abortPatch()
                patch()
                error("discard upload")
            end
            """, name: "atlas frame ordering")

        let gate = try #require(before.device.makeSharedEvent())
        try lua.withNativeState { state in
            #expect(throws: LuaError.self) {
                try encodeFrame(state, to: before) { try lua.call("abortPatch") }
            }
            let first = try encodeFrame(state, to: before, waitingFor: gate) { try lua.call("presentAtlas") }
            first.commit()
            defer {
                gate.signaledValue = 1
                first.waitUntilCompleted()
                lm_release_frame(state, first)
            }
            let second = try encodeFrame(state, to: after) {
                try lua.call("patch")
                try lua.call("presentAtlas")
            }
            second.commit()
            defer { lm_release_frame(state, second) }
            #expect(first.status != .completed)
            gate.signaledValue = 1
            second.waitUntilCompleted()
            first.waitUntilCompleted()
            try #require(first.status == .completed && second.status == .completed)
        }

        let original = (0..<UInt8(width * height)).flatMap { i -> [UInt8] in [i, 2 * i, 3 * i, 255] }
        var patched = original
        for i in UInt8(0)..<6 {
            let offset = 4 * ((1 + Int(i / 3)) * width + 2 + Int(i % 3))
            patched.replaceSubrange(offset..<offset + 4, with: [200 + i, 100 + i, 50 + i, 240 + i])
        }
        #expect(try pixels(before, width: width, height: height) == original)
        #expect(try pixels(after, width: width, height: height) == patched)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func partialWriteChangesOnlyOneCubeWhileAnEarlierFrameIsInFlight() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let example = try String(
            contentsOf: root.appending(path: "Packages/lua-metal/Examples/InstancedCubes.lua"),
            encoding: .utf8
        )
        let lua = try LuaState()
        try lua.installModule("metal", open: luaopen_metal)
        try lua.run(example + "\n" + """
            local frame = {width = 200, height = 200, elapsed = 0}
            function original() drawGrid(frame, false) end
            function updated() drawGrid(frame, true) end
            function reference(accent)
                metal.present(pipeline, function(e)
                    bindScene(e, frame)
                    for i, record in ipairs(records) do
                        if accent and i == 46 then
                            record = record:sub(1, 8) .. string.pack("<fff", 1, 0.9, 0.15)
                        end
                        e:setVertexBytes(1, record)
                        e:drawIndexedPrimitives("triangle", 36, "uint16", elements)
                    end
                end)
            end
            """, name: "mutable grid")

        let before = try target(width: 200, height: 200)
        let after = try target(width: 200, height: 200)
        let expected = try target(width: 200, height: 200)
        let gate = try #require(before.device.makeSharedEvent())
        try lua.withNativeState { state in
            var submitted: [MTLCommandBuffer] = []
            defer {
                gate.signaledValue = 1
                for command in submitted {
                    command.waitUntilCompleted()
                    lm_release_frame(state, command)
                }
            }

            @MainActor func submit(
                _ name: String,
                to texture: MTLTexture,
                arguments: [LuaValue] = [],
                gated: Bool = false
            ) throws -> MTLCommandBuffer {
                let command = try encodeFrame(state, to: texture, waitingFor: gated ? gate : nil) {
                    try lua.call(name, arguments)
                }
                command.commit()
                submitted.append(command)
                return command
            }

            @MainActor func referencePixels(accent: Bool) throws -> [UInt8] {
                let command = try submit("reference", to: expected, arguments: [.bool(accent)])
                command.waitUntilCompleted()
                try #require(command.status == .completed)
                return try pixels(expected, width: 200, height: 200)
            }

            let original = try referencePixels(accent: false)
            let recolored = try referencePixels(accent: true)
            let first = try submit("original", to: before, gated: true)
            let second = try submit("updated", to: after)
            try #require(first.status != .completed)
            gate.signaledValue = 1
            second.waitUntilCompleted()
            try #require(first.status == .completed && second.status == .completed)
            #expect(try pixels(before, width: 200, height: 200).elementsEqual(original))
            #expect(try pixels(after, width: 200, height: 200).elementsEqual(recolored))
            let center = 4 * (90 * 200 + 110)
            #expect(original[center..<center + 3] != recolored[center..<center + 3])
        }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func oneInstancedDrawMatchesOneHundredIndividualCubes() async throws {
        let grid = try await loadExample(name: "InstancedCubes")
        defer { grid.stop() }
        let reference = try await loadExample(name: "InstancedCubes", extra: """
            function render()
                return ui.canvas{ id = "grid", on_frame = function(frame)
                    metal.present(pipeline, function(e)
                        bindScene(e, frame)
                        for row = 0, 9 do
                            for column = 0, 9 do
                                e:setVertexBytes(1, instanceRecord(row, column))
                                e:drawIndexedPrimitives("triangle", 36, "uint16", elements)
                            end
                        end
                    end)
                end }
            end
            """)
        defer { reference.stop() }
        let size = 200
        func renderPixels(_ session: AppletSession) async throws -> [UInt8] {
            let texture = try target(width: size, height: size)
            let error = await session.drawFrame(
                LiveCanvasFrame(target: texture),
                id: "grid",
                revision: session.frameRevision,
                elapsed: 0
            )
            try #require(error == nil)
            return try pixels(texture, width: size, height: size)
        }

        let actual = try await renderPixels(grid)
        let expected = try await renderPixels(reference)
        #expect(actual.elementsEqual(expected))
        var colors = Set<[UInt8]>()
        for row in 0..<10 {
            for column in 0..<10 {
                let center = ((row * 20 + 10) * size + column * 20 + 10) * 4
                colors.insert(Array(actual[center..<center + 3]))
            }
        }
        #expect(colors.count == 100)
        #expect(!colors.contains([0, 0, 0]))
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func validatesInstanceRecordsAndChargesAllInstancesToThePass() async throws {
        let session = try await loadExample(name: "InstancedCubes", extra: """
            local function rejects(message, fn)
                local ok, err = pcall(fn)
                assert(not ok and tostring(err):find(message, 1, true), tostring(err))
            end
            local attr = {format = "float"}
            local stream = {stride = 4, slot = 0, attributes = {attr}}
            rejects("distinct buffer slots", function()
                metal.makeRenderPipelineState(source, "project", "surface", {vertexLayout = stream, instanceLayout = stream})
            end)
            rejects("at most 8", function()
                local many = {stride = 4, slot = 1, attributes = {attr, attr, attr, attr, attr, attr, attr, attr}}
                metal.makeRenderPipelineState(source, "project", "surface", {vertexLayout = stream, instanceLayout = many})
            end)
            local target = metal.makeTexture(96, 96, string.rep(string.char(0), 96 * 96 * 4))
            local pair = instanceRecord(4, 4) .. instanceRecord(4, 5)
            local padded = metal.makeBuffer(string.rep("x", 256) .. pair)
            local function triangles(indexed)
                return metal.renderInto(pipeline, target, function(e)
                    bindScene(e, {elapsed = 0, width = 96, height = 96})
                    e:setVertexBuffer(1, padded, 256)
                    local function draw(count)
                        if indexed then e:drawIndexedPrimitives("triangle", 3, "uint16", elements, nil, count)
                        else e:drawPrimitives("triangle", 0, 3, count) end
                    end
                    rejects("instance layout data", function() draw(3) end)
                    rejects("instance count", function() draw(0) end)
                    rejects("instance count", function() draw(-1) end)
                    rejects("draw limit", function() draw(math.maxinteger) end)
                    draw(2)
                end, "clear"):readPixels()
            end
            local nonIndexed = triangles(false)
            assert(nonIndexed == triangles(true))
            local function hasColor(x0, x1)
                for y = 0, 95 do
                    for x = x0, x1 do
                        if nonIndexed:byte(1 + 4 * (96 * y + x)) > 0 then return true end
                    end
                end
            end
            assert(hasColor(0, 47) and hasColor(48, 95))

            local simple = [=[
            #include <metal_stdlib>
            using namespace metal;
            vertex float4 v(uint i [[instance_id]]) { return float4(float(i & 1), 0, 0, 1); }
            fragment float4 f() { return 1; }
            ]=]
            local flat = metal.makeRenderPipelineState(simple, "v", "f")
            metal.render(flat, 1, 1, function(e)
                e:drawPrimitives("triangle", 0, 4, 32768)
                rejects("draw limit", function() e:drawIndexedPrimitives("triangle", 4, "uint16", elements, 0, 32769) end)
                e:drawIndexedPrimitives("triangle", 4, "uint16", elements, 0, 32768)
                rejects("draw limit", function() e:drawPrimitives("triangle", 0, 3) end)
            end)
            """)
        session.stop()
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func cubesWithDifferentShadersKeepTheirVisibleFacesWhenDrawOrderReverses() async throws {
        let session = try await loadExample(name: "IndexedCubes")
        defer { session.stop() }
        let texture = try target(width: 96, height: 96)

        func draw(_ elapsed: Double) async throws -> [UInt8] {
            let error = await session.drawFrame(
                LiveCanvasFrame(target: texture),
                id: "cubes",
                revision: session.frameRevision,
                elapsed: elapsed
            )
            try #require(error == nil)
            return try pixels(texture, width: texture.width, height: texture.height)
        }

        let forward = try await draw(0)
        let reverse = try await draw(1)
        #expect(forward == reverse)
        var coral = Set<UInt8>()
        var teal = Set<UInt8>()
        for i in stride(from: 0, to: forward.count, by: 4) {
            let blue = forward[i]
            let red = forward[i + 2]
            if red > blue { coral.insert(red) }
            if blue > red { teal.insert(blue) }
        }
        // Check that both the coral checkerboard and the teal stripes contribute shaded faces.
        #expect(coral.count > 3)
        #expect(teal.count > 3)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func animatesTwoPassesAtDrawableSizeWithoutRebuildingTheTree() async throws {
        let session = try await loadExample(extra: """
            local builds = 0
            function render()
                builds = builds + 1
                return ui.canvas{ id = "sprite", on_frame = function(frame)
                    assert(builds == 1)
                    if frame.elapsed == 0 then assert(frame.width == 16 and frame.height == 8)
                    else assert(frame.width == 24 and frame.height == 12) end
                    drawFrame(frame)
                end }
            end
            """)
        defer { session.stop() }
        let runtime = try #require(session.runtime)
        let revision = session.frameRevision
        let first = try target(width: 16, height: 8)
        let resized = try target(width: 24, height: 12)
        let firstError = await runtime.drawFrame(LiveCanvasFrame(target: first), id: "sprite", revision: revision, elapsed: 0)
        #expect(firstError == nil)
        #expect(try firstPixel(first) == [127, 128, 0, 255])
        let nextFrame = LiveCanvasFrame(target: resized)
        let nextError = await runtime.drawFrame(nextFrame, id: "sprite", revision: revision, elapsed: .pi)
        #expect(nextError == nil)
        #expect(try firstPixel(resized) == [127, 0, 128, 255])
        #expect(session.frameRevision == revision)
        #expect(session.tree?.canvasImage == nil)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func simultaneousSurfacesEachGetAFrame() async throws {
        let session = try await loadExample()
        defer { session.stop() }
        let targets = try (0..<5).map { _ in try target(width: 8, height: 8) }
        let jobs = targets.map { texture in
            Task {
                await session.drawFrame(
                    LiveCanvasFrame(target: texture), id: "sprite", revision: session.frameRevision, elapsed: 0
                )
            }
        }
        for job in jobs {
            #expect(await job.value == nil)
        }
        for texture in targets {
            #expect(try firstPixel(texture) == [127, 128, 0, 255])
        }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil && NSScreen.main != nil))
    func metalKitDrivesTheHostedAppletAcrossAResize() async throws {
        let sizes = OSAllocatedUnfairLock(initialState: [Int]())
        let session = try await loadExample(extra: """
            function render()
                return ui.canvas{ id = "sprite", on_frame = function(frame)
                    drawFrame(frame)
                    observed(frame.width)
                end }
            end
            """) { lua, _ in
                lua.register("observed") { arguments in
                    if let width = arguments.first?.doubleValue {
                        sizes.withLock { $0.append(Int(width)) }
                    }
                    return []
                }
            }
        defer { session.stop() }
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 240, height: 260),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let hosting = NSHostingView(rootView: AppletView(session: session))
        window.contentView = hosting
        window.orderBack(nil)

        func metalView(in parent: NSView) -> MTKView? {
            if let surface = parent as? MTKView { return surface }
            return parent.subviews.lazy.compactMap { metalView(in: $0) }.first
        }

        func waitForFrames() async throws -> Int {
            let deadline = ContinuousClock.now + .seconds(4)
            while ContinuousClock.now < deadline {
                hosting.layoutSubtreeIfNeeded()
                // An offscreen test window can be occluded. Drive its actual drawable on a test tick.
                if let surface = metalView(in: hosting) {
                    surface.draw()
                    let width = Int(surface.drawableSize.width)
                    if width > 0, sizes.withLock({ $0.filter { $0 == width }.count >= 2 }) { return width }
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw LuaError(kind: .host, message: "The hosted Metal view did not complete two drawable frames.")
        }

        let first = try await waitForFrames()
        sizes.withLock { $0.removeAll() }
        window.setContentSize(NSSize(width: 360, height: 260))
        let resized = try await waitForFrames()
        #expect(resized > first)
        #expect(session.frameRevision == 1)
        let surface = try #require(metalView(in: hosting))
        session.stop()
        let deadline = ContinuousClock.now + .seconds(2)
        while surface.delegate != nil && ContinuousClock.now < deadline {
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(surface.isPaused)
        #expect(surface.delegate == nil)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func discardsFailedFramesAndRetiresStaleCallbacks() async throws {
        let session = try await loadExample(extra: """
            function render()
                return ui.canvas{ id = "sprite", on_frame = function(frame)
                    if frame.elapsed == 0 then
                        assert(composite:readPixels())
                    elseif frame.elapsed == 1 then
                        compose()
                        assert(not pcall(metal.present, filter, function() error("aborted") end))
                    elseif frame.elapsed == 2 then
                        drawFrame(frame)
                        error("after final pass")
                    elseif frame.elapsed == 3 then
                        assert(false, "stale frame ran")
                    else
                        drawFrame(frame)
                    end
                end }
            end
            """)
        defer { session.stop() }
        let runtime = try #require(session.runtime)
        let revision = session.frameRevision
        let texture = try target(width: 8, height: 8)
        let initial = [UInt8](repeating: 53, count: 8 * 8 * 4)
        texture.replace(region: MTLRegionMake2D(0, 0, 8, 8), mipmapLevel: 0, withBytes: initial, bytesPerRow: 32)
        func draw(_ time: Double) async -> String? {
            await runtime.drawFrame(LiveCanvasFrame(target: texture), id: "sprite", revision: revision, elapsed: time)
        }
        #expect(await draw(0)?.contains("completed frame") == true)
        #expect(await draw(1)?.contains("successful passes") == true)
        #expect(await draw(2)?.contains("after final pass") == true)
        #expect(try firstPixel(texture) == [53, 53, 53, 53])
        #expect(await draw(.pi) == nil)
        #expect(try firstPixel(texture) == [127, 0, 128, 255])
        await session.send(nil)
        #expect(session.frameRevision != revision)
        #expect(await draw(3) == nil)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice()?.supportsRaytracing == true))
    func prismSanctuaryRendersLiveAndRespondsToControls() async throws {
        let session = try await loadExample(name: "PrismSanctuary")
        defer { session.stop() }

        let snapshotDir = ProcessInfo.processInfo.environment["PRISM_SANCTUARY_SNAPSHOT_DIR"]
        let width = snapshotDir != nil ? 960 : 512
        let height = snapshotDir != nil ? 600 : 320
        let drawable = try target(width: width, height: height)

        func draw(elapsed: Double, input: LuaValue = .nil) async throws {
            let error = await session.drawFrame(
                LiveCanvasFrame(target: drawable, input: input),
                id: "prism-sanctuary",
                revision: session.frameRevision,
                elapsed: elapsed
            )
            #expect(error == nil, "\(error ?? "")")
        }

        func saveSnapshot(_ name: String) throws {
            guard let dir = snapshotDir else { return }
            let raw = try pixels(drawable, width: width, height: height)
            let data = Data(raw)
            let provider = CGDataProvider(data: data as CFData)!
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
            guard let cgImage = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: colorSpace, bitmapInfo: bitmapInfo,
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
            ) else { return }
            let rep = NSBitmapImageRep(cgImage: cgImage)
            guard let png = rep.representation(using: .png, properties: [:]) else { return }
            let url = URL(fileURLWithPath: dir).appending(path: "\(name).png")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: url)
        }

        // Opening Atrium Vista at t = 0.0 and evolving to t = 1.2.
        try await draw(elapsed: 0.0)
        let firstPixels = try pixels(drawable, width: width, height: height)
        for step in 1...6 {
            try await draw(elapsed: Double(step) * 0.2)
        }
        let evolvedPixels = try pixels(drawable, width: width, height: height)
        #expect(evolvedPixels != firstPixels)
        try saveSnapshot("atrium_vista")

        // Verify non-trivial color variance (not black or uniform).
        var minLuma = 999
        var maxLuma = 0
        for i in stride(from: 0, to: evolvedPixels.count, by: 16) {
            let luma = Int(evolvedPixels[i]) + Int(evolvedPixels[i + 1]) + Int(evolvedPixels[i + 2])
            if luma < minLuma { minLuma = luma }
            if luma > maxLuma { maxLuma = luma }
        }
        #expect(maxLuma - minLuma > 250)

        // Tap Drop Wave and switch through all camera presets.
        await session.send(AppletEvent(elementID: "wave", name: "tap"))
        for step in 1...4 {
            try await draw(elapsed: 1.2 + Double(step) * 0.05)
        }

        await session.send(AppletEvent(elementID: "prism", name: "tap"))
        try await draw(elapsed: 1.45)
        let prismPixels = try pixels(drawable, width: width, height: height)
        #expect(prismPixels != evolvedPixels)
        try saveSnapshot("crystal_prism")

        await session.send(AppletEvent(elementID: "basin", name: "tap"))
        try await draw(elapsed: 1.50)
        let basinPixels = try pixels(drawable, width: width, height: height)
        #expect(basinPixels != prismPixels)
        try saveSnapshot("caustic_basin")

        await session.send(AppletEvent(elementID: "waterline", name: "tap"))
        try await draw(elapsed: 1.55)
        let waterlinePixels = try pixels(drawable, width: width, height: height)
        #expect(waterlinePixels != basinPixels)
        try saveSnapshot("waterline")

        // Return to Atrium Vista, pause with Space, and refine 16 Halton samples.
        await session.send(AppletEvent(elementID: "vista", name: "tap"))
        let emptyFlags = LuaValue.table(LuaTable(fields: [:]))
        let spacePressed = LuaValue.table(LuaTable(fields: ["space": .bool(true)]))
        let spaceTap = LuaValue.table(LuaTable(fields: [
            "captured": .bool(true),
            "x": .number(Double(width) * 0.5), "y": .number(Double(height) * 0.5),
            "scrollX": .number(0), "scrollY": .number(0),
            "shift": .bool(false), "control": .bool(false), "option": .bool(false), "command": .bool(false),
            "buttons": .table(LuaTable(fields: ["down": emptyFlags, "pressed": emptyFlags, "released": emptyFlags])),
            "keys": .table(LuaTable(fields: ["down": spacePressed, "pressed": spacePressed, "released": emptyFlags])),
        ]))
        try await draw(elapsed: 1.60, input: spaceTap)
        for _ in 0..<15 {
            try await draw(elapsed: 1.65)
        }
        try saveSnapshot("atrium_refined")
    }
}
