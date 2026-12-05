import Foundation
import LuaMetal
import LuaSandbox
import Metal
import Testing

extension LiveCanvasTests {
    /// Opt in when the GPU is idle. Metal validation changes the cost of the individual passes.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LUA_METAL_CORNELL_BENCHMARK"] == "1"
        && MTLCreateSystemDefaultDevice()?.supportsRaytracing == true))
    func cornellGPUTimeToImageQuality() throws {
        let size = 192
        let drawable = try target(width: size, height: size)
        let applet = try exampleSource(name: "CornellBox")

        func renderer(independentSequence: Bool = false) throws -> LuaState {
            let lua = try LuaState()
            try lua.installModule("metal", open: luaopen_metal)
            // Use an independent deterministic path sequence for the reference image.
            let source = independentSequence
                ? applet.replacingOccurrences(of: "0x9e3779b9u", with: "0x85ebca6bu")
                : applet
            if independentSequence { try #require(source != applet) }
            try lua.run(source + """

                function timedFrame(size, adaptive, settings)
                    metal.present(display, sample(size, size, settings, nil, adaptive))
                end
                """, name: "Cornell benchmark")
            return lua
        }

        func frame(_ lua: LuaState, adaptive: Bool, settings: Int64 = 4) throws -> Double {
            try lua.withNativeState { state in
                let command = try encodeFrame(state, to: drawable) {
                    try lua.call("timedFrame", [.integer(Int64(size)), .bool(adaptive), .integer(settings)])
                }
                defer { lm_release_frame(state, command) }
                command.commit()
                command.waitUntilCompleted()
                try #require(command.status == .completed)
                return (command.gpuEndTime - command.gpuStartTime) * 1_000
            }
        }

        let reference = try renderer(independentSequence: true)
        for _ in 1...512 { _ = try frame(reference, adaptive: false) }
        let expected = try pixels(drawable, width: size, height: size)
        func rmse() throws -> Double {
            let actual = try pixels(drawable, width: size, height: size)
            var sum = 0.0
            for pixel in stride(from: 0, to: actual.count, by: 4) {
                for channel in pixel..<(pixel + 3) {
                    let difference = Double(actual[channel]) - Double(expected[channel])
                    sum += difference * difference
                }
            }
            return sqrt(sum / Double(size * size * 3))
        }

        let renderers = try [renderer(), renderer()]
        let thresholds = [8.0, 6.0]
        for trial in 1...3 {
            var elapsed = [0.0, 0.0]
            var reached = [0, 0]
            for (index, lua) in renderers.enumerated() {
                _ = try frame(lua, adaptive: index == 1, settings: 6)
            }
            for iteration in 1...512 {
                // Alternate order to distribute thermal and clock variation across both paths.
                for index in [(trial + iteration) % 2, (trial + iteration + 1) % 2] {
                    guard reached[index] < thresholds.count else { continue }
                    elapsed[index] += try frame(renderers[index], adaptive: index == 1)
                    let error = try rmse()
                    while reached[index] < thresholds.count && error <= thresholds[reached[index]] {
                        let method = index == 1 ? "adaptive" : "uniform"
                        let milliseconds = String(format: "%.2f", elapsed[index])
                        print("Cornell \(drawable.device.name), \(size)px, trial \(trial), \(method), "
                            + "RMSE <= \(thresholds[reached[index]]), frame \(iteration), GPU \(milliseconds) ms")
                        reached[index] += 1
                    }
                }
                if reached == [thresholds.count, thresholds.count] { break }
            }
            #expect(reached == [thresholds.count, thresholds.count])
            #expect(elapsed.allSatisfy { $0 > 0 })
        }
    }
}
