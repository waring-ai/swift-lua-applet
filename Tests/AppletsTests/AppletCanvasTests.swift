import Metal
import Testing
@testable import Applets

@MainActor
struct AppletCanvasTests {
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func documentedAppletDrawsGeometryOnMetal() async throws {
        let manual = AppletReference.text
        let section = try #require(manual.components(separatedBy: "## Metal canvas").last)
        let example = try #require(section.components(separatedBy: "```lua\n").dropFirst().first)
        let script = try #require(example.components(separatedBy: "\n```").first)
        let folder = try TemporaryFolder()
        let url = try folder.write(script, to: "Applets/Main.lua")
        let session = AppletSession(script: url, files: folder.url)
        defer { session.stop() }
        await session.reload()
        let node = try #require(session.tree)
        #expect(node.kind == .canvas)
        let renderer = try await CanvasRenderer(source: #require(node.string("shader")))
        renderer.vertices = try #require(node.integer("vertices"))

        let color = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 64, height: 64, mipmapped: false
        )
        color.usage = .renderTarget
        color.storageMode = .shared
        let texture = try #require(renderer.device.makeTexture(descriptor: color))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        color.pixelFormat = .depth32Float
        color.storageMode = .private
        let depth = try #require(renderer.device.makeTexture(descriptor: color))
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1

        let command = try #require(renderer.queue.makeCommandBuffer())
        renderer.encode(pass: pass, size: CGSize(width: 64, height: 64), command: command)
        await withCheckedContinuation { continuation in
            command.addCompletedHandler { _ in continuation.resume() }
            command.commit()
        }
        #expect(command.status == .completed)
        var pixel: UInt32 = 0
        texture.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(32, 32, 1, 1), mipmapLevel: 0)
        #expect(pixel & 0x00ffffff != 0)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func reportsInvalidShaderSource() async {
        await #expect(throws: (any Error).self) {
            _ = try await CanvasRenderer(source: "invalid Metal source")
        }
    }

    @Test(arguments: ["0", "4", "65538", "1/0", "'many'"])
    func rejectsInvalidVertexCount(_ count: String) async throws {
        let folder = try TemporaryFolder()
        let url = try folder.write(
            "function render() return ui.canvas{ shader = 'unused', vertices = \(count) } end",
            to: "Applets/Main.lua"
        )
        let session = AppletSession(script: url, files: folder.url)
        defer { session.stop() }
        await session.reload()
        #expect(session.problem != nil)
    }
}
