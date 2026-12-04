import LuaMetal
import LuaSandbox
import Metal
import Testing
@testable import Applets

extension LiveCanvasTests {
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func reactionDiffusionAppletEvolvesOnTheLiveCanvas() async throws {
        let session = try await loadExample(name: "ReactionDiffusion")
        defer { session.stop() }
        let drawable = try target(width: 256, height: 192)
        func draw(at elapsed: Double) async throws -> [UInt8] {
            let error = await session.drawFrame(
                LiveCanvasFrame(target: drawable),
                id: "reaction",
                revision: session.frameRevision,
                elapsed: elapsed
            )
            try #require(error == nil, "\(error ?? "")")
            return try pixels(drawable, width: 256, height: 192)
        }
        let first = try await draw(at: 0)
        let second = try await draw(at: 1.0 / 30)
        #expect(first != second)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func twoDimensionalComputeMatchesCPUAndDiscardsUnsubmittedSteps() throws {
        let width = 17
        let height = 13
        let lua = try LuaState()
        try lua.installModule("metal", open: luaopen_metal)
        let example = try exampleSource(name: "ReactionDiffusion")
        try lua.run(example + """

            local w, h = 17, 13
            local data = string.rep(base, w*h)
            local current = metal.makeComputeTexture(w, h, "rg16Float", data)
            local other = metal.makeComputeTexture(w, h, "rg16Float", data)
            current:writeRegion(16, 11, 1, 1, seed)
            probe = {state = current}
            function validate()
                local normal = metal.makeTexture(w, h, data)
                assert(not pcall(step, w, h, current, current))
                assert(not pcall(step, w, h, current, normal))
                assert(not pcall(step, w + 1, h, current, other))
                assert(not pcall(step, w, h + 1, current, other))
                assert(not pcall(step, w, 0, current, other))
                assert(not pcall(step, w, math.maxinteger, current, other))
                assert(not pcall(metal.compute2D, reaction, w, h, rates, {[0]=current}))
                assert(not pcall(metal.compute2D, reaction, w, h, rates, {[0]=current,[1]=other,[2]=other}))
                assert(not pcall(metal.compute2D, reaction, w, h, {}, {[0]=current,[1]=other}))
                assert(not pcall(metal.renderInto, display, current, function() end))
                assert(not pcall(metal.makeComputeTexture, w, h, "rgba32Float", data))
                assert(not pcall(metal.makeComputeTexture, w, h, "rg16Float", "short"))
                assert(current:readPixels():sub((11*w+16)*4+1, (11*w+17)*4) == seed)
                local bgra = metal.makeComputeTexture(w, h, "bgra8Unorm", data)
                local color = string.char(0, 0, 255, 255)
                local pureA = metal.makeTexture(w, h, string.rep(color, w*h))
                step(w, h, pureA, bgra)
                assert(bgra:readPixels() == string.rep(color, w*h))
            end
            function advancePair()
                step(w, h, current, other)
                step(w, h, other, current)
            end
            function discardPair() advancePair() error("discard reaction steps") end
            function show()
                metal.present(display, function(e)
                    e:setFragmentBytes(0, string.pack("<ff", 1, 1))
                    e:setFragmentTexture(0, current)
                    e:drawPrimitives("triangle", 0, 3)
                end)
            end
            """, name: "reaction diffusion reference")
        try lua.call("validate")
        let current = try #require(lua.withNativeField(in: "probe", key: "state", lm_texture) ?? nil)
        let drawable = try target(width: width, height: height)

        func render(advancing: Bool) throws -> [UInt8] {
            try lua.withNativeState { state in
                let command = try encodeFrame(state, to: drawable) {
                    if advancing { try lua.call("advancePair") }
                    try lua.call("show")
                }
                command.commit()
                command.waitUntilCompleted()
                defer { lm_release_frame(state, command) }
                try #require(command.status == .completed)
            }
            return try pixels(drawable, width: width, height: height)
        }

        let seedImage = try render(advancing: false)
        let advanced = try render(advancing: true)
        #expect(advanced != seedImage)
        let bytes = try pixels(current, width: width, height: height)
        let expected = referenceField(width: width, height: height)
        for i in expected.indices {
            for channel in 0..<2 {
                let offset = i * 4 + channel * 2
                let bits = UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
                let expectedBits = Float16(expected[i][channel]).bitPattern
                // Allow one binary16 rounding step for GPU fused multiply-add.
                #expect(abs(Int(bits) - Int(expectedBits)) <= 1)
            }
        }

        lua.withNativeState { state -> Void in
            #expect(throws: LuaError.self) {
                try encodeFrame(state, to: drawable) { try lua.call("discardPair") }
            }
        }
        #expect(try render(advancing: false) == advanced)
        #expect(try pixels(current, width: width, height: height) == bytes)
    }

    private func referenceField(width: Int, height: Int) -> [SIMD2<Float>] {
        var grid = Array(repeating: SIMD2<Float>(1, 0), count: width * height)
        grid[11 * width + 16] = SIMD2(0.5, 1)
        let feed: Float = 0.029
        let kill: Float = 0.057
        for _ in 0..<2 {
            let last = grid
            for y in 0..<height {
                for x in 0..<width {
                    let i = y * width + x
                    let center = last[i]
                    let horizontal = last[y * width + max(0, x - 1)] + last[y * width + min(width - 1, x + 1)]
                    let vertical = last[max(0, y - 1) * width + x] + last[min(height - 1, y + 1) * width + x]
                    let laplacian = horizontal + vertical - 4 * center
                    let reaction = center.x * center.y * center.y
                    let a = center.x + 0.2 * laplacian.x + feed * (1 - center.x) - reaction
                    let b = center.y + 0.1 * laplacian.y + reaction - (feed + kill) * center.y
                    grid[i] = SIMD2(Float(Float16(min(1, max(0, a)))), Float(Float16(min(1, max(0, b)))))
                }
            }
        }
        return grid
    }
}
