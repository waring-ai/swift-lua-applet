import AppKit
import LuaSandbox
import Metal
import Testing
@testable import Applets

extension LiveCanvasTests {
    @Test(.enabled(if: MTLCreateSystemDefaultDevice()?.supportsRaytracing == true))
    func abyssalBloomDeformsRefitsAndSupersamplesAcrossPresets() async throws {
        let session = try await loadExample(name: "AbyssalBloom")
        defer { session.stop() }
        try #require(session.node("abyssal-bloom")?.flag("interactive") == true)

        var width = 960
        var height = 600
        var drawable = try target(width: width, height: height)
        var input = LiveCanvasInput()
        var elapsed = 0.0

        func frame() async throws -> [UInt8] {
            elapsed += 1.0 / 30.0
            let error = await session.drawFrame(
                LiveCanvasFrame(target: drawable, input: input.sample()),
                id: "abyssal-bloom",
                revision: session.frameRevision,
                elapsed: elapsed
            )
            try #require(error == nil, "\(error ?? "")")
            return try pixels(drawable, width: width, height: height)
        }

        let previewDir = URL(fileURLWithPath: "/tmp/abyssal-bloom-previews")
        let shouldSavePreviews = FileManager.default.fileExists(atPath: previewDir.path)

        func savePreview(_ name: String, raw: [UInt8]) throws {
            guard shouldSavePreviews else { return }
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
            try png.write(to: previewDir.appending(path: "\(name).png"))
        }

        // 1. Opening "Abyssal Sanctuary" live frames should animate and exhibit rich dynamic range.
        let opening = try await frame()
        var latest = opening
        for _ in 0..<4 {
            latest = try await frame()
        }
        #expect(latest != opening)
        try savePreview("01_sanctuary", raw: latest)

        var minLuma = 999
        var maxLuma = 0
        for i in stride(from: 0, to: latest.count, by: 16) {
            let luma = Int(latest[i]) + Int(latest[i + 1]) + Int(latest[i + 2])
            if luma < minLuma { minLuma = luma }
            if luma > maxLuma { maxLuma = luma }
        }
        #expect(minLuma < 90)
        #expect(maxLuma > 380)

        // 2. Trigger Bioluminescence shockwave and advance several live frames.
        await session.send(AppletEvent(elementID: "pulse", name: "tap"))
        var pulsed = latest
        for _ in 0..<8 {
            pulsed = try await frame()
        }
        #expect(pulsed != latest)
        try savePreview("02_biolum_pulse", raw: pulsed)

        // 3. Switch across all camera presets and verify distinct valid imagery.
        await session.send(AppletEvent(elementID: "crown", name: "tap"))
        let crown = try await frame()
        #expect(crown != pulsed)
        try savePreview("03_crown_macro", raw: crown)

        await session.send(AppletEvent(elementID: "vents", name: "tap"))
        let vents = try await frame()
        #expect(vents != crown)
        try savePreview("04_hydrothermal_spires", raw: vents)

        await session.send(AppletEvent(elementID: "canopy", name: "tap"))
        let canopy = try await frame()
        #expect(canopy != vents)
        try savePreview("05_subumbrella_canopy", raw: canopy)

        // 4. Return to Sanctuary, adjust sliders, test mouse drag orbit & scroll zoom.
        await session.send(AppletEvent(elementID: "sanctuary", name: "tap"))
        await session.send(AppletEvent(elementID: "biolum", name: "change", value: .number(1.20)))
        await session.send(AppletEvent(elementID: "iridescence", name: "change", value: .number(1.25)))
        let boosted = try await frame()

        input.captured = true
        input.position = CGPoint(x: 400, y: 300)
        input.button(0, down: true)
        _ = try await frame()
        input.position = CGPoint(x: 480, y: 270)
        let orbited = try await frame()
        #expect(orbited != boosted)
        input.button(0, down: false)

        input.scroll.y = 3
        let zoomed = try await frame()
        #expect(zoomed != orbited)
        input.scroll.y = 0

        // 5. Pause with Space and accumulate 12 Halton-jittered supersampling frames.
        await session.send(AppletEvent(elementID: "sanctuary", name: "tap"))
        let spaceDown = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49
        ))
        input.key(spaceDown, down: true)
        _ = try await frame()
        input.key(spaceDown, down: false)

        var supersampled = zoomed
        for _ in 0..<11 {
            supersampled = try await frame()
        }
        try savePreview("06_supersampled", raw: supersampled)

        // 6. Resize drawable to odd dimensions and confirm full-edge coverage.
        width = 973
        height = 587
        drawable = try target(width: width, height: height)
        let resized = try await frame()
        for row in [0, 293, 586] {
            let start = row * width * 4
            let end = start + width * 4
            #expect(stride(from: start, to: end, by: 4).allSatisfy { resized[$0 + 3] == 255 })
        }
    }
}
