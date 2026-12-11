import AppKit
import SwiftUI
import Testing
@testable import Applets

@MainActor
struct AppletInteractionTests {
    // MARK: - Pointer

    @Test func hoverReachesTheScriptOnceThePointerSettles() async throws {
        let session = try await load("""
            hovers = {}
            function render()
              return ui.vstack{
                ui.text{ "Card", id = "card", on_hover = function(inside) hovers[#hovers + 1] = tostring(inside) end },
                ui.text{ table.concat(hovers, ","), id = "log" },
              }
            end
            """)
        let card = try #require(session.node("card"))
        #expect(card.handlers.contains("hover"))

        session.hover(card, inside: true)
        session.hover(card, inside: false)
        session.hover(card, inside: true)
        try await settled { session.node("log")?.string("label") == "true" }

        // Out and back in again before the pointer settles is no change at all.
        session.hover(card, inside: false)
        session.hover(card, inside: true)
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.node("log")?.string("label") == "true")

        session.hover(card, inside: false)
        try await settled { session.node("log")?.string("label") == "true,false" }
        session.stop()
    }

    @Test func anElementThatLeftTheInterfaceIsForgottenSoTheNextOneWithItsIdEnters() async throws {
        let throttle = AppletHoverThrottle()
        var heard: [String] = []
        let deliver: @MainActor (String, Bool) async -> Void = { id, inside in heard.append("\(id)=\(inside)") }

        throttle.update("_0.1", inside: true, deliver: deliver)
        try await settled { heard == ["_0.1=true"] }
        // The row under the pointer went away, so SwiftUI never says the pointer left it. Its id is kept by the
        // elements still drawn with on_hover only.
        throttle.keep(["_0.2"])
        throttle.update("_0.1", inside: true, deliver: deliver)
        try await settled { heard == ["_0.1=true", "_0.1=true"] }
        #expect(heard == ["_0.1=true", "_0.1=true"])
        throttle.cancel()
    }

    @Test func hoverHandsTheScriptOneChangeAtATimeWhateverThePointerCrosses() async throws {
        let throttle = AppletHoverThrottle()
        var heard: [String] = []
        var running = 0
        var mostAtOnce = 0
        let deliver: @MainActor (String, Bool) async -> Void = { id, inside in
            running += 1
            mostAtOnce = max(mostAtOnce, running)
            heard.append("\(id)=\(inside)")
            try? await Task.sleep(for: .milliseconds(30))
            running -= 1
        }

        throttle.update("row1", inside: true, deliver: deliver)
        try await settled { heard == ["row1=true"] }
        // The pointer leaves for row 2 and settles there, while it crosses rows 3 to 50 for no time at all.
        throttle.update("row1", inside: false, deliver: deliver)
        throttle.update("row2", inside: true, deliver: deliver)
        for row in 3...50 {
            throttle.update("row\(row)", inside: true, deliver: deliver)
            throttle.update("row\(row)", inside: false, deliver: deliver)
        }
        try await settled { heard.count == 3 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(heard == ["row1=true", "row1=false", "row2=true"])
        #expect(mostAtOnce == 1)
        throttle.cancel()
    }

    @Test func pointerSettingsWhereNothingDrawsThemFailTheRender() async throws {
        let scripts = [
            ("ui.table{ data = {}, ui.column{ \"N\", id = \"n\", field = \"n\", on_hover = function() end } }",
             "on_hover on 'n' does not apply: ui.column is drawn by its ui.table"),
            ("ui.controlgroup{ ui.button{ \"Play\", id = \"play\", on_hover = function() end } }",
             "on_hover on 'play' does not apply: ui.button is drawn by its ui.controlgroup"),
            ("ui.menu{ \"More\", ui.button{ \"Go\", id = \"go\", context_menu = {} } }",
             "context_menu on 'go' does not apply: ui.button is drawn by its ui.menu"),
            ("ui.labeled{ \"Host\", id = \"host\", on_tap = function() end, ui.text{ \"x\" } }",
             "on_tap on 'host' does not apply to ui.labeled"),
            ("ui.form{ ui.section{ \"A\", id = \"a\", on_tap = function() end } }",
             "on_tap on 'a' does not apply to ui.section"),
        ]
        for (element, message) in scripts {
            let session = try await load("function render() return \(element) end")
            #expect(session.problem?.message.contains(message) == true, "\(element)")
            session.stop()
        }
    }

    @Test func passingStraightOverAnElementSendsNothing() async throws {
        let session = try await load("""
            count = 0
            function render()
              return ui.vstack{
                ui.badge{ "New", id = "badge", on_hover = function() count = count + 1 end },
                ui.text{ tostring(count), id = "count" },
              }
            end
            """)
        let badge = try #require(session.node("badge"))
        session.hover(badge, inside: true)
        session.hover(badge, inside: false)
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.node("count")?.string("label") == "0")
        session.stop()
    }

    @Test func tapWorksOnElementsThatAreNotControls() async throws {
        let session = try await load("""
            tapped = "none"
            function render()
              return ui.vstack{ id = "card", padding = 12, background = "field",
                on_tap = function() tapped = "card" end,
                ui.text{ tapped, id = "tapped" },
              }
            end
            """)
        let card = try #require(session.node("card"))
        #expect(card.handlers.contains("tap"))
        session.tap(card)
        try await settled { session.node("tapped")?.string("label") == "card" }
        session.stop()
    }

    @Test func onlyElementsThatShowSomethingTakeATapGesture() {
        let targets: [AppletNode.Kind] = [.vstack, .hstack, .zstack, .grid, .section, .text, .image, .badge, .lines]
        #expect(targets.allSatisfy { $0.takesTapGesture })
        let controls: [AppletNode.Kind] = [.button, .menu, .popover, .textfield, .toggle, .scroll, .chart, .table, .canvas]
        #expect(!controls.contains { $0.takesTapGesture })
    }

    // MARK: - Motion

    @Test func animationSettingsResolve() {
        let animated = AppletNode(id: "a", kind: .vstack, props: ["animated": .bool(true)])
        #expect(AppletMotion(animated).animation == .default)
        #expect(AppletMotion(animated).key == .tree(animated))

        let spring = AppletNode(id: "s", kind: .hstack, props: ["animation": .string("spring")])
        #expect(AppletMotion(spring).animation == .spring)

        let none = AppletNode(id: "n", kind: .vstack, props: ["animation": .string("none")])
        #expect(AppletMotion(none).animation == nil)
        #expect(AppletMotion(none).key == .tree(none))

        // A canvas's own animated runs its frames and asks for no interface animation.
        let canvas = AppletNode(id: "c", kind: .canvas, props: ["animated": .bool(true)])
        #expect(AppletMotion(canvas).key == .arrivals([]))
    }

    @Test func childrenWithATransitionAnimateAsTheyComeAndGo() {
        let children = [
            AppletNode(id: "toast", kind: .text, props: ["transition": .string("slide")]),
            AppletNode(id: "hidden", kind: .text, props: ["transition": .string("scale"), "hidden": .bool(true)]),
            AppletNode(id: "plain", kind: .text),
        ]
        let stack = AppletNode(id: "stack", kind: .vstack, children: children)
        #expect(AppletMotion(stack).key == .arrivals(["toast"]))
        #expect(AppletMotion(stack).animation == .default)
    }

    @Test func aChildThatComesAndGoesLeavesTheIdsAfterItAlone() async throws {
        let session = try await load("""
            show = false
            function render()
              return ui.vstack{ id = "root",
                show and ui.text{ "Toast", transition = "slide" },
                ui.text{ "After" },
                ui.button{ "Toggle", id = "toggle", on_tap = function() show = not show end },
              }
            end
            """)
        let before = try #require(session.tree?.children.first { $0.string("label") == "After" })
        #expect(before.id == "_0.1")

        await session.send(AppletEvent(elementID: "toggle", name: "tap"))
        let root = try #require(session.tree)
        #expect(root.children.map(\.id) == ["_0.0", "_0.1", "toggle"])
        #expect(root.children[1].string("label") == "After")
        #expect(root.children[0].string("transition") == "slide")
        session.stop()
    }

    // MARK: - Scrolling

    @Test func scrollToNamesTheNearestScrollView() async throws {
        let session = try await load("""
            local rows = {}
            for i = 1, 50 do rows[i] = ui.text{ "Row " .. i, id = "row" .. i } end
            function render()
              return ui.vstack{
                ui.button{ "Go", id = "go", on_tap = function() ui.scroll_to("row40", "bottom") end },
                ui.button{ "Top", id = "top", on_tap = function() ui.scroll_to("go") end },
                ui.button{ "Bad", id = "bad", on_tap = function() ui.scroll_to("row1", "middle") end },
                ui.button{ "Gone", id = "gone", on_tap = function() ui.scroll_to("nowhere") end },
                ui.scroll{ id = "list", height = 200, ui.vstack{ id = "rows", lazy = true, table.unpack(rows) } },
              }
            end
            """)
        #expect(session.scrollRequest == nil)
        #expect(session.node("rows")?.flag("lazy") == true)

        await session.send(AppletEvent(elementID: "go", name: "tap"))
        let first = try #require(session.scrollRequest)
        #expect(first.target == AppletScrollTarget(id: "row40", anchor: "bottom"))
        #expect(first.scope == "list")

        // Asking again scrolls again, even to the same place.
        await session.send(AppletEvent(elementID: "go", name: "tap"))
        #expect(session.scrollRequest?.serial == first.serial + 1)

        await session.send(AppletEvent(elementID: "top", name: "tap"))
        #expect(session.scrollRequest?.target == AppletScrollTarget(id: "go", anchor: nil))
        #expect(session.scrollRequest?.scope == nil)

        let last = session.scrollRequest
        await session.send(AppletEvent(elementID: "gone", name: "tap"))
        #expect(session.scrollRequest == last)

        await session.send(AppletEvent(elementID: "bad", name: "tap"))
        #expect(session.problem?.kind == .handler)
        #expect(session.problem?.message.contains("anchor must be one of top, center, bottom") == true)
        #expect(session.scrollRequest == last)
        session.stop()
    }

    @Test func scrollToWithoutAnIdFailsTheHandler() async throws {
        let session = try await load("""
            function render()
              return ui.button{ "Go", id = "go", on_tap = function() ui.scroll_to(nil) end }
            end
            """)
        await session.send(AppletEvent(elementID: "go", name: "tap"))
        #expect(session.problem?.message.contains("ui.scroll_to needs the id of an element") == true)
        #expect(session.scrollRequest == nil)
        session.stop()
    }

    @Test func scrollToFailsInsideRender() async throws {
        let session = try await load("""
            function render()
              ui.scroll_to("x")
              return ui.text{ "x", id = "x" }
            end
            """)
        #expect(session.problem?.kind == .render)
        #expect(session.problem?.message.contains("not in render()") == true)
        session.stop()
    }

    // MARK: - Lines

    @Test func linesTakeListsOrTextAndKeepTheEndOfALongLog() async throws {
        let session = try await load("""
            local log = {}
            for i = 1, 12000 do log[i] = "line " .. i end
            function render()
              return ui.scroll{ id = "logs", anchor = "bottom", height = 200,
                ui.lines{ id = "log", data = log, mono = true },
                ui.lines{ id = "text", data = "a\\nb\\r\\n\\nc\\n" },
                ui.lines{ id = "numbers", data = { 1, 2.5 } },
                ui.lines{ id = "empty", empty = "Nothing yet" },
                ui.lines{ id = "wide", data = { string.rep("x", 3000) } },
                ui.lines{ id = "wide_cjk", data = { string.rep("字", 1500) } },
              }
            end
            """)
        #expect(session.problem == nil)
        let log = try #require(session.node("log"))
        #expect(log.textLines.count == 10_000)
        #expect(log.textLines.first == "line 2001")
        #expect(log.textLines.last == "line 12000")
        #expect(session.node("text")?.textLines == ["a", "b", "", "c"])
        #expect(session.node("numbers")?.textLines == ["1", "2.5"])
        #expect(session.node("empty")?.textLines == [])
        let wide = try #require(session.node("wide")?.textLines.first)
        #expect(wide.count == AppletLinesView.maxLineLength + 1)
        #expect(wide.hasSuffix("…"))
        // The cap counts bytes: 1,500 three-byte characters are cut to the 666 that fit in 2,000.
        let wideCJK = try #require(session.node("wide_cjk")?.textLines.first)
        #expect(wideCJK.count == AppletLinesView.maxLineLength / 3 + 1)
        #expect(wideCJK.dropLast().utf8.count <= AppletLinesView.maxLineLength)
        #expect(session.outline.contains("lines #log lines=10000 last=\"line 12000\""))
        session.stop()
    }

    @Test func linesShareTheCellBudgetAndTakeNoChildren() async throws {
        let crowded = try await load("""
            local log = {}
            for i = 1, 10000 do log[i] = "x" end
            function render()
              return ui.vstack{ ui.lines{ data = log }, ui.lines{ data = log }, ui.lines{ data = { "one more" } } }
            end
            """)
        #expect(crowded.problem?.message.contains("more than 20000 table cells and lines") == true)
        crowded.stop()

        let parent = try await load("""
            function render() return ui.lines{ id = "log", ui.text{ "no" } } end
            """)
        #expect(parent.problem?.message.contains("takes its lines as data") == true)
        parent.stop()
    }

    @Test func aLongLazyInterfaceLaysOut() async throws {
        let session = try await load("""
            local log = {}
            for i = 1, 5000 do log[i] = "entry " .. i end
            local rows = {}
            for i = 1, 200 do rows[i] = ui.text{ "Row " .. i, id = "row" .. i, transition = "scale" } end
            function render()
              return ui.vstack{ animated = true,
                ui.scroll{ id = "logs", anchor = "bottom", height = 120, ui.lines{ data = log, mono = true } },
                ui.scroll{ id = "list", height = 120, lazy = true, table.unpack(rows) },
                ui.hstack{ id = "card", on_tap = function() end, on_hover = function() end, ui.image{ "star" } },
              }
            end
            """)
        #expect(session.problem == nil)
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 320, height: 400),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let hosting = NSHostingView(rootView: AppletView(session: session))
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.fittingSize.width > 0)
        session.stop()
    }

    // MARK: - Private helpers

    private func load(_ script: String) async throws -> AppletSession {
        let folder = try TemporaryFolder()
        let url = try folder.write(script, to: "Applets/Main.lua")
        let session = AppletSession(script: url, files: folder.url)
        // The folder goes when this returns; the session has read the script by then and these scripts read no files.
        await session.reload()
        return session
    }

    private func settled(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}
