import MetalKit

final class CanvasRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    var vertices = 3
    var value: Float = 0
    var onFailure: ((String) -> Void)?

    let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let depth: MTLDepthStencilState
    private let start = CACurrentMediaTime()

    init(source: String) async throws {
        let depthDescriptor = MTLDepthStencilDescriptor()
        depthDescriptor.depthCompareFunction = .lessEqual
        depthDescriptor.isDepthWriteEnabled = true
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let depth = device.makeDepthStencilState(descriptor: depthDescriptor) else {
            throw CanvasError.unavailable
        }
        self.device = device
        self.queue = queue
        self.depth = depth
        let library = try await device.makeLibrary(source: source, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        guard let vertex = library.makeFunction(name: "canvas_vertex"),
              let fragment = library.makeFunction(name: "canvas_fragment"),
              vertex.functionType == .vertex, fragment.functionType == .fragment else {
            throw CanvasError.entryPoints
        }
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        descriptor.depthAttachmentPixelFormat = .depth32Float
        let (state, reflection) = try await device.makeRenderPipelineState(
            descriptor: descriptor,
            options: .bindingInfo
        )
        guard let reflection else { throw CanvasError.bindings }
        for binding in reflection.vertexBindings + reflection.fragmentBindings where binding.isUsed {
            guard let buffer = binding as? MTLBufferBinding,
                  buffer.index == 0, buffer.access == .readOnly, buffer.bufferDataType == .float4 else {
                throw CanvasError.bindings
            }
        }
        pipeline = state
        super.init()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let command = queue.makeCommandBuffer() else { return }
        encode(pass: pass, size: view.drawableSize, command: command)
        command.addCompletedHandler { [weak self] completed in
            guard let message = completed.error?.localizedDescription else { return }
            Task { @MainActor in self?.onFailure?(message) }
        }
        command.present(drawable)
        command.commit()
    }

    func encode(pass: MTLRenderPassDescriptor, size: CGSize, command: MTLCommandBuffer) {
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        var frame = SIMD4<Float>(
            Float(size.width),
            Float(size.height),
            Float(CACurrentMediaTime() - start),
            value
        )
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depth)
        encoder.setVertexBytes(&frame, length: MemoryLayout.size(ofValue: frame), index: 0)
        encoder.setFragmentBytes(&frame, length: MemoryLayout.size(ofValue: frame), index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertices)
        encoder.endEncoding()
    }
}

private enum CanvasError: LocalizedError {
    case unavailable
    case entryPoints
    case bindings

    var errorDescription: String? {
        switch self {
        case .bindings: "The only canvas shader resource is constant float4& at buffer(0)."
        case .unavailable: "Metal rendering is unavailable on this device."
        case .entryPoints: "The Metal shader must define canvas_vertex and canvas_fragment."
        }
    }
}
