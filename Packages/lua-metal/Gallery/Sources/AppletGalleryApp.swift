import AppKit
import SwiftUI

@main
struct AppletGalleryApp: App {
    @NSApplicationDelegateAdaptor(GalleryDelegate.self) private var delegate

    var body: some Scene {
        Window("Applet Gallery", id: "gallery") {
            GalleryView()
        }
        .defaultSize(width: 980, height: 640)
    }
}

private final class GalleryDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}
