import AppKit
import SwiftUI
import Testing
@testable import Applets

@MainActor
struct AppletCanvasHeightTests {
    private static let pane = NSRect(x: 0, y: 0, width: 320, height: 600)

    @Test(arguments: ["canvas", "canvas2d"])
    func fillsTheHeightOfAFixedRoot(kind: String) async throws {
        #expect(try await height(of: kind, settings: "max_height = 'fill'", scrolls: false) == 600)
    }

    @Test(arguments: ["canvas", "canvas2d"])
    func aNumberLimitsTheFill(kind: String) async throws {
        #expect(try await height(of: kind, settings: "max_height = 400", scrolls: false) == 400)
        #expect(try await height(of: kind, settings: "max_height = 100", scrolls: true) == 100)
    }

    @Test(arguments: ["canvas", "canvas2d"])
    func keepsTheDefaultWhenNothingBoundsIt(kind: String) async throws {
        #expect(try await height(of: kind, settings: "", scrolls: false) == 240)
        #expect(try await height(of: kind, settings: "", scrolls: true) == 240)
        #expect(try await height(of: kind, settings: "max_height = 'fill'", scrolls: true) == 240)
    }

    @Test(arguments: ["canvas", "canvas2d"])
    func aFixedHeightWinsOverTheFill(kind: String) async throws {
        let settings = "height = 180, max_height = 'fill'"
        #expect(try await height(of: kind, settings: settings, scrolls: false) == 180)
    }

    // MARK: - Private helpers

    /// The height the canvas is drawn at when it is the only element in the pane.
    private func height(of kind: String, settings: String, scrolls: Bool) async throws -> CGFloat {
        let content = kind == "canvas"
            ? "on_frame = function() end"
            : "view_width = 60, view_height = 600, draw = function(c, w, h) c:rect(0, 0, w, h, {fill = '#FF0000'}) end"
        let session = AppletSession(source: """
            function render()
              return ui.vstack{ scroll = \(scrolls), ui.\(kind){ id = "scene", \(content), \(settings) } }
            end
            """, name: "Height")
        await session.reload()
        defer { session.stop() }
        _ = try #require(session.tree, "\(session.problem?.message ?? "")")
        let hosting = NSHostingView(rootView: AppletView(session: session))
        hosting.frame = Self.pane
        hosting.layoutSubtreeIfNeeded()
        return kind == "canvas" ? try surfaceHeight(in: hosting) : try drawnHeight(in: hosting)
    }

    private func surfaceHeight(in hosting: NSView) throws -> CGFloat {
        func surface(in parent: NSView) -> InteractiveMetalView? {
            if let surface = parent as? InteractiveMetalView { return surface }
            return parent.subviews.lazy.compactMap { surface(in: $0) }.first
        }
        return try #require(surface(in: hosting)).frame.height
    }

    /// A 2D canvas has no view of its own, so this counts the rows its red bar covers. The bar is as tall as
    /// the canvas and centred across it.
    private func drawnHeight(in hosting: NSView) throws -> CGFloat {
        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        let red = (0..<bitmap.pixelsHigh).filter { row in
            guard let color = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: row) else { return false }
            return color.redComponent > 0.8 && color.greenComponent < 0.3 && color.alphaComponent > 0.9
        }
        return (CGFloat(red.count) * hosting.bounds.height / CGFloat(bitmap.pixelsHigh)).rounded()
    }
}
