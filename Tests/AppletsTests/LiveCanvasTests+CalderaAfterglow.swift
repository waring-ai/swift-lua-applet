import AppKit
import Metal
import Testing
@testable import Applets

extension LiveCanvasTests {
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func calderaEruptionAnimatesFreezesAndChangesView() async throws {
        let session = try await loadExample(name: "CalderaAfterglow")
        defer { session.stop() }
        try #require(session.node("caldera")?.flag("interactive") == true)
        var drawable = try target(width: 201, height: 139)
        var input = LiveCanvasInput()
        var elapsed = 0.0

        func frame() async throws -> [UInt8] {
            elapsed += 0.1
            let error = await session.drawFrame(
                LiveCanvasFrame(target: drawable, input: input.sample()),
                id: "caldera",
                revision: session.frameRevision,
                elapsed: elapsed
            )
            try #require(error == nil, "\(error ?? "")")
            return try pixels(drawable, width: drawable.width, height: drawable.height)
        }

        let opening = try await frame()
        let moving = try await frame()
        #expect(moving != opening)
        let hotPixels = stride(from: 0, to: opening.count, by: 4).filter {
            opening[$0 + 2] > 210 && Int(opening[$0 + 2]) > Int(opening[$0]) + 75
        }
        #expect(hotPixels.count > 50)

        input.captured = true
        let space = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49
        ))
        input.key(space, down: true)
        let frozen = try await frame()
        input.key(space, down: false)
        let still = try await frame()
        #expect(still == frozen)
        await session.send(AppletEvent(elementID: "vent", name: "tap"))
        let crater = try await frame()
        await session.send(AppletEvent(elementID: "field", name: "tap"))
        let field = try await frame()
        #expect(crater != frozen)
        #expect(field != crater)
        await session.send(AppletEvent(elementID: "overlook", name: "tap"))
        let restored = try await frame()
        #expect(restored == frozen)

        input.position = CGPoint(x: 28, y: 54)
        input.button(0, down: true)
        _ = try await frame()
        input.position = CGPoint(x: 47, y: 51)
        let orbited = try await frame()
        #expect(orbited != restored)
        input.button(0, down: false)
        input.scroll.y = 4
        let zoomed = try await frame()
        #expect(zoomed != orbited)

        // Check a single full-image dispatch above 512 × 512 pixels after resizing.
        drawable = try target(width: 815, height: 401)
        let wide = try await frame()
        for row in [320, 321, 322, 400] {
            let start = row * drawable.width * 4
            let end = start + drawable.width * 4
            #expect(stride(from: start, to: end, by: 4).allSatisfy { wide[$0 + 3] == 255 })
            #expect(stride(from: start, to: end, by: 4).contains { wide[$0 + 2] > 40 })
        }

        await session.send(AppletEvent(elementID: "erupt", name: "tap"))
        let pulse = try await frame()
        let growing = try await frame()
        #expect(pulse != wide)
        #expect(growing != pulse)
    }
}
