import AppKit
import Metal
import Testing
@testable import Applets

extension LiveCanvasTests {
    @Test(.enabled(if: MTLCreateSystemDefaultDevice()?.supportsRaytracing == true))
    func meridianClockAndCameraControlProgressiveExposure() async throws {
        // Reserving nine slots on the large frame makes seven passes an executable upper bound.
        let session = try await loadExample(name: "MeridianObservatory", extra: """
            local noop = metal.makeComputePipelineState("kernel void idle() {}", "idle")
            local original = expose
            expose = function(w, h, ...)
                if w == 1021 and h == 801 then
                    for i = 1, 9 do metal.compute(noop, 1, {}) end
                end
                return original(w, h, ...)
            end
            """)
        defer { session.stop() }
        try #require(session.node("meridian")?.flag("interactive") == true)
        var drawable = try target(width: 144, height: 96)
        var input = LiveCanvasInput()
        var elapsed = 0.0

        func frame() async throws {
            elapsed += 0.1
            let error = await session.drawFrame(
                LiveCanvasFrame(target: drawable, input: input.sample()),
                id: "meridian",
                revision: session.frameRevision,
                elapsed: elapsed
            )
            try #require(error == nil, "\(error ?? "")")
        }

        func image() throws -> [UInt8] {
            try pixels(drawable, width: drawable.width, height: drawable.height)
        }

        try await frame()
        let opening = try image()
        for _ in 0..<18 { try await frame() }
        #expect(try image() != opening)

        input.captured = true
        let space = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49
        ))
        input.key(space, down: true)
        try await frame()
        input.key(space, down: false)
        for _ in 0..<40 { try await frame() }
        let settled = try image()
        try await frame()
        #expect(try image() == settled)

        input.position = CGPoint(x: 28, y: 32)
        input.button(0, down: true)
        try await frame()
        input.position = CGPoint(x: 58, y: 34)
        try await frame()
        #expect(try image() != settled)
        input.button(0, down: false)

        await session.send(AppletEvent(elementID: "gears", name: "tap"))
        try await frame()
        let gears = try image()
        await session.send(AppletEvent(elementID: "globe", name: "tap"))
        try await frame()
        #expect(try image() != gears)
        await session.send(AppletEvent(elementID: "instrument", name: "tap"))

        // Both edges cut through the last 8 × 8 group of a full-image dispatch.
        drawable = try target(width: 1_021, height: 801)
        try await frame()
        let large = try image()
        for y in [0, 255, 256, 511, 512, 767, 768, 800] {
            let red = (0..<drawable.width).map { large[4 * (y * drawable.width + $0) + 2] }
            #expect(red.filter { $0 > 8 }.count > drawable.width / 2)
        }
    }
}
