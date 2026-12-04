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

    private func loadExample(
        name: String = "TwoPass",
        extra: String = "",
        configure: @escaping AppletConfiguration = { _ in }
    ) async throws -> AppletSession {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let example = root.appending(path: "Packages/lua-metal/Examples/\(name).lua")
        let code = try String(contentsOf: example, encoding: .utf8)
        let script = try folder.write(code + "\n" + extra, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url, configure: configure)
        await session.reload()
        try #require(session.problem == nil)
        return session
    }

    private func target(width: Int, height: Int) throws -> MTLTexture {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
        )
        descriptor.usage = .renderTarget
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        return try #require(device.makeTexture(descriptor: descriptor))
    }

    private func pixels(_ texture: MTLTexture, width: Int, height: Int) throws -> [UInt8] {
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
            """) { lua in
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
}
