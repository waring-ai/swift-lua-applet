import MetalKit
import SwiftUI

struct LiveCanvasSurface: NSViewRepresentable {
    let session: AppletSession
    let canvasID: String
    let revision: Int
    let interactive: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session, canvasID: canvasID)
    }

    func makeNSView(context: Context) -> InteractiveMetalView {
        let view = InteractiveMetalView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = 30
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: InteractiveMetalView, context: Context) {
        view.interactive = interactive
        context.coordinator.update(view, revision: revision)
    }

    static func dismantleNSView(_ view: InteractiveMetalView, coordinator: Coordinator) {
        view.isPaused = true
        view.releaseInput()
        view.delegate = nil
        coordinator.stop()
    }

    @MainActor
    final class Coordinator: NSObject, MTKViewDelegate {
        private let session: AppletSession
        private let canvasID: String
        private let start = CACurrentMediaTime()
        private var revision = 0
        private var pending: Task<Void, Never>?
        private var errorLabel: NSTextField?

        init(session: AppletSession, canvasID: String) {
            self.session = session
            self.canvasID = canvasID
        }

        func update(_ view: InteractiveMetalView, revision: Int) {
            guard self.revision != revision else { return }
            self.revision = revision
            pending?.cancel()
            errorLabel?.removeFromSuperview()
            errorLabel = nil
            if view.device == nil {
                show("Metal rendering is unavailable on this device.", in: view)
            } else {
                view.isPaused = false
            }
        }

        func stop() {
            pending?.cancel()
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard let view = view as? InteractiveMetalView, pending == nil, !view.isPaused,
                  view.window != nil, !view.isHiddenOrHasHiddenAncestor,
                  view.drawableSize.width > 0, view.drawableSize.height > 0,
                  let drawable = view.currentDrawable else { return }
            let frame = LiveCanvasFrame(target: drawable.texture, drawable: drawable, input: view.sampleInput())
            let elapsed = CACurrentMediaTime() - start
            pending = Task { [weak view, revision] in
                defer { pending = nil }
                let message = await session.drawFrame(frame, id: canvasID, revision: revision, elapsed: elapsed)
                if let message, let view, !Task.isCancelled { show(message, in: view) }
            }
        }

        private func show(_ message: String, in view: InteractiveMetalView) {
            view.releaseInput()
            view.isPaused = true
            let label = NSTextField(wrappingLabelWithString: message)
            label.frame = view.bounds.insetBy(dx: 8, dy: 8)
            label.autoresizingMask = [.width, .height]
            label.textColor = .white
            label.backgroundColor = .black
            label.drawsBackground = true
            view.addSubview(label)
            errorLabel = label
        }
    }
}
