#if os(macOS)
import MetalKit
import LuaSandbox
import SwiftUI

/// Owns input only between a deliberate click and release. Lua never participates in focus changes.
final class InteractiveMetalView: MTKView {
    static let hint = "Click for controls · Esc to release"

    var interactive = false {
        didSet {
            if !interactive { releaseInput() }
        }
    }

    private var input = LiveCanvasInput()
    private var acquiringFocus = false
    private weak var previousResponder: NSResponder?
    private var eventMonitor: Any?
    private var pointerTracking: NSTrackingArea?

    override var acceptsFirstResponder: Bool { acquiringFocus || input.captured }

    func sampleInput() -> LuaValue {
        interactive ? input.sample() : .nil
    }

    // MARK: - Capture

    private func acquireInput() -> Bool {
        guard interactive, !isPaused, let window, window.isKeyWindow else { return false }
        if input.captured { return true }

        // The shared field editor detaches when editing ends. Restore its owning control instead.
        let previous: NSResponder?
        if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
           let owner = editor.delegate as? NSView {
            previous = owner
        } else {
            previous = window.firstResponder
        }
        acquiringFocus = true
        defer { acquiringFocus = false }
        guard window.makeFirstResponder(self), window.firstResponder === self else { return false }
        previousResponder = previous
        input.captured = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(releaseInput), name: NSWindow.didResignKeyNotification, object: window
        )
        // Escape must win before menus, key equivalents, or an applet handler can consume it.
        let events: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 {
                    self.releaseInput()
                    return nil
                }
            } else if let content = self.window?.contentView {
                let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
                let hit = content.hitTest(point)
                if hit !== self && hit?.isDescendant(of: self) != true { self.releaseInput() }
            }
            return event
        }
        let tracking = NSTrackingArea(
            rect: .zero, options: [.inVisibleRect, .mouseMoved, .activeInKeyWindow], owner: self, userInfo: nil
        )
        addTrackingArea(tracking)
        pointerTracking = tracking
        return true
    }

    @objc func releaseInput() {
        guard input.captured else { return }
        let restore = previousResponder
        clearCapture()
        guard let window, window.firstResponder === self else { return }
        if let view = restore as? NSView, view.window === window, window.makeFirstResponder(view) { return }
        window.makeFirstResponder(nil)
    }

    private func clearCapture() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
        if let pointerTracking { removeTrackingArea(pointerTracking) }
        pointerTracking = nil
        input = LiveCanvasInput()
        previousResponder = nil
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        if input.captured { clearCapture() }
        return true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if window !== newWindow { releaseInput() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidHide() {
        releaseInput()
        super.viewDidHide()
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        guard input.captured else { return super.keyDown(with: event) }
        if event.keyCode == 53 {
            releaseInput()
            return
        }
        input.modifiers = EventModifiers(event.modifierFlags)
        input.key(event, down: true)
    }

    override func keyUp(with event: NSEvent) {
        guard input.captured else { return super.keyUp(with: event) }
        input.modifiers = EventModifiers(event.modifierFlags)
        input.key(event, down: false)
    }

    override func flagsChanged(with event: NSEvent) {
        guard input.captured else { return super.flagsChanged(with: event) }
        input.modifiers = EventModifiers(event.modifierFlags)
    }

    // MARK: - Pointer

    private func updatePointer(_ event: NSEvent) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let point = convert(event.locationInWindow, from: nil)
        input.position = CGPoint(
            x: (point.x - bounds.minX) * drawableSize.width / bounds.width,
            y: (isFlipped ? point.y - bounds.minY : bounds.maxY - point.y) * drawableSize.height / bounds.height
        )
        input.modifiers = EventModifiers(event.modifierFlags)
    }

    private func button(_ event: NSEvent, down: Bool) {
        updatePointer(event)
        input.button(event.buttonNumber, down: down)
    }

    override func mouseDown(with event: NSEvent) {
        guard acquireInput() else { return super.mouseDown(with: event) }
        button(event, down: true)
    }

    override func mouseUp(with event: NSEvent) {
        guard input.captured else { return super.mouseUp(with: event) }
        button(event, down: false)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard input.captured else { return super.rightMouseDown(with: event) }
        button(event, down: true)
    }

    override func rightMouseUp(with event: NSEvent) {
        guard input.captured else { return super.rightMouseUp(with: event) }
        button(event, down: false)
    }

    override func otherMouseDown(with event: NSEvent) {
        guard input.captured else { return super.otherMouseDown(with: event) }
        button(event, down: true)
    }

    override func otherMouseUp(with event: NSEvent) {
        guard input.captured else { return super.otherMouseUp(with: event) }
        button(event, down: false)
    }

    override func mouseMoved(with event: NSEvent) {
        guard input.captured else { return super.mouseMoved(with: event) }
        updatePointer(event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard input.captured else { return super.mouseDragged(with: event) }
        updatePointer(event)
    }

    override func rightMouseDragged(with event: NSEvent) {
        guard input.captured else { return super.rightMouseDragged(with: event) }
        updatePointer(event)
    }

    override func otherMouseDragged(with event: NSEvent) {
        guard input.captured else { return super.otherMouseDragged(with: event) }
        updatePointer(event)
    }

    override func scrollWheel(with event: NSEvent) {
        guard input.captured else { return super.scrollWheel(with: event) }
        updatePointer(event)
        input.scroll.x += event.scrollingDeltaX
        input.scroll.y += event.scrollingDeltaY
    }
}

private extension EventModifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.shift) { insert(.shift) }
        if flags.contains(.control) { insert(.control) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.command) { insert(.command) }
    }
}
#endif
