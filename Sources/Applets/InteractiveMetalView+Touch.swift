#if !os(macOS)
import LuaSandbox
import MetalKit

/// The touch counterpart of the Mac's view: a finger on the canvas is the pointer with its left button held, and
/// input is captured for as long as it stays down. There are no keys, modifiers or scrolling to report.
final class InteractiveMetalView: MTKView {
    static let hint = "Touch to control"

    var interactive = false {
        didSet {
            touch.isEnabled = interactive
            if !interactive { releaseInput() }
        }
    }

    private var input = LiveCanvasInput()
    /// Recognises a touch the moment it lands, so that a scroll view around the canvas cannot take the drag.
    private let touch = UILongPressGestureRecognizer()

    // MARK: - Init

    override init(frame: CGRect, device: (any MTLDevice)?) {
        super.init(frame: frame, device: device)
        touch.minimumPressDuration = 0
        touch.isEnabled = false
        touch.addTarget(self, action: #selector(track))
        addGestureRecognizer(touch)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("Canvases are made in code.")
    }

    // MARK: - Input

    func sampleInput() -> LuaValue {
        interactive ? input.sample() : .nil
    }

    func releaseInput() {
        guard input.captured else { return }
        input = LiveCanvasInput()
    }

    @objc private func track(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            guard !isPaused else { return }
            input.captured = true
            updatePointer(recognizer)
            input.button(0, down: true)
        case .changed:
            guard input.captured else { return }
            updatePointer(recognizer)
        case .ended:
            guard input.captured else { return }
            updatePointer(recognizer)
            // Clearing the input here would hide the release from the script's next frame.
            input.button(0, down: false)
            input.captured = false
        default:
            releaseInput()
        }
    }

    private func updatePointer(_ recognizer: UILongPressGestureRecognizer) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let point = recognizer.location(in: self)
        input.position = CGPoint(
            x: point.x * drawableSize.width / bounds.width,
            y: point.y * drawableSize.height / bounds.height
        )
    }
}
#endif
