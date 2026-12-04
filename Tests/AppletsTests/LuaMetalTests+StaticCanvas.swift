import Metal
import Testing
@testable import Applets

extension LuaMetalTests {
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func snapshotsSingleSliceViewsButRejectsTextureArrays() async throws {
        let folder = try TemporaryFolder()
        let array = """
            local array = metal.makeTextureDescriptor{
                type = "2dArray", width = 4, height = 3, arrayLength = 2,
            }
            array:writeRegion(0, 0, 4, 3, string.rep(string.char(0, 0, 255, 255), 12), {slice = 1})
            """
        let path = "Applets/Main.lua"
        let url = try folder.write(array + "\nfunction render() return ui.canvas{texture = array} end", to: path)
        let session = AppletSession(script: url, files: folder.url)
        defer { session.stop() }
        await session.reload()
        #expect(session.problem?.message.contains("requires a single-sample 2D Metal texture") == true)

        _ = try folder.write(array + "\n" + """
            local view = metal.makeTextureView(array, {type = "2d", baseSlice = 1})
            function render() return ui.canvas{texture = view} end
            """, to: path)
        await session.reload()
        try #require(session.problem == nil, "\(session.problem?.message ?? "")")
        let snapshot = try #require(session.tree?.canvasImage)
        #expect(snapshot.width == 4)
        #expect(snapshot.height == 3)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice()?.supportsTextureSampleCount(4) == true))
    func rejectsMultisampleStaticCanvasInput() async throws {
        let folder = try TemporaryFolder()
        let url = try folder.write("""
            local samples = metal.makeRenderTexture(4, 3, "bgra8Unorm", 4)
            function render() return ui.canvas{texture = samples} end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: url, files: folder.url)
        defer { session.stop() }
        await session.reload()
        #expect(session.problem?.message.contains("requires a single-sample 2D Metal texture") == true)
    }
}
