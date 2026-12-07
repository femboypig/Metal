#if os(iOS)
import UIKit
import MetalKit
import Design
import Match
import Audio

package final class Wave: UIView, MTKViewDelegate {
    package var onAudioFrame: (() -> Void)?
    package private(set) var renderingActive = true

    private var motion = PulseMotion()
    private var surface: MTKView?
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private let inFlight = DispatchSemaphore(value: 1)
    private var lastFrame: CFTimeInterval = 0
    private var lastSample: CFTimeInterval = 0
    private var gpuTime: Double = 0
    private var load: Int = 0
    private var scaledDown = false

    package override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    package required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        backgroundColor = .clear
        isUserInteractionEnabled = false
        clipsToBounds = true
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return }
        do {
            let library = try device.makeLibrary(source: waveMetalShaderSource, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "waveVertexShader")
            descriptor.fragmentFunction = library.makeFunction(name: "waveFragmentShader")
            let color = descriptor.colorAttachments[0]!
            color.pixelFormat = .bgra8Unorm
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.sourceAlphaBlendFactor = .one
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            NSLog("Pulse shader: %@", error.localizedDescription)
            return
        }
        self.queue = queue
        let surface = MTKView(frame: bounds, device: device)
        surface.delegate = self
        surface.autoResizeDrawable = false
        surface.colorPixelFormat = .bgra8Unorm
        surface.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        surface.isOpaque = false
        surface.layer.isOpaque = false
        surface.backgroundColor = .clear
        surface.isPaused = true
        addSubview(surface)
        self.surface = surface
    }

    package func setAudioFrame(_ frame: PulseAudioFrame, delay: Float = 0) { motion.receive(frame, delay: delay) }
    package func setVibe(_ mode: Mode) { motion.mode = mode }
    package func setPalette(_ palette: PulsePalette) { motion.palette = palette }
    package func setPlaying(_ playing: Bool) { motion.playing = playing }
    package func shakeMix() { motion.shake() }

    package func observeTouches(in view: UIView) {
        view.addGestureRecognizer(PulseTouch(wave: self))
    }

    func ripple(at point: CGPoint, strength: Float) -> Bool {
        guard renderingActive, window != nil, pipeline != nil, bounds.contains(point),
              !UIAccessibility.isReduceMotionEnabled else { return false }
        let position = SIMD2(Float(point.x / bounds.width), Float(point.y / bounds.height))
        return motion.ripple(at: position, strength: strength)
    }

    package func setPresentation(_ progress: Float, centerY: Float, compactHeight: Float) {
        motion.presentation = SIMD4(min(1, max(0, progress)), min(0.9, max(0.1, centerY)), 0,
                                    min(1, max(0.1, compactHeight)))
    }

    @discardableResult
    package func setRenderingActive(_ active: Bool) -> Bool {
        guard renderingActive != active else { return false }
        renderingActive = active
        sync()
        return true
    }

    private func sync() {
        surface?.isPaused = !renderingActive || window == nil
        lastFrame = 0
        lastSample = 0
        motion.receive(PulseAudioFrame(), delay: 0)
        motion.clearRipples()
    }

    package override func didMoveToWindow() {
        super.didMoveToWindow()
        sync()
    }

    package override func layoutSubviews() {
        super.layoutSubviews()
        surface?.frame = bounds
    }

    package func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    package func draw(in view: MTKView) {
        guard renderingActive, window != nil, bounds.width > 0, bounds.height > 0,
              let pipeline, let queue, inFlight.wait(timeout: .now()) == .success else { return }
        let process = ProcessInfo.processInfo
        let reduced = UIAccessibility.isReduceMotionEnabled
        let thermal = process.thermalState
        let constrained = scaledDown || process.isLowPowerModeEnabled || thermal == .fair
        let limited = thermal == .serious || thermal == .critical
        let fps = thermal == .critical ? 15 : (reduced || limited || constrained ? 30 : 60)
        if view.preferredFramesPerSecond != fps { view.preferredFramesPerSecond = fps }
        let scale: CGFloat = limited || reduced ? 0.85 : (constrained ? 1.12 : 1.5)
        let size = CGSize(width: ceil(bounds.width * scale), height: ceil(bounds.height * scale))
        if view.drawableSize != size { view.drawableSize = size }
        guard let descriptor = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let command = queue.makeCommandBuffer(), let encoder = command.makeRenderCommandEncoder(descriptor: descriptor) else {
            inFlight.signal()
            return
        }
        let now = CACurrentMediaTime()
        let dt = lastFrame > 0 ? Float(min(now - lastFrame, 0.125)) : 1 / Float(fps)
        lastFrame = now
        if now - lastSample >= (fps == 60 ? 1.0 / 34 : 1.0 / 17) {
            lastSample = now
            onAudioFrame?()
        }
        var uniforms = motion.step(dt, size: SIMD2(Float(size.width), Float(size.height)),
                                   dark: traitCollection.userInterfaceStyle == .dark, reduced: reduced,
                                   detail: limited || reduced ? 0.35 : (constrained ? 0.60 : 1))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PulseUniforms>.size, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        command.addCompletedHandler { [weak self, inFlight] buffer in
            let time = buffer.gpuEndTime - buffer.gpuStartTime
            inFlight.signal()
            guard time > 0 else { return }
            DispatchQueue.main.async { self?.measure(time) }
        }
        command.present(drawable)
        command.commit()
    }

    private func measure(_ time: Double) {
        gpuTime += (time - gpuTime) * 0.12
        if scaledDown {
            load = gpuTime < 0.007 ? load + 1 : 0
            if load >= 180 { scaledDown = false; load = 0 }
        } else {
            load = gpuTime > 0.012 ? load + 1 : 0
            if load >= 18 { scaledDown = true; load = 0 }
        }
    }
}
#endif
