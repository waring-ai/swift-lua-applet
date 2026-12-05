import AppKit
import LuaSandbox
import MetalKit
import Testing
@testable import Applets

// A command-line test runner cannot become the user's active application.
private final class CanvasTestWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

extension LiveCanvasTests {
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func clickCapturesInputAndEscapeRestoresHostFocus() async throws {
        let window = CanvasTestWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 260, height: 160),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSTextField(frame: NSRect(x: 0, y: 120, width: 100, height: 30))
        let view = InteractiveMetalView(
            frame: NSRect(x: 0, y: 0, width: 100, height: 80), device: MTLCreateSystemDefaultDevice()
        )
        window.contentView?.addSubview(host)
        window.contentView?.addSubview(view)
        window.orderBack(nil)
        window.makeFirstResponder(host)
        view.autoResizeDrawable = false
        view.drawableSize = CGSize(width: 200, height: 160)

        func click(_ type: NSEvent.EventType = .leftMouseDown) throws {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: CGPoint(x: 30, y: 20), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            ))
            let point = view.convert(event.locationInWindow, from: nil)
            try #require(view.bounds.contains(point), "Event must land inside canvas: \(point)")
            let recipient = try #require(window.contentView?.hitTest(event.locationInWindow))
            try #require(recipient === view)
            if type == .leftMouseDown {
                recipient.mouseDown(with: event)
            } else {
                recipient.mouseUp(with: event)
            }
        }

        func key(_ type: NSEvent.EventType, _ code: UInt16, _ characters: String) throws {
            let event = try #require(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [.shift], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            ))
            if code == 53 {
                NSApp.sendEvent(event)
            } else if type == .keyDown {
                window.firstResponder?.keyDown(with: event)
            } else {
                window.firstResponder?.keyUp(with: event)
            }
        }

        #expect(view.sampleInput().isNil)
        try click()
        try click(.leftMouseUp)
        #expect(window.firstResponder !== view)
        window.makeFirstResponder(host)
        view.interactive = true
        try click()
        try click(.leftMouseUp)
        try #require(window.firstResponder === view)
        try key(.keyDown, 0, "A")
        try key(.keyUp, 0, "A")
        try key(.keyDown, 13, "W")
        let captured = view.sampleInput()
        let next = view.sampleInput()
        try key(.keyDown, 53, "\u{1b}")
        #expect(window.firstResponder !== view)
        #expect(window.firstResponder === host || window.firstResponder === host.currentEditor())
        let afterEscape = view.sampleInput()

        // Run assertions inside the same Lua callback that consumes the snapshot and submits the drawable.
        let session = try await loadExample(extra: """
            function render()
                return ui.canvas{ id = "test", interactive = true, on_frame = function(frame)
                    local i = assert(frame.input)
                    if frame.elapsed == 0 then
                        assert(i.captured and i.shift and i.x == 60 and i.y == 120)
                        assert(i.buttons.pressed.left and i.buttons.released.left and not i.buttons.down.left)
                        assert(i.keys.pressed.a and i.keys.released.a and not i.keys.down.a)
                        assert(i.keys.pressed.w and i.keys.down.w)
                    elseif frame.elapsed == 1 then
                        assert(i.captured and i.keys.down.w and not next(i.keys.pressed))
                        assert(not next(i.keys.released) and not next(i.buttons.pressed))
                    else
                        assert(not i.captured and not i.shift and not next(i.keys.down))
                        assert(not next(i.buttons.down) and not next(i.keys.pressed))
                    end
                    drawFrame(frame)
                end }
            end
            """)
        defer { session.stop() }
        let texture = try target(width: 200, height: 160)
        for (index, input) in [captured, next, afterEscape].enumerated() {
            let error = await session.drawFrame(
                LiveCanvasFrame(target: texture, input: input),
                id: "test", revision: session.frameRevision, elapsed: Double(index)
            )
            #expect(error == nil)
        }

        try click()
        try click(.leftMouseUp)
        #expect(window.firstResponder === view)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        #expect(view.sampleInput().tableValue?.fields["captured"] == .bool(false))
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func pointerPlaygroundMovesTheRenderedDisc() async throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let example = root.appending(path: "Packages/lua-metal/Gallery/Metal/PointerPlayground.lua")
        let folder = try TemporaryFolder()
        let session = AppletSession(script: example, files: folder.url)
        await session.ensureLoaded()
        defer { session.stop() }
        try #require(session.node("playground")?.flag("interactive") == true)
        let texture = try target(width: 200, height: 100)
        var input = LiveCanvasInput()
        func draw(elapsed: Double) async throws -> [UInt8] {
            let error = await session.drawFrame(
                LiveCanvasFrame(target: texture, input: input.sample()),
                id: "playground", revision: session.frameRevision, elapsed: elapsed
            )
            try #require(error == nil)
            return try pixels(texture, width: 200, height: 100)
        }
        // The disc is cyan and the background dark. Sample the green channel along its centreline.
        func green(_ image: [UInt8], _ x: Int) -> UInt8 { image[(50 * 200 + x) * 4 + 1] }
        let initial = try await draw(elapsed: 0)
        #expect(green(initial, 100) > 180)
        #expect(green(initial, 30) < 40)

        input.captured = true
        input.position = CGPoint(x: 30, y: 50)
        input.button(0, down: true)
        let clicked = try await draw(elapsed: 0.1)
        #expect(green(clicked, 30) > 180)
        #expect(green(clicked, 100) < 40)

        input.button(0, down: false)
        input.modifiers = [.shift]
        let right = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.shift], timestamp: 0, windowNumber: 0,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 124
        ))
        input.key(right, down: true)
        let moved = try await draw(elapsed: 0.2)
        #expect(green(moved, 30) < 40)
        #expect(green(moved, 80) > 180)

        input.key(right, down: false)
        input.scroll.y = 25
        let enlarged = try await draw(elapsed: 0.3)
        #expect(green(moved, 110) < 40)
        #expect(green(enlarged, 110) > 180)
        let stationary = try await draw(elapsed: 0.4)
        #expect(stationary == enlarged)
    }
}
