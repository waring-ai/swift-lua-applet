import MetalKit
import SwiftUI

/// Owns the pipeline for one canvas. Editing uniforms keeps the compiled pipeline and clock.
struct AppletCanvasView: View {
    let node: AppletNode

    @State private var renderer: CanvasRenderer?
    @State private var error: String?

    private var source: String { node.string("shader") ?? "" }

    var body: some View {
        Group {
            if let error {
                ScrollView { Text(error).font(.caption.monospaced()).textSelection(.enabled) }
            } else if let renderer {
                CanvasSurface(renderer: renderer, node: node)
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: source) { await prepare() }
    }

    private func prepare() async {
        renderer = nil
        error = nil
        do {
            let prepared = try await CanvasRenderer(source: source)
            guard !Task.isCancelled else { return }
            prepared.onFailure = { message in error = message }
            renderer = prepared
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct CanvasSurface: MetalViewRepresentable {
    let renderer: CanvasRenderer
    let node: AppletNode

    func makeMetalView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        view.depthStencilPixelFormat = .depth32Float
        view.clearColor = MTLClearColorMake(0, 0, 0, 1)
        view.preferredFramesPerSecond = 30
        return view
    }

    func updateMetalView(_ view: MTKView, context: Context) {
        renderer.vertices = node.integer("vertices") ?? 3
        renderer.value = Float(node.number("value") ?? 0)
        view.delegate = renderer
        view.isPaused = !node.flag("animated")
        view.enableSetNeedsDisplay = view.isPaused
        view.requestFrame()
    }

    static func dismantleMetalView(_ view: MTKView, coordinator: ()) {
        view.isPaused = true
        (view.delegate as? CanvasRenderer)?.onFailure = nil
        view.delegate = nil
    }
}
