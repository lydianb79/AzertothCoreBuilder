import AppKit
import MetalKit
import SceneKit

/// Draws a SceneKit scene on the main thread (SCNRenderer in an MTKView). SCNView draws on its own render
/// thread, and changing a large scene while it draws crashed SceneKit; here changes and drawing never overlap.
/// Camera: drag to orbit, ⌥-drag or right-drag to pan, scroll / pinch to zoom. A click without dragging
/// is reported through `onClick`.
final class WorldRenderView: MTKView, MTKViewDelegate {
    let renderer: SCNRenderer
    let cameraController = SCNCameraController()
    weak var sceneDelegate: SCNSceneRendererDelegate?
    var onClick: ((CGPoint) -> Void)?
    private let queue: MTLCommandQueue
    private var lastDrag: CGPoint?
    private var downPoint: CGPoint?
    private var panning = false
    private var orbiting = false

    var scene: SCNScene? {
        get { renderer.scene }
        set { renderer.scene = newValue }
    }
    var pointOfView: SCNNode? {
        get { renderer.pointOfView }
        set { renderer.pointOfView = newValue; cameraController.pointOfView = newValue }
    }

    init() {
        let device = MTLCreateSystemDefaultDevice()!
        queue = device.makeCommandQueue()!
        renderer = SCNRenderer(device: device, options: nil)
        super.init(frame: .zero, device: device)
        colorPixelFormat = .bgra8Unorm_srgb
        depthStencilPixelFormat = .depth32Float
        sampleCount = 4
        let sky = OverlayRenderer.sky.usingColorSpace(.sRGB) ?? OverlayRenderer.sky
        clearColor = MTLClearColor(red: Double(sky.redComponent), green: Double(sky.greenComponent), blue: Double(sky.blueComponent), alpha: 1)
        preferredFramesPerSecond = 60
        delegate = self
        cameraController.interactionMode = .orbitTurntable
        cameraController.inertiaEnabled = true
    }

    required init(coder: NSCoder) { fatalError("not used") }

    // MARK: Drawing (main thread)

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard renderer.scene != nil, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let buffer = queue.makeCommandBuffer() else { return }
        let time = CACurrentMediaTime()
        sceneDelegate?.renderer?(renderer, updateAtTime: time)
        renderer.render(atTime: time, viewport: CGRect(origin: .zero, size: drawableSize), commandBuffer: buffer, passDescriptor: pass)
        buffer.present(drawable)
        buffer.commit()
    }

    /// Hit test with a point in view coordinates.
    func hitTest(_ point: CGPoint, options: [SCNHitTestOption: Any]) -> [SCNHitTestResult] {
        let scale = bounds.width > 0 ? drawableSize.width / bounds.width : 1
        return renderer.hitTest(CGPoint(x: point.x * scale, y: point.y * scale), options: options)
    }

    // MARK: Camera control

    override var acceptsFirstResponder: Bool { true }

    private func location(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

    /// Pan speed follows the distance to what the camera looks at.
    private var panScale: Float {
        guard let pov = renderer.pointOfView else { return 0.05 }
        let t = cameraController.target, p = pov.worldPosition
        let d = Float(sqrt(pow(p.x - t.x, 2) + pow(p.y - t.y, 2) + pow(p.z - t.z, 2)))
        return max(0.01, d / 500)
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let p = location(e)
        downPoint = p; lastDrag = p
        panning = e.modifierFlags.contains(.option)
        orbiting = false
    }

    override func mouseDragged(with e: NSEvent) {
        let p = location(e)
        guard let last = lastDrag else { return }
        if panning {
            cameraController.translateInCameraSpaceBy(x: Float(last.x - p.x) * panScale, y: Float(last.y - p.y) * panScale, z: 0)
        } else {
            if !orbiting { cameraController.beginInteraction(last, withViewport: bounds.size); orbiting = true }
            cameraController.continueInteraction(p, withViewport: bounds.size, sensitivity: 1)
        }
        lastDrag = p
    }

    override func mouseUp(with e: NSEvent) {
        let p = location(e)
        if orbiting { cameraController.endInteraction(p, withViewport: bounds.size, velocity: .zero) }
        if let d = downPoint, hypot(p.x - d.x, p.y - d.y) < 4 { onClick?(p) }   // a click, not a drag
        orbiting = false; panning = false; lastDrag = nil; downPoint = nil
    }

    override func rightMouseDown(with e: NSEvent) { lastDrag = location(e) }
    override func rightMouseDragged(with e: NSEvent) {
        let p = location(e)
        if let last = lastDrag { cameraController.translateInCameraSpaceBy(x: Float(last.x - p.x) * panScale, y: Float(last.y - p.y) * panScale, z: 0) }
        lastDrag = p
    }
    override func rightMouseUp(with e: NSEvent) { lastDrag = nil }

    override func scrollWheel(with e: NSEvent) {
        let dy = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY : e.scrollingDeltaY * 8
        if e.modifierFlags.contains(.option) {
            let dx = e.hasPreciseScrollingDeltas ? e.scrollingDeltaX : e.scrollingDeltaX * 8
            cameraController.translateInCameraSpaceBy(x: Float(-dx) * panScale, y: Float(dy) * panScale, z: 0)
        } else {
            cameraController.dolly(by: Float(dy) * 0.6, onScreenPoint: location(e), viewport: bounds.size)
        }
    }

    override func magnify(with e: NSEvent) {
        cameraController.dolly(by: Float(e.magnification) * 60, onScreenPoint: location(e), viewport: bounds.size)
    }
}
