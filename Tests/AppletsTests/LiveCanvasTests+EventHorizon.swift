import AppKit
import LuaSandbox
import Metal
import Testing
@testable import Applets

extension LiveCanvasTests {
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func eventHorizonRendersAcrossPresetsAndInteractiveControls() async throws {
        let session = try await loadExample(name: "EventHorizon")
        defer { session.stop() }

        let width = 960
        let height = 600
        let drawable = try target(width: width, height: height)

        func draw(elapsed: Double, input: LuaValue = .nil) async throws {
            let error = await session.drawFrame(
                LiveCanvasFrame(target: drawable, input: input),
                id: "event-horizon",
                revision: session.frameRevision,
                elapsed: elapsed
            )
            #expect(error == nil, "\(error ?? "")")
        }

        func savePreview(_ name: String) throws {
            guard let dir = ProcessInfo.processInfo.environment["EVENT_HORIZON_PREVIEW_DIR"] else { return }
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

        // Advance a few live frames on the opening Edge-On view.
        for step in 0..<5 {
            try await draw(elapsed: Double(step) / 30.0)
        }
        try savePreview("01_edge_on")

        let edgePixels = try pixels(drawable, width: width, height: height)
        // Upper event-horizon shadow region (above the foreground disk plane) should be deep black,
        // while the surrounding Doppler-beamed accretion disk has luminous emission.
        let shadowY = height / 2 - 35
        let shadowIdx = (shadowY * width + (width / 2)) * 4
        let shadowLuma = Int(edgePixels[shadowIdx]) + Int(edgePixels[shadowIdx + 1]) + Int(edgePixels[shadowIdx + 2])
        #expect(shadowLuma < 140)

        var maxLuma = 0
        for i in stride(from: 0, to: edgePixels.count, by: 16) {
            let luma = Int(edgePixels[i]) + Int(edgePixels[i + 1]) + Int(edgePixels[i + 2])
            if luma > maxLuma { maxLuma = luma }
        }
        #expect(maxLuma > 350)

        // Trigger a Tidal Disruption Event and evolve the MHD disk.
        await session.send(AppletEvent(elementID: "disrupt", name: "tap"))
        for step in 5..<20 {
            try await draw(elapsed: Double(step) / 30.0)
        }
        try savePreview("02_tidal_disruption")

        // Switch through the remaining camera presets.
        await session.send(AppletEvent(elementID: "inclined", name: "tap"))
        try await draw(elapsed: 0.70)
        try savePreview("03_inclined")
        let inclinedPixels = try pixels(drawable, width: width, height: height)
        #expect(inclinedPixels != edgePixels)

        await session.send(AppletEvent(elementID: "polar", name: "tap"))
        try await draw(elapsed: 0.75)
        try savePreview("04_polar")

        await session.send(AppletEvent(elementID: "grazing", name: "tap"))
        try await draw(elapsed: 0.80)
        try savePreview("05_grazing")

        // Pause with Space and verify progressive accumulation runs cleanly.
        let emptyFlags = LuaValue.table(LuaTable(fields: [:]))
        let spacePressed = LuaValue.table(LuaTable(fields: ["space": .bool(true)]))
        let spaceTap = LuaValue.table(LuaTable(fields: [
            "captured": .bool(true),
            "x": .number(480), "y": .number(300),
            "scrollX": .number(0), "scrollY": .number(0),
            "shift": .bool(false), "control": .bool(false), "option": .bool(false), "command": .bool(false),
            "buttons": .table(LuaTable(fields: ["down": emptyFlags, "pressed": emptyFlags, "released": emptyFlags])),
            "keys": .table(LuaTable(fields: ["down": spacePressed, "pressed": spacePressed, "released": emptyFlags])),
        ]))
        try await draw(elapsed: 0.85, input: spaceTap)
        for _ in 0..<4 {
            try await draw(elapsed: 0.90)
        }
        try savePreview("06_paused_accum")
    }
}
