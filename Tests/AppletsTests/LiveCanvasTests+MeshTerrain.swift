import LuaMetal
import LuaSandbox
import Metal
import Testing
@testable import Applets

nonisolated private let canDrawMeshTerrain: Bool = {
    guard let device = MTLCreateSystemDefaultDevice() else { return false }
    return device.supportsFamily(.metal3) || device.supportsFamily(.apple7)
}()

extension LiveCanvasTests {
    @Test(.enabled(if: canDrawMeshTerrain))
    func meshTerrainMatchesIndexedCoverageAcrossDetailThreshold() throws {
        let lua = try LuaState()
        try lua.installModule("metal", open: luaopen_metal)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fixture = root.appending(path: "Packages/lua-metal/Tests/MeshTerrain.lua")
        let applet = try exampleSource(name: "MountainTerrain")
        try lua.run(applet + "\n" + String(contentsOf: fixture, encoding: .utf8), name: "mesh terrain")
        try lua.call("checkMeshLimits")
        let drawable = try target(width: 96, height: 64)

        func mask(indexed: Bool, eye: Double) throws -> [UInt8] {
            try lua.withNativeState { state in
                let command = try encodeFrame(state, to: drawable) {
                    try lua.call("terrainMask", [.bool(indexed), .number(eye), .bool(true)])
                }
                command.commit()
                command.waitUntilCompleted()
                defer { lm_release_frame(state, command) }
                try #require(command.status == .completed)
            }
            return try pixels(drawable, width: 96, height: 64)
        }

        for eye in [15.0, 17.0] {
            let terrain = try mask(indexed: false, eye: eye)
            #expect(try terrain == mask(indexed: true, eye: eye))
            let west = (32 * 96 + 36) * 4
            let east = (32 * 96 + 60) * 4
            #expect(terrain[west + (eye == 15 ? 2 : 0)] == 255)
            #expect(terrain[east + (eye == 15 ? 0 : 2)] == 255)
        }
    }

    @Test(.enabled(if: canDrawMeshTerrain))
    func mountainAppletFliesAcrossTerrain() async throws {
        let session = try await loadExample(name: "MountainTerrain")
        defer { session.stop() }
        let drawable = try target(width: 192, height: 128)
        func frame(at elapsed: Double) async throws -> [UInt8] {
            let error = await session.drawFrame(
                LiveCanvasFrame(target: drawable),
                id: "mountains",
                revision: session.frameRevision,
                elapsed: elapsed
            )
            try #require(error == nil, "\(error ?? "")")
            return try pixels(drawable, width: 192, height: 128)
        }
        let first = try await frame(at: 0)
        let second = try await frame(at: 4)
        let red = stride(from: 2, to: first.count, by: 4)
        #expect(red.filter { abs(Int(first[$0]) - Int(second[$0])) > 8 }.count > 500)
    }
}
