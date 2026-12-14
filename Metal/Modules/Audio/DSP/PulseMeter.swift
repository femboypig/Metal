import Accelerate
import Foundation

package struct PulseAudioFrame {
    package var subBass: Float = 0
    package var bass: Float = 0
    package var midrange: Float = 0
    package var treble: Float = 0
    package var loudness: Float = 0
    package var flux: Float = 0
    package var onset: Float = 0
    package var centroid: Float = 0
    package var flatness: Float = 0
    package var dynamics: Float = 0
    package var vocal: Float = 0
    package var stereoWidth: Float = 0
    package var stereoPan: Float = 0
    package var structure: Float = 0
    package var bpm: Float = 0
    package var beatPhase: Float = 0
    package var beatConfidence: Float = 0

    package init() {}

    package static func blend(_ frames: [(PulseAudioFrame, Float)]) -> PulseAudioFrame {
        let total = frames.reduce(Float(0)) { $0 + max(0, $1.1) }
        guard total > 0.0001 else { return PulseAudioFrame() }
        var result = PulseAudioFrame()
        var beat = SIMD2<Float>.zero
        var tempoWeight: Float = 0
        var hintedTempo: Float = 0
        var hintWeight: Float = 0
        for (frame, weight) in frames where weight > 0 {
            let gain = weight / total
            result.subBass += frame.subBass * gain
            result.bass += frame.bass * gain
            result.midrange += frame.midrange * gain
            result.treble += frame.treble * gain
            result.loudness += frame.loudness * gain
            result.flux += frame.flux * gain
            result.onset += frame.onset * gain
            result.centroid += frame.centroid * gain
            result.flatness += frame.flatness * gain
            result.dynamics += frame.dynamics * gain
            result.vocal += frame.vocal * gain
            result.stereoWidth += frame.stereoWidth * gain
            result.stereoPan += frame.stereoPan * gain
            result.structure += frame.structure * gain
            if frame.bpm > 0 {
                hintedTempo += frame.bpm * gain
                hintWeight += gain
            }
            let rhythmGain = gain * frame.beatConfidence
            if rhythmGain > 0 {
                beat += SIMD2(cos(frame.beatPhase * 2 * .pi), sin(frame.beatPhase * 2 * .pi)) * rhythmGain
                result.bpm += frame.bpm * rhythmGain
                tempoWeight += rhythmGain
            }
        }
        if tempoWeight > 0 {
            result.bpm /= tempoWeight
            let phase = atan2(beat.y, beat.x) / (2 * .pi)
            result.beatPhase = phase < 0 ? phase + 1 : phase
            result.beatConfidence = min(1, sqrt(beat.x * beat.x + beat.y * beat.y))
        } else if hintWeight > 0 {
            result.bpm = hintedTempo / hintWeight
        }
        return result
    }
}

/// One overlapped FFT window. Power is combined across channels, so phase
/// cancellation cannot remove an audible frequency from the visualizer.
package final class PulseBandAnalyzer {
    package static let size = 2048
    package let hop = 1024
    private let rate: Double
    private let plan = vDSP_create_fftsetup(11, FFTRadix(kFFTRadix2))
    private let taper = (0..<PulseBandAnalyzer.size).map { Float(0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(PulseBandAnalyzer.size))) }
    private var real = [Float](repeating: 0, count: PulseBandAnalyzer.size)
    private var imaginary = [Float](repeating: 0, count: PulseBandAnalyzer.size)
    private var power = [Float](repeating: 0, count: PulseBandAnalyzer.size / 2)
    private var previous = [Float](repeating: 0, count: PulseBandAnalyzer.size / 2)
    private var baseline: Float = 0
    private var floor: Float = -48
    private var crest: Float = -48
    private var started = false

    package init(sampleRate: Double) { rate = max(1, sampleRate) }
    deinit { if let plan { vDSP_destroy_fftsetup(plan) } }

    package func measure(left: UnsafeBufferPointer<Float>, right: UnsafeBufferPointer<Float>? = nil) -> PulseAudioFrame {
        guard let plan, left.count == Self.size, right == nil || right?.count == Self.size else { return PulseAudioFrame() }
        for i in power.indices { power[i] = 0 }
        var level = SIMD3<Float>.zero
        func clean(_ sample: Float) -> Float { sample.isFinite ? sample : 0 }
        for i in left.indices {
            let l = clean(left[i]), r = right.map { clean($0[i]) } ?? l
            level += SIMD3(l * l, r * r, l * r)
        }
        func spectrum(_ samples: UnsafeBufferPointer<Float>) {
            for i in samples.indices {
                real[i] = clean(samples[i]) * taper[i]
                imaginary[i] = 0
            }
            real.withUnsafeMutableBufferPointer { real in
                imaginary.withUnsafeMutableBufferPointer { imaginary in
                    var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                    vDSP_fft_zip(plan, &split, 1, 11, FFTDirection(FFT_FORWARD))
                    for i in power.indices { power[i] += real[i] * real[i] + imaginary[i] * imaginary[i] }
                }
            }
        }

        spectrum(left)
        if let right { spectrum(right) }

        let rms = sqrt((level.x + level.y) / Float(Self.size * 2))
        let db = 20 * log10(max(rms, 0.000001))
        if !started { floor = db; crest = db }
        floor += (db - floor) * (db < floor ? 0.16 : 0.011)
        crest += (db - crest) * (db > crest ? 0.18 : 0.019)
        func unit(_ value: Float) -> Float { min(1, max(0, value)) }
        let audibility = unit((db + 82) / 32)
        var result = PulseAudioFrame()
        let absolute = unit((db + 52) / 54)
        let relative = unit((db - crest + 24) / 36)
        result.loudness = audibility * (0.19 + 0.52 * absolute + 0.26 * relative)
        result.dynamics = audibility * unit((crest - floor) / 30)
        let energy = max(0.000001, power.dropFirst().reduce(0, +))
        var bands = SIMD4<Float>.zero
        var centroid: Float = 0
        var flux: Float = 0
        var arithmetic: Float = 0
        var geometric: Float = 0
        var count: Float = 0
        let bin = Float(rate / Double(Self.size))
        for i in 1..<power.count {
            let frequency = Float(i) * bin
            let value = power[i] / energy
            let magnitude = sqrt(value)
            flux += max(0, magnitude - previous[i])
            previous[i] = magnitude
            centroid += frequency * value
            if frequency > 50 && frequency < 14_000 {
                arithmetic += value
                geometric += log(max(0.00000001, value))
                count += 1
            }
            switch frequency {
            case ..<60: bands.x += value
            case ..<210: bands.y += value
            case ..<2700: bands.z += value
            default: bands.w += value
            }
        }
        let attack = started ? max(0, flux - baseline * 1.4) : 0
        baseline += (flux - baseline) * 0.09
        started = true
        result.subBass = sqrt(unit(bands.x)) * audibility
        result.bass = sqrt(unit(bands.y)) * audibility
        result.midrange = sqrt(unit(bands.z)) * audibility
        result.treble = sqrt(unit(bands.w)) * audibility
        result.flux = unit(attack / 3.2) * audibility
        result.onset = unit((attack - 0.10) / 1.42) * audibility
        result.centroid = unit(log2(max(70, centroid) / 70) / 7.5) * audibility
        if count > 0 { result.flatness = unit(exp(geometric / count) / max(0.00000001, arithmetic / count)) * audibility }
        result.stereoWidth = unit(0.5 - level.z / max(0.000001, level.x + level.y)) * audibility
        result.stereoPan = (level.y - level.x) / max(0.000001, level.x + level.y) * audibility
        return result
    }
}
