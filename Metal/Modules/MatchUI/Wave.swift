#if os(iOS)
import UIKit
import MetalKit
import Design
import Match
import Audio
package final class Wave: UIView, MTKViewDelegate {

    private struct WaveUniforms {
        var resolution: SIMD2<Float> = .zero
        var time: Float = 0.0
        var amplitude: Float = 0.7
        var isPlaying: Float = 0.0
        var isDark: Float = 1.0
        var hasThemeColor: Float = 0.0
        var mixShake: Float = 0.0
        var themeColor: SIMD3<Float> = .zero
        var audio: SIMD4<Float> = .zero
        var vocal: SIMD4<Float> = .zero
        var dynamics: SIMD4<Float> = SIMD4(1, 1, 1, 1)
        var vibeTint: SIMD3<Float> = Mode.forYou.tint
        var presentation: SIMD4<Float> = .zero
    }

    package var onAudioFrame: (() -> Void)?
    private var lastAudioSample: CFTimeInterval = 0
    private var targetAudio = PulseAudioFrame()
    private var smoothedAudio = SIMD4<Float>.zero
    private var smoothedVocal: Float = 0
    private var currentBPM: Float = 120
    private var targetVibe = Mode.forYou
    private var vibeDynamics = Mode.forYou.dynamics
    private var vibeTint = Mode.forYou.tint
    private var presentation = SIMD4<Float>(0, 0.43, 0, 0.35)
    private var presentationTarget = SIMD4<Float>(0, 0.43, 0, 0.35)
    private var renderingActive = true

    private var mtkView: MTKView?
    private var device: MTLDevice?
    private var commandQueue: MTLCommandQueue?
    private var pipelineState: MTLRenderPipelineState?

    private var shakeStartedAt: CFTimeInterval = -100
    private var elapsedTime: Float = 0.0
    private var lastFrameTime: CFTimeInterval = 0.0
    private var isPlayingState: Bool = false
    private var currentAmplitude: Float = 0.7
    private var targetAmplitude: Float = 0.7

    private var currentThemeColor: SIMD3<Float> = .zero
    private var targetThemeColor: SIMD3<Float> = .zero
    private var hasThemeColor: Bool = false

    package override init(frame: CGRect) {
        super.init(frame: frame)
        setupMetalPipeline()
    }

    package required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupMetalPipeline()
    }

    private func setupMetalPipeline() {
        assert(MemoryLayout<WaveUniforms>.stride == 112, "Swift/Metal pulse uniforms must share the same layout")
        backgroundColor = .clear
        isUserInteractionEnabled = false
        clipsToBounds = true

        guard let metalDevice = MTLCreateSystemDefaultDevice() else { return }
        self.device = metalDevice
        self.commandQueue = metalDevice.makeCommandQueue()

        do {
            let library = try metalDevice.makeLibrary(source: waveMetalShaderSource, options: nil)
            let pipelineDescriptor = MTLRenderPipelineDescriptor()
            pipelineDescriptor.vertexFunction = library.makeFunction(name: "waveVertexShader")
            pipelineDescriptor.fragmentFunction = library.makeFunction(name: "waveFragmentShader")
            pipelineDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipelineDescriptor.colorAttachments[0].isBlendingEnabled = true
            pipelineDescriptor.colorAttachments[0].sourceRGBBlendFactor = .one
            pipelineDescriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            pipelineDescriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
            pipelineDescriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

            self.pipelineState = try metalDevice.makeRenderPipelineState(descriptor: pipelineDescriptor)

            let view = MTKView(frame: bounds, device: metalDevice)
            view.translatesAutoresizingMaskIntoConstraints = false
            view.delegate = self
            view.colorPixelFormat = .bgra8Unorm
            view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            view.isOpaque = false
            view.layer.isOpaque = false
            view.backgroundColor = .clear
            view.preferredFramesPerSecond = 60
            view.isPaused = false
            view.enableSetNeedsDisplay = false
            addSubview(view)

            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: topAnchor),
                view.leadingAnchor.constraint(equalTo: leadingAnchor),
                view.trailingAnchor.constraint(equalTo: trailingAnchor),
                view.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])

            self.mtkView = view
        } catch {
            // Pipeline creation failed; safe empty fallback
        }
    }

    package func setAudioFrame(_ frame: PulseAudioFrame) { targetAudio = frame }

    package func setVibe(_ vibe: Mode) { targetVibe = vibe }

    package func setPresentation(_ progress: Float, centerY: Float, compactHeight: Float) {
        presentationTarget.x = min(1, max(0, progress))
        presentationTarget.y = min(0.9, max(0.1, centerY))
        presentationTarget.w = min(1, max(0.1, compactHeight))
        presentation = presentationTarget
    }

    package func setRenderingActive(_ active: Bool) {
        guard renderingActive != active else { return }
        renderingActive = active
        mtkView?.isPaused = !active || window == nil
        if active { lastFrameTime = CACurrentMediaTime() }
    }

    package func shakeMix() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        shakeStartedAt = CACurrentMediaTime()
    }

    package func setPlaying(_ playing: Bool) {
        isPlayingState = playing
        targetAmplitude = playing ? 1.25 : 0.70
    }

    package func setThemeColor(_ color: UIColor?) {
        guard let color = color else {
            hasThemeColor = false
            return
        }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if color.getRed(&r, green: &g, blue: &b, alpha: &a) {
            targetThemeColor = SIMD3<Float>(Float(r), Float(g), Float(b))
            hasThemeColor = true
            if currentThemeColor == .zero {
                currentThemeColor = targetThemeColor
            }
        }
    }

    package override func didMoveToWindow() {
        super.didMoveToWindow()
        mtkView?.contentScaleFactor = min(2, max(1, traitCollection.displayScale))
        mtkView?.isPaused = window == nil || !renderingActive
        if window != nil {
            lastFrameTime = CACurrentMediaTime()
        }
    }

    package func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    package func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let renderPassDesc = view.currentRenderPassDescriptor,
              let pipeline = pipelineState,
              let commandQueue = commandQueue else { return }

        let now = CACurrentMediaTime()
        let dt = lastFrameTime > 0 ? Float(min(now - lastFrameTime, 0.1)) : 0.016
        lastFrameTime = now

        if now - lastAudioSample >= 0.05 {
            lastAudioSample = now
            onAudioFrame?()
        }
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let thermal = ProcessInfo.processInfo.thermalState
        let desiredFPS = reduceMotion || lowPower || thermal == .serious || thermal == .critical ? 30 : 60
        if view.preferredFramesPerSecond != desiredFPS { view.preferredFramesPerSecond = desiredFPS }
        let response = 1 - exp(-dt * 9)
        let slowResponse = 1 - exp(-dt * 3.5)
        let audio = isPlayingState ? SIMD4(targetAudio.bass, targetAudio.treble, targetAudio.loudness, targetAudio.energy) : .zero
        smoothedAudio += (audio - smoothedAudio) * response
        let vocalTarget = isPlayingState ? targetAudio.vocalPresence : 0
        let vocalResponse = 1 - exp(-dt * (vocalTarget > smoothedVocal ? 7 : 3))
        smoothedVocal += (vocalTarget - smoothedVocal) * vocalResponse
        currentBPM += ((isPlayingState ? targetAudio.bpm : 90) - currentBPM) * slowResponse
        vibeDynamics += (targetVibe.dynamics - vibeDynamics) * slowResponse
        vibeTint += (targetVibe.tint - vibeTint) * slowResponse
        presentation = presentationTarget
        presentation.z = reduceMotion ? 1 : 0

        let shakeAge = Float(now - shakeStartedAt)
        let shakeIntensity = max(0, 1 - shakeAge / 0.85)
        let tempo = min(1.65, max(0.55, currentBPM / 120))
        let speedMultiplier: Float = (isPlayingState ? 1.15 * tempo : 0.30) * vibeDynamics.x + shakeIntensity * 0.5
        elapsedTime += reduceMotion ? 0 : dt * speedMultiplier
        if elapsedTime > 10000.0 { elapsedTime = 0 }

        currentAmplitude += (targetAmplitude - currentAmplitude) * slowResponse

        if hasThemeColor {
            currentThemeColor += (targetThemeColor - currentThemeColor) * slowResponse
        }

        let drawableSize = view.drawableSize
        guard drawableSize.width > 0, drawableSize.height > 0 else { return }

        var uniforms = WaveUniforms(
            resolution: SIMD2<Float>(Float(drawableSize.width), Float(drawableSize.height)),
            time: elapsedTime,
            amplitude: currentAmplitude,
            isPlaying: isPlayingState ? 1.0 : 0.0,
            isDark: traitCollection.userInterfaceStyle == .dark ? 1.0 : 0.0,
            hasThemeColor: hasThemeColor ? 1.0 : 0.0,
            mixShake: shakeIntensity,
            themeColor: currentThemeColor,
            audio: smoothedAudio,
            vocal: SIMD4(smoothedVocal, 0, 0, 0),
            dynamics: vibeDynamics,
            vibeTint: vibeTint,
            presentation: presentation
        )

        guard let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDesc) else { return }

        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<WaveUniforms>.size, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}


// The same shader library renders both the ambient wave and the transient remix
// effect. GPU resources are cached; the overlay releases itself after the pulse.
#endif
