import Foundation
import Metal

@main
enum MetalShaderChecks {
    static func main() throws {
        let file = try String(contentsOfFile: "Metal/Modules/Design/Shaders.swift", encoding: .utf8)
        let marker = "package let waveMetalShaderSource = \"\"\""
        guard let start = file.range(of: marker),
              let end = file.range(of: "\"\"\"", range: start.upperBound..<file.endIndex) else {
            fatalError("Embedded Metal shader source is missing")
        }
        let source = String(file[start.upperBound..<end.lowerBound])
        checkLayout(source)
        if CommandLine.arguments.count == 2 {
            try source.write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
        }
        guard let device = MTLCreateSystemDefaultDevice() else {
            print("Metal render checks skipped because this runner has no GPU")
            return
        }
        let library = try device.makeLibrary(source: source, options: nil)
        for name in ["waveFragmentShader", "mixBurstFragmentShader"] {
            let pipeline = MTLRenderPipelineDescriptor()
            pipeline.vertexFunction = library.makeFunction(name: "waveVertexShader")
            pipeline.fragmentFunction = library.makeFunction(name: name)
            precondition(pipeline.vertexFunction != nil && pipeline.fragmentFunction != nil)
            pipeline.colorAttachments[0].pixelFormat = .bgra8Unorm
            let state = try device.makeRenderPipelineState(descriptor: pipeline)
            if name == "waveFragmentShader" { checkField(device, state) }
        }
        print("Pulse and remix Metal pipelines compiled. Pulse field rendered offscreen.")
    }

    private static func checkLayout(_ source: String) {
        let fields: [(String, KeyPath<PulseUniforms, SIMD4<Float>>)] = [
            ("viewport", \.viewport), ("presentation", \.presentation), ("bands", \.bands),
            ("impact", \.impact), ("texture", \.texture), ("character", \.character),
            ("flow", \.flow), ("primary", \.primary), ("secondary", \.secondary),
            ("accent", \.accent), ("tint", \.tint), ("touchA", \.touchA), ("touchB", \.touchB), ("touchC", \.touchC), ("burst", \.burst)
        ]
        let declaration = "struct PulseUniforms {\n" + fields.map { "    float4 \($0.0);" }.joined(separator: "\n") + "\n};"
        precondition(source.contains(declaration), "Metal uniform order must match Swift")
        precondition(MemoryLayout<PulseUniforms>.alignment == 16 && MemoryLayout<PulseUniforms>.stride == 240)
        for (index, field) in fields.enumerated() {
            precondition(MemoryLayout<PulseUniforms>.offset(of: field.1) == index * 16)
        }
        print("Pulse uniform order, offsets, alignment and stride passed")
    }

    private static func checkField(_ device: MTLDevice, _ state: MTLRenderPipelineState) {
        let width = 64, height = 120
        let rowBytes = 256
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                      width: width, height: height, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .private
        let texture = device.makeTexture(descriptor: descriptor)!
        let readback = device.makeBuffer(length: rowBytes * height, options: .storageModeShared)!
        let queue = device.makeCommandQueue()!
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store

        func render(_ settings: PulseUniforms) -> [UInt8] {
            var uniforms = settings
            let command = queue.makeCommandBuffer()!
            let encoder = command.makeRenderCommandEncoder(descriptor: pass)!
            encoder.setRenderPipelineState(state)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PulseUniforms>.size, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            let blit = command.makeBlitCommandEncoder()!
            blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: width, height: height, depth: 1), to: readback,
                      destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * height)
            blit.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            precondition(command.status == .completed, command.error?.localizedDescription ?? "GPU command failed")
            let bytes = readback.contents().assumingMemoryBound(to: UInt8.self)
            return Array(UnsafeBufferPointer(start: bytes, count: rowBytes * height))
        }

        var u = PulseUniforms()
        u.viewport = SIMD4(Float(width), Float(height), 0.7, 0)
        u.presentation = SIMD4(1, 0.45, 0, 0.36)
        u.flow = SIMD4(0.3, 1, 1, 1)
        u.primary = SIMD4(0.95, 0.26, 0.44, 0)
        u.secondary = SIMD4(0.19, 0.65, 0.72, 0)
        u.accent = SIMD4(0.96, 0.55, 0.21, 0)
        u.tint = SIMD4(0.70, 0.37, 0.60, 0)
        let idle = render(u)
        u.bands = SIMD4(0.8, 0.86, 0.2, 0.42)
        u.impact = SIMD4(0.84, 0.6, 0.68, 0.7)
        u.texture = SIMD4(0.32, 0.25, 0.42, 0.31)
        u.burst = SIMD4(0.44, 0.93, 0.3, 1)
        let hit = render(u)
        precondition(zip(idle, hit).filter { abs(Int($0.0) - Int($0.1)) >= 12 }.count > width * height / 3)
        var withoutAttack = u
        withoutAttack.burst = .zero
        withoutAttack.impact.x = 0
        withoutAttack.impact.y = 0
        withoutAttack.impact.z = 0
        let steady = render(withoutAttack)
        var atLaunch = u
        atLaunch.burst.x = 0.04
        let launch = render(atLaunch)
        let outerStart = Int(Double(height) * 0.79) * rowBytes
        let extended = stride(from: outerStart + 3, to: hit.count, by: 4).filter {
            Int(hit[$0]) - Int(steady[$0]) > 10
        }
        precondition(extended.count > width, "Strong attacks must extend rays beyond the body")
        let reached = extended.filter { Int(hit[$0]) - Int(launch[$0]) > 10 }
        precondition(reached.count > width, "Ray tips must travel outward after launch")
        u.touchA = SIMD4(0.47, 0.41, 0.17, 1)
        let touched = render(u)
        var changed = 0
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * rowBytes + x * 4
                precondition(hit[offset + 3] == touched[offset + 3], "Touch must keep the silhouette in place")
                guard hit[offset..<(offset + 3)] != touched[offset..<(offset + 3)] else { continue }
                let dx = (Float(x) + 0.5) / Float(width) - 0.47
                let dy = (Float(y) + 0.5 - Float(height) * 0.41) / Float(width)
                precondition(dx * dx + dy * dy < 0.27 * 0.27, "Touch must stay local")
                changed += 1
            }
        }
        precondition(changed > 30, "Touch must change the pigment")
        u.presentation.z = 1
        let reducedWithTouch = render(u)
        u.touchA = .zero
        precondition(reducedWithTouch == render(u), "Reduce Motion must suppress the ripple")
        u.viewport.w = 1
        u.presentation = SIMD4(0, 0.18, 1, 0.36)
        u.flow.z = 0.35
        let compact = render(u)
        precondition(compact[(height / 2 * rowBytes)...].allSatisfy { $0 == 0 })
        precondition(compact.enumerated().contains { $0.offset % 4 == 3 && $0.element > 45 })
        for x in [0, width - 1] {
            let edgeAlpha = (0..<height).map { hit[$0 * rowBytes + x * 4 + 3] }.max() ?? 0
            precondition(edgeAlpha > 48, "Pulse must reach both physical sides of the viewport")
        }
        for field in [idle, hit, touched, compact] {
            for x in 0..<width {
                precondition(field[(height - 1) * rowBytes + x * 4 + 3] <= 4,
                             "Pulse must meet the lower edge without a hard seam")
            }
            for i in stride(from: 0, to: field.count, by: 4) {
                precondition(max(field[i], max(field[i + 1], field[i + 2])) <= field[i + 3],
                             "Pulse must output premultiplied color")
            }
        }
    }
}
