import MetalKit
import SwiftUI

/// A Metal view in SwiftUI, written once for AppKit and UIKit.
protocol MetalViewRepresentable: MetalPlatformRepresentable {
    associatedtype MetalView: MTKView

    func makeMetalView(context: Context) -> MetalView
    func updateMetalView(_ view: MetalView, context: Context)
    static func dismantleMetalView(_ view: MetalView, coordinator: Coordinator)
}

#if os(macOS)
typealias MetalPlatformRepresentable = NSViewRepresentable

extension MetalViewRepresentable {
    func makeNSView(context: Context) -> MetalView { makeMetalView(context: context) }
    func updateNSView(_ view: MetalView, context: Context) { updateMetalView(view, context: context) }
    static func dismantleNSView(_ view: MetalView, coordinator: Coordinator) {
        dismantleMetalView(view, coordinator: coordinator)
    }
}
#else
typealias MetalPlatformRepresentable = UIViewRepresentable

extension MetalViewRepresentable {
    func makeUIView(context: Context) -> MetalView { makeMetalView(context: context) }
    func updateUIView(_ view: MetalView, context: Context) { updateMetalView(view, context: context) }
    static func dismantleUIView(_ view: MetalView, coordinator: Coordinator) {
        dismantleMetalView(view, coordinator: coordinator)
    }
}
#endif

extension MTKView {
    /// Asks for one frame from a view that only draws when told to.
    func requestFrame() {
        #if os(macOS)
        needsDisplay = true
        #else
        setNeedsDisplay()
        #endif
    }

    /// Whether the view, or one it sits in, is hidden. UIKit stops a hidden view's display link itself.
    var isOutOfSight: Bool {
        #if os(macOS)
        isHiddenOrHasHiddenAncestor
        #else
        isHidden
        #endif
    }

    /// Covers the view with `message` and returns what to remove once it no longer applies.
    func showMessage(_ message: String) -> MetalMessageView {
        #if os(macOS)
        let label = NSTextField(wrappingLabelWithString: message)
        label.autoresizingMask = [.width, .height]
        label.drawsBackground = true
        #else
        let label = UILabel()
        label.text = message
        label.numberOfLines = 0
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        #endif
        label.frame = bounds.insetBy(dx: 8, dy: 8)
        label.textColor = .white
        label.backgroundColor = .black
        addSubview(label)
        return label
    }
}

#if os(macOS)
typealias MetalMessageView = NSView
#else
typealias MetalMessageView = UIView
#endif
