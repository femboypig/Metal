#if os(iOS)
import UIKit
import MetalKit
package final class MixBurstView: MTKView, MTKViewDelegate {
    private struct Uniforms {
        var resolution: SIMD2<Float>
        var origin: SIMD2<Float>
        var time: Float
        var isDark: Float
        var cornerRadius: Float
        var padding: Float = 0
    }

    private static let resources: (device: MTLDevice, queue: MTLCommandQueue, pipeline: MTLRenderPipelineState)? = {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        do {
            let library = try device.makeLibrary(source: waveMetalShaderSource, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "waveVertexShader")
            descriptor.fragmentFunction = library.makeFunction(name: "mixBurstFragmentShader")
            let color = descriptor.colorAttachments[0]!
            color.pixelFormat = .bgra8Unorm
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.sourceAlphaBlendFactor = .one
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return (device, queue, try device.makeRenderPipelineState(descriptor: descriptor))
        } catch {
            return nil
        }
    }()

    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let originFraction: SIMD2<Float>
    private var startTime: CFTimeInterval = 0

    package init?(frame: CGRect, origin: CGPoint) {
        guard frame.width > 0, frame.height > 0, let resources = Self.resources else { return nil }
        queue = resources.queue
        pipeline = resources.pipeline
        originFraction = SIMD2<Float>(Float(min(1, max(0, origin.x / frame.width))),
                                      Float(min(1, max(0, origin.y / frame.height))))
        super.init(frame: frame, device: resources.device)
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        isOpaque = false
        backgroundColor = .clear
        layer.isOpaque = false
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        preferredFramesPerSecond = 60
        delegate = self
    }

    package required init(coder: NSCoder) { fatalError("MixBurstView is created programmatically") }

    package override func didMoveToWindow() {
        super.didMoveToWindow()
        isPaused = window == nil
        if window != nil { startTime = CACurrentMediaTime() }
    }

    package func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    package func draw(in view: MTKView) {
        guard startTime > 0 else { return }
        let elapsed = Float(CACurrentMediaTime() - startTime)
        if elapsed > 1.35 || UIAccessibility.isReduceMotionEnabled {
            isPaused = true
            delegate = nil
            removeFromSuperview()
            return
        }
        guard bounds.width > 0, drawableSize.width > 0, drawableSize.height > 0,
              let drawable = currentDrawable, let pass = currentRenderPassDescriptor,
              let command = queue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        let resolution = SIMD2<Float>(Float(drawableSize.width), Float(drawableSize.height))
        let radius: CGFloat = (window?.safeAreaInsets.top ?? 0) > 20 ? 42 : 12
        var uniforms = Uniforms(resolution: resolution, origin: originFraction * resolution,
            time: elapsed, isDark: traitCollection.userInterfaceStyle == .dark ? 1 : 0,
            cornerRadius: Float(radius * drawableSize.width / bounds.width))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        command.present(drawable)
        command.commit()
    }
}
#endif
