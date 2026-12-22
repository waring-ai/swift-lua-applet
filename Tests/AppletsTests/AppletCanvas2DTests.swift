import AppKit
import SwiftUI
import Testing
@testable import Applets

@MainActor
struct AppletCanvas2DTests {
    @Test func manualExampleRenders() async throws {
        let chapter = try #require(AppletReference.chapters.first { $0.title == "2D canvas" })
        let example = try #require(chapter.text.components(separatedBy: "```lua\n").dropFirst().first)
        let source = try #require(example.components(separatedBy: "\n```").first)
        let session = await load(source)
        defer { session.stop() }
        let node = try #require(session.tree, "\(session.problem?.message ?? "")")
        #expect(node.kind == .canvas2d)
        #expect(node.string("label") == "Rolling hills")
        #expect(node.drawing?.marks.count == 4)
        let view = AppletNodeView(node: node, session: session).frame(width: 320)
        #expect(ImageRenderer(content: view).cgImage?.height == 160)
    }

    @Test func recordsPathsAndSnapshotsStyleAndTransform() async throws {
        let session = await load("""
            function render()
              return ui.canvas2d{ id = "trace", draw = function(c, w, h)
                local style = { fill = {"accent", "#112233", direction = "horizontal"},
                                stroke = "ink", line_width = 3, opacity = 0.6 }
                local path = {{"move", 0, 0}, {"quad", 10, 5, 20, 10},
                              {"curve", 35, 18, 30, 20, 15, 25}, {"line", 1, 25}, {"close"}}
                c:save()
                c:translate(w / 2, h / 2)
                c:rotate(90)
                c:scale(2, 3)
                c:path(path, style)
                c:restore()
                path[1][2], style.fill[1], style.stroke = 100, "bad", "ok"
                c:path(path, style)
                c:text("Orbit", w/2, 20, {size = 18, color = "ink2", anchor = "trailing"})
              end }
            end
            """)
        defer { session.stop() }
        let drawing = try #require(session.tree?.drawing, "\(session.problem?.message ?? "")")
        #expect(drawing.size == CGSize(width: 320, height: 240))
        try #require(drawing.marks.count == 3)
        let first = drawing.marks[0]
        let point = CGPoint(x: 2, y: 3).applying(first.transform)
        #expect(abs(point.x - 151) < 0.0001)
        #expect(abs(point.y - 124) < 0.0001)
        #expect(first.opacity == 0.6)
        #expect(drawing.marks[1].transform == .identity)
        guard case .shape(let shape) = first.content,
              case .shape(let second) = drawing.marks[1].content else {
            Issue.record("Expected two paths")
            return
        }
        #expect(shape.stroke == "ink")
        #expect(shape.fill == "accent #112233")
        #expect(shape.direction == "horizontal")
        #expect(shape.lineWidth == 3)
        #expect(second.fill == "bad #112233")
        #expect(second.stroke == "ok")
        var parts: [Path.Element] = []
        shape.path.forEach { parts.append($0) }
        #expect(parts == [
            .move(to: .zero),
            .quadCurve(to: CGPoint(x: 20, y: 10), control: CGPoint(x: 10, y: 5)),
            .curve(to: CGPoint(x: 15, y: 25), control1: CGPoint(x: 35, y: 18), control2: CGPoint(x: 30, y: 20)),
            .line(to: CGPoint(x: 1, y: 25)),
            .closeSubpath,
        ])
        #expect(drawing.marks[2].content == .text(
            "Orbit", at: CGPoint(x: 160, y: 20), size: 18, anchor: "trailing", color: "ink2"
        ))
    }

    @Test func rendersInOrderWithThemeGradientAndClipping() async throws {
        let session = await load("""
            function render()
              return ui.canvas2d{ width = 200, height = 100, view_width = 50, view_height = 50,
                draw = function(c, w, h)
                  c:rect(-25, 0, w+50, h, {fill = "accent"})
                  c:save()
                  c:translate(25, 25)
                  c:scale(2)
                  c:circle(0, 0, 5, {fill = "#00FF00"})
                  c:restore()
                  c:line(5, 5, 45, 5, {stroke = "#FFFFFF", line_width = 2})
                  c:rect(5, 38, 40, 10, {fill = {"#FF0000", "#0000FF", direction = "horizontal"}})
                end }
            end
            """)
        defer { session.stop() }
        let node = try #require(session.tree, "\(session.problem?.message ?? "")")
        let view = AppletNodeView(node: node, session: session)
            .environment(\.appletTheme, AppletTheme(accent: Color(red: 1, green: 0, blue: 0)))
        let bitmap = try NSBitmapImageRep(cgImage: #require(ImageRenderer(content: view).cgImage))
        func pixel(_ x: Int, _ y: Int) throws -> NSColor {
            try #require(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
        }
        #expect(bitmap.pixelsWide == 200)
        #expect(bitmap.pixelsHigh == 100)
        #expect(try pixel(30, 50).alphaComponent == 0)
        #expect(try pixel(60, 50).redComponent > 0.9)
        #expect(try pixel(115, 50).greenComponent > 0.9)
        #expect(try pixel(100, 10).blueComponent > 0.9)
        #expect(try pixel(65, 85).redComponent > 0.8)
        #expect(try pixel(135, 85).blueComponent > 0.8)
    }

    @Test func tapRedrawsAndAnInvalidRenderKeepsTheLastDrawing() async throws {
        let session = await load("""
            local taps = 0
            function render()
              return ui.canvas2d{ "Dial", id = "dial", on_tap = function() taps = taps + 1 end,
                draw = function(c) c:ellipse(0, 0, 15 - 10 * taps, 20) end }
            end
            """)
        defer { session.stop() }
        let first = try #require(session.tree?.drawing)
        #expect(session.tree?.kind.takesTapGesture == true)
        try await session.perform(.tap, on: "dial")
        let second = try #require(session.tree?.drawing)
        #expect(second != first)
        await session.send(AppletEvent(elementID: "dial", name: "tap"))
        #expect(session.problem?.message.contains("negative width") == true)
        #expect(session.tree?.drawing == second)
    }

    @Test(arguments: [
        "c:circle(1, 2, -3)", "c:rect(1, 2, 3)", "c:line(0, 0, 0/0, 1)", "c:scale(0)",
        "c:save()", "c:restore()", "c:path({{'line', 1, 2}})", "c:path({{'move', 3}})",
        "c:circle(1, 2, 3, {opacity = 2})", "c:rect(1, 2, 3, 4, {fill = {}})",
        "c:ellipse(0, 0, 2, 2, {fill = {'ink', 'bad', direction = 'side'}})",
        "c:line(1, 2, 3, 4, {fill = 'ok'})", "c:text('Hi', 2, 3, {size = -1})",
        "c:text(string.rep('x', 65537), 0, 0)", "for i=1,4097 do c:rotate(1) end",
    ])
    func invalidCommandsFailDuringRender(_ code: String) async {
        let session = await load("""
            function render()
              return ui.canvas2d{ id = "bad", draw = function(c) \(code) end }
            end
            """)
        defer { session.stop() }
        #expect(session.tree == nil)
        #expect(session.problem?.message.contains("ui.canvas2d 'bad'") == true)
    }

    @Test(arguments: ["", "draw = 42", "draw = function() end, ui.text{'child'}",
                      "view_width = 1/0, draw = function() end"])
    func rejectsInvalidCanvas(_ fields: String) async {
        let session = await load("function render() return ui.canvas2d{ \(fields) } end")
        defer { session.stop() }
        #expect(session.problem?.message.contains("ui.canvas2d") == true)
    }

    // MARK: - Helpers

    private func load(_ source: String) async -> AppletSession {
        let session = AppletSession(source: source, name: "Drawing")
        await session.reload()
        return session
    }
}
