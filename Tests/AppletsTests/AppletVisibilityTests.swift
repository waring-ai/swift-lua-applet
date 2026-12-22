import AppKit
import SwiftUI
import Testing
@testable import Applets

/// Whether a session knows it is on screen, and so whether its timers tick, when views share it.
@MainActor
struct AppletVisibilityTests {
    @Test func aSessionIsOnScreenUntilItsLastViewIsGone() async throws {
        let session = Self.session()
        let first = Self.window(AppletView(session: session))
        let second = Self.window(AppletView(session: session))
        try await settled { session.isOnScreen }

        second.contentView = nil
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.isOnScreen)

        first.contentView = nil
        try await settled { !session.isOnScreen }
        session.stop()
    }

    @Test func timersGoOnWhenOneOfTwoViewsCloses() async throws {
        let session = Self.session()
        let person = Self.window(AppletView(session: session))
        let other = Self.window(AppletView(session: session))
        try await settled(seconds: 4) { Self.ticks(session) >= 1 }

        other.contentView = nil
        let ticks = Self.ticks(session)
        try await settled(seconds: 4) { Self.ticks(session) > ticks }

        person.contentView = nil
        try await settled { !session.isOnScreen }
        let held = Self.ticks(session)
        try await Task.sleep(for: .milliseconds(1_500))
        #expect(Self.ticks(session) == held)
        session.stop()
    }

    @Test func aViewThatDoesNotCountLeavesTheSessionAlone() async throws {
        let session = Self.session()
        session.setTimersActive(false)
        let capture = Self.window(AppletView(session: session, countsAsOnScreen: false))
        try await settled { session.hasInterface }

        try await Task.sleep(for: .milliseconds(1_500))
        #expect(!session.isOnScreen)
        #expect(Self.ticks(session) == 0)

        capture.contentView = nil
        session.stop()
    }

    @Test func aViewGivenAnotherSessionLeavesTheFirst() async throws {
        let first = Self.session()
        let second = Self.session()
        let host = NSHostingView(rootView: AppletView(session: first))
        let window = Self.window(host)
        try await settled { first.isOnScreen }

        host.rootView = AppletView(session: second)
        try await settled { second.isOnScreen && !first.isOnScreen }
        try await settled { second.hasInterface }

        window.contentView = nil
        try await settled { !second.isOnScreen }
        first.stop()
        second.stop()
    }

    // MARK: - Private helpers

    private static func session() -> AppletSession {
        AppletSession(source: """
            ticks = 0
            timer.every(1, function() ticks = ticks + 1 end)
            function render() return ui.text{ tostring(ticks), id = "ticks" } end
            """, name: "Ticker")
    }

    private static func ticks(_ session: AppletSession) -> Int {
        session.node("ticks")?.string("label").flatMap { Int($0) } ?? 0
    }

    private static func window(_ view: some View) -> NSWindow {
        window(NSHostingView(rootView: view))
    }

    private static func window(_ content: NSView) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 300, height: 200),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = content
        window.orderFront(nil)
        return window
    }

    private func settled(seconds: Double = 2, _ condition: () -> Bool) async throws {
        for _ in 0..<Int(seconds * 100) where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}
