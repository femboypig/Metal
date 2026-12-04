import Accelerate
import AVFoundation
import CoreML
import Foundation

package struct VocalBenchmark: Codable {
    package let recordings: Int
    package let medians: [String: Double]
    package let means: [String: Double]
    package let data: String
    package let pitch: PitchBenchmark?

    package struct PitchBenchmark: Codable {
        let soloRecordings: Int
        let soloMetrics: [String: Double]
        let qualifiedMixtures: Int
        let measurableMixtures: Int
        let mixtureMedians: [String: Double]
        let data: String
    }

    package static let bundled: VocalBenchmark? = {
        guard let url = Bundle.main.url(forResource: "VocalBenchmark", withExtension: "json"),
              let bytes = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(VocalBenchmark.self, from: bytes)
    }()
}

package struct VocalAnalysis: Codable {
    package init(
        cursor: Double = 0, windows: [Window] = []
    ) {
        self.cursor = cursor
        self.windows = windows
    }

    package struct Window: Codable {
        package let start: Double
        package let end: Double
        package let energyFraction: Float
        package let levelDBFS: Float
        package let dynamicsDB: Float
        package var pitch: VocalPitch.Summary?
    }

    package static let revision = "umxhq-b62c91ce-fp16-window192-yin2"
    package static let ids = ["vocal---isolated_energy_fraction", "vocal---isolated_level_dbfs",
                      "vocal---isolated_dynamics_db", "vocal---median_f0_midi", "vocal---f0_span_semitones"]
    package var revision = VocalAnalysis.revision
    package var cursor = 0.0
    package var windows: [Window] = []

    package func descriptors(from start: Double = 0, through end: Double = .infinity) -> [MusicDescriptor] {
        let included = windows.filter { $0.end > start && $0.start < end }
        guard !included.isEmpty else { return [] }
        var duration: Float = 0
        var fraction: Float = 0
        var powers: Float = 0
        var spread: Float = 0
        var pitchWeight: Float = 0
        var pitchCenter: Float = 0
        var pitchSpan: Float = 0
        for window in included {
            let weight = Float(min(window.end, end) - max(window.start, start))
            fraction += window.energyFraction * weight
            powers += pow(10, window.levelDBFS / 10) * weight
            spread += window.dynamicsDB * weight
            duration += weight
            if let pitch = window.pitch {
                let observationWeight = weight * pitch.measuredFraction
                pitchCenter += pitch.medianMIDI * observationWeight
                pitchSpan += pitch.spanSemitones * observationWeight
                pitchWeight += observationWeight
            }
        }
        guard duration > 0 else { return [] }
        let values = [fraction / duration, 10 * log10(max(1e-12, powers / duration)), spread / duration]
        var descriptors = zip(Self.ids, values).map {
            MusicDescriptor(id: $0.0, value: $0.1, source: "Open-Unmix HQ / estimated vocal stem")
        }
        if pitchWeight > 0 {
            descriptors += zip(Self.ids.suffix(2), [pitchCenter / pitchWeight, pitchSpan / pitchWeight]).map {
                MusicDescriptor(id: $0.0, value: $0.1, source: "YIN / Open-Unmix HQ estimated vocal stem")
            }
        }
        return descriptors
    }
}

package final class VocalSeparator {
    package static let sampleRate = 44_100.0
    package static let fftSize = 4096
    package static let hop = 1024
    package static let frames = 192
    package static let bins = fftSize / 2 + 1
    package static let samples = (frames - 1) * hop

    private static let taper: [Float] = (0..<fftSize).map {
        0.5 - 0.5 * cos(2 * .pi * Float($0) / Float(fftSize))
    }

    private let compiled: URL
    private var model: MLModel?
    package var isLoaded: Bool { model != nil }
    package private(set) var lastPredictionSeconds: Double?

    package init(compiled: URL) { self.compiled = compiled }
    package func release() { model = nil }

    package func estimate(_ stereo: [[Float]], start: Double) throws -> VocalAnalysis.Window? {
        let mixture = try Self.spectrum(stereo)
        if model == nil {
            let configuration = MLModelConfiguration()
            configuration.computeUnits = .cpuOnly
            model = try MLModel(contentsOf: compiled, configuration: configuration)
        }
        guard let model else { throw CocoaError(.fileNoSuchFile) }
        let startInference = ProcessInfo.processInfo.systemUptime
        let estimated = try Self.predict(mixture, model: model)
        lastPredictionSeconds = ProcessInfo.processInfo.systemUptime - startInference
        let reconstructed = try Self.reconstruct(mixture, estimated: estimated)
        let edge = Self.fftSize / 2
        let upper = min(stereo.map(\.count).min() ?? 0, Self.samples - edge)
        guard upper - edge >= 22_050 else { return nil }
        var mixPower: Float = 0
        var voicePower: Float = 0
        var windows: [Float] = []
        for lower in stride(from: edge, to: upper, by: 4410) {
            let end = min(upper, lower + 4410)
            var power: Float = 0
            for index in lower..<end {
                let a = reconstructed[0][index], b = reconstructed[1][index]
                power += a * a + b * b
                let m = stereo[0][index], n = stereo[1][index]
                mixPower += m * m + n * n
            }
            voicePower += power
            if end - lower >= 2205 {
                windows.append(10 * log10(max(1e-12, power / Float((end - lower) * 2))))
            }
        }
        guard mixPower > 1e-5, voicePower > 1e-7, !windows.isEmpty else { return nil }
        windows.sort()
        let relative = min(1, max(0, voicePower / mixPower))
        let level = 10 * log10(max(1e-12, voicePower / Float((upper - edge) * 2)))
        let range = windows[(windows.count - 1) * 9 / 10] - windows[(windows.count - 1) / 10]
        let pitch = VocalPitch.summary(left: reconstructed[0], right: reconstructed[1], lower: edge, upper: upper)
        return VocalAnalysis.Window(start: start + Double(edge) / Self.sampleRate,
            end: start + Double(upper) / Self.sampleRate, energyFraction: relative, levelDBFS: level,
            dynamicsDB: range, pitch: pitch)
    }

    package static func decodeStereo(_ file: AVAudioFile, start: Double) throws -> [[Float]] {
        let sourceFormat = file.processingFormat
        let rate = sourceFormat.sampleRate
        guard rate > 0, (1...2).contains(Int(sourceFormat.channelCount)),
              let stereo = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        file.framePosition = min(file.length, AVAudioFramePosition((max(0, start) * rate).rounded(.down)))
        let available = min(file.length - file.framePosition, Int64(ceil(Double(samples) * rate / sampleRate)))
        guard available > 0, let input = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: AVAudioFrameCount(available))
        else { throw CocoaError(.fileReadCorruptFile) }
        try file.read(into: input)
        func channels(_ buffer: AVAudioPCMBuffer) throws -> [[Float]] {
            guard let data = buffer.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
            let count = min(samples, Int(buffer.frameLength))
            let left = Array(UnsafeBufferPointer(start: data[0], count: count))
            let right = buffer.format.channelCount > 1 ? Array(UnsafeBufferPointer(start: data[1], count: count)) : left
            return [left, right]
        }
        if rate == sampleRate { return try channels(input) }
        guard let converter = AVAudioConverter(from: sourceFormat, to: stereo),
              let output = AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: AVAudioFrameCount(samples)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var sent = false
        var failure: NSError?
        let status = converter.convert(to: output, error: &failure) { _, state in
            state.pointee = sent ? .endOfStream : .haveData
            if sent { return nil }
            sent = true
            return input
        }
        if let failure { throw failure }
        guard status != .error else { throw CocoaError(.fileReadCorruptFile) }
        return try channels(output)
    }

    package struct Spectrum {
        let real: [Float]
        let imaginary: [Float]
        let magnitude: [Float]
    }

    package static func spectrum(_ input: [[Float]]) throws -> Spectrum {
        guard input.count == 2, let setup = vDSP_create_fftsetup(12, FFTRadix(kFFTRadix2)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        defer { vDSP_destroy_fftsetup(setup) }
        let count = 2 * bins * frames
        var realSpectrum = Array(repeating: Float(0), count: count)
        var imaginarySpectrum = realSpectrum
        var magnitude = realSpectrum
        var real = Array(repeating: Float(0), count: fftSize)
        var imaginary = real
        for channel in 0..<2 {
            let wave = input[channel]
            for frame in 0..<frames {
                for i in 0..<fftSize {
                    var at = frame * hop + i - fftSize / 2
                    if at < 0 { at = -at }
                    else if at >= samples { at = 2 * samples - at - 2 }
                    real[i] = at < wave.count ? wave[at] * taper[i] : 0
                    imaginary[i] = 0
                }
                fft(&real, &imaginary, setup: setup, direction: FFTDirection(FFT_FORWARD))
                for bin in 0..<bins {
                    let index = (channel * bins + bin) * frames + frame
                    realSpectrum[index] = real[bin]
                    imaginarySpectrum[index] = imaginary[bin]
                    magnitude[index] = hypot(real[bin], imaginary[bin])
                }
            }
        }
        return Spectrum(real: realSpectrum, imaginary: imaginarySpectrum, magnitude: magnitude)
    }

    package static func predict(_ input: Spectrum, model: MLModel) throws -> [Float] {
        let tensor = try MLMultiArray(shape: [1, 2, NSNumber(value: bins), NSNumber(value: frames)], dataType: .float32)
        let to = tensor.dataPointer.bindMemory(to: Float.self, capacity: tensor.count)
        input.magnitude.withUnsafeBufferPointer { source in
            if let from = source.baseAddress { to.update(from: from, count: source.count) }
        }
        let features = try MLDictionaryFeatureProvider(dictionary: ["mixture": MLFeatureValue(multiArray: tensor)])
        guard let result = try model.prediction(from: features).featureValue(for: "vocals")?.multiArrayValue,
              result.count == tensor.count else { throw CocoaError(.fileReadCorruptFile) }
        if result.dataType == .float32, result.strides.map(\.intValue) == [2 * bins * frames, bins * frames, frames, 1] {
            let values = result.dataPointer.bindMemory(to: Float.self, capacity: result.count)
            return Array(UnsafeBufferPointer(start: values, count: result.count))
        }
        return (0..<result.count).map { result[$0].floatValue }
    }

    package static func reconstruct(_ mixture: Spectrum, estimated: [Float]) throws -> [[Float]] {
        guard estimated.count == mixture.magnitude.count,
              let setup = vDSP_create_fftsetup(12, FFTRadix(kFFTRadix2)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        defer { vDSP_destroy_fftsetup(setup) }
        var output = Array(repeating: Array(repeating: Float(0), count: samples + fftSize), count: 2)
        var weights = output[0]
        var real = Array(repeating: Float(0), count: fftSize)
        var imaginary = real
        for channel in 0..<2 {
            for frame in 0..<frames {
                for bin in 0..<bins {
                    let index = (channel * bins + bin) * frames + frame
                    guard estimated[index].isFinite else { throw CocoaError(.fileReadCorruptFile) }
                    let scale = max(0, min(1, estimated[index] / max(1e-7, mixture.magnitude[index])))
                    real[bin] = mixture.real[index] * scale
                    imaginary[bin] = mixture.imaginary[index] * scale
                }
                for i in 1..<(fftSize / 2) {
                    real[fftSize - i] = real[i]
                    imaginary[fftSize - i] = -imaginary[i]
                }
                fft(&real, &imaginary, setup: setup, direction: FFTDirection(FFT_INVERSE))
                for i in 0..<fftSize {
                    let position = frame * hop + i
                    output[channel][position] += real[i] * taper[i] / Float(fftSize)
                    if channel == 0 { weights[position] += taper[i] * taper[i] }
                }
            }
        }
        let lower = fftSize / 2
        return output.map { channel in
            (lower..<(lower + samples)).map { channel[$0] / max(1e-8, weights[$0]) }
        }
    }

    private static func fft(_ real: inout [Float], _ imag: inout [Float], setup: FFTSetup, direction: FFTDirection) {
        real.withUnsafeMutableBufferPointer { re in
            imag.withUnsafeMutableBufferPointer { im in
                if let r = re.baseAddress, let i = im.baseAddress {
                    var split = DSPSplitComplex(realp: r, imagp: i)
                    vDSP_fft_zip(setup, &split, 1, 12, direction)
                }
            }
        }
    }
}

/// YIN-style normalized difference on the estimated mono stem.
package enum VocalPitch {
    package struct Summary: Codable {
        let medianMIDI: Float
        let spanSemitones: Float
        let measuredFraction: Float
        // Frame times are relative to the analyzed audio window, rather
        // than a made-up uniform timeline. Unvoiced frames are omitted.
        var contour: [Observation]?
    }

    package static func summary(left: [Float], right: [Float], lower: Int, upper: Int) -> Summary? {
        let frames = observations(left: left, right: right, lower: lower, upper: upper)
        guard frames.count >= 24 else { return nil }
        let midi = frames.map { 69 + 12 * log2($0.hertz / 440) }.sorted()
        let seconds = Double(min(upper, left.count, right.count) - lower) / Double(inputRate)
        let measured = Double(frames.count * hop) / Double(rate)
        return Summary(medianMIDI: quantile(midi, at: 0.5),
            spanSemitones: quantile(midi, at: 0.9) - quantile(midi, at: 0.1),
            measuredFraction: Float(min(1, measured / seconds)), contour: frames)
    }

    private static func quantile(_ sorted: [Float], at fraction: Float) -> Float {
        let position = Float(sorted.count - 1) * fraction
        let lower = Int(position)
        let upper = min(lower + 1, sorted.count - 1)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * (position - Float(lower))
    }

    package static let inputRate = 44_100
    package static let rate = 8_820
    package static let hop = 221
    private static let frame = 384
    private static let comparison = 256
    private static let lowLag = 12
    private static let highLag = 127

    package struct Observation: Codable {
        let time: Double
        let hertz: Float
    }

    package static func observations(left: [Float], right: [Float], lower: Int, upper: Int) -> [Observation] {
        let decimation = inputRate / rate
        let upper = min(upper, left.count, right.count)
        guard lower >= 0, upper - lower >= frame * decimation else { return [] }
        var mono: [Float] = []
        mono.reserveCapacity((upper - lower) / decimation)
        for index in stride(from: lower, through: upper - decimation, by: decimation) {
            var value: Float = 0
            for offset in 0..<decimation {
                value += left[index + offset] + right[index + offset]
            }
            mono.append(value / Float(2 * decimation))
        }
        var result: [Observation] = []
        var differences = Array(repeating: Float(0), count: highLag + 1)
        for start in stride(from: 0, through: mono.count - frame, by: hop) {
            var energy: Float = 0
            for i in start..<(start + frame) { energy += mono[i] * mono[i] }
            guard energy / Float(frame) > 1e-6 else { continue }
            var sum: Float = 0
            for lag in 1...highLag {
                var distance: Float = 0
                for i in start..<(start + comparison) {
                    let difference = mono[i] - mono[i + lag]
                    distance += difference * difference
                }
                sum += distance
                differences[lag] = sum > 1e-10 ? distance * Float(lag) / sum : 1
            }
            let candidate = (lowLag..<highLag).first {
                differences[$0] < 0.17 && differences[$0] <= differences[$0 - 1] && differences[$0] < differences[$0 + 1]
            }
            guard let lag = candidate else { continue }
            let a = differences[lag - 1], b = differences[lag], c = differences[lag + 1]
            let curvature = a - 2 * b + c
            let adjustment = curvature > 1e-6 ? max(-0.5, min(0.5, (a - c) / (2 * curvature))) : 0
            let hertz = Float(rate) / (Float(lag) + adjustment)
            result.append(.init(time: Double(lower) / Double(inputRate) +
                Double(start + (comparison + lag) / 2) / Double(rate), hertz: hertz))
        }
        return result
    }
}
