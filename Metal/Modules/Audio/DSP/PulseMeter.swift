import Foundation

package struct PulseAudioFrame {
    package init(
        bass: Float = 0, treble: Float = 0, loudness: Float = 0, energy: Float = 0,
        vocalPresence: Float = 0, bpm: Float = 120
    ) {
        self.bass = bass
        self.treble = treble
        self.loudness = loudness
        self.energy = energy
        self.vocalPresence = vocalPresence
        self.bpm = bpm
    }

    package var bass: Float = 0
    package var treble: Float = 0
    package var loudness: Float = 0
    package var energy: Float = 0
    package var vocalPresence: Float = 0
    package var bpm: Float = 120

    package static func blend(_ values: [(PulseAudioFrame, Float)]) -> PulseAudioFrame {
        let total = values.reduce(Float(0)) { $0 + max(0, $1.1) }
        guard total > 0.0001 else { return PulseAudioFrame() }
        var result = PulseAudioFrame(bpm: 0)
        for (frame, rawWeight) in values {
            let weight = max(0, rawWeight) / total
            result.bass += frame.bass * weight
            result.treble += frame.treble * weight
            result.loudness += frame.loudness * weight
            result.energy += frame.energy * weight
            result.vocalPresence += frame.vocalPresence * weight
            result.bpm += frame.bpm * weight
        }
        return result
    }
}

/// Low/high bands plus a two-stage 300–3400 Hz band-pass for vocal presence.
/// This measures midrange energy, not isolated or recognized singing.
/// The same processor is exercised with silence and synthetic tones in CI.
package struct PulseBandAnalyzer {
    private var bassLow = 0.0
    private var trebleLow = 0.0
    private var vocalHigh = SIMD2<Double>.zero
    private var vocalLow = SIMD2<Double>.zero
    private var squares = SIMD4<Double>.zero
    private var count = 0
    private var previousRMS = 0.0
    private let bassCoefficient: Double
    private let trebleCoefficient: Double
    private let vocalHighCoefficient: Double
    private let vocalLowCoefficient: Double
    package let hop: Int

    package init(sampleRate: Double, hop: Int = 1024) {
        self.hop = hop
        bassCoefficient = 1 - exp(-2 * Double.pi * 180 / sampleRate)
        trebleCoefficient = 1 - exp(-2 * Double.pi * 2500 / sampleRate)
        vocalHighCoefficient = 1 - exp(-2 * Double.pi * 300 / sampleRate)
        vocalLowCoefficient = 1 - exp(-2 * Double.pi * 3400 / sampleRate)
    }

    package mutating func consume(_ sample: Double) -> PulseAudioFrame? {
        let value = sample.isFinite ? sample : 0
        bassLow += bassCoefficient * (value - bassLow)
        trebleLow += trebleCoefficient * (value - trebleLow)
        let high = value - trebleLow
        vocalHigh.x += vocalHighCoefficient * (value - vocalHigh.x)
        let highPassed = value - vocalHigh.x
        vocalHigh.y += vocalHighCoefficient * (highPassed - vocalHigh.y)
        vocalLow.x += vocalLowCoefficient * (highPassed - vocalHigh.y - vocalLow.x)
        vocalLow.y += vocalLowCoefficient * (vocalLow.x - vocalLow.y)
        squares += SIMD4(bassLow * bassLow, high * high, value * value, vocalLow.y * vocalLow.y)
        count += 1
        guard count >= hop else { return nil }
        let rms = sqrt(squares.z / Double(count))
        func normalized(_ rms: Double, floor: Double, span: Double) -> Float {
            Float(min(1, max(0, (20 * log10(max(rms, 0.000001)) - floor) / span)))
        }
        let vocalRMS = sqrt(squares.w / Double(count))
        let presence = min(1, vocalRMS / max(rms, 0.000001) / 0.65)
        let result = PulseAudioFrame(
            bass: normalized(sqrt(squares.x / Double(count)), floor: -55, span: 45),
            treble: normalized(sqrt(squares.y / Double(count)), floor: -65, span: 50),
            loudness: normalized(rms, floor: -60, span: 55),
            energy: Float(min(1, max(0, (rms - previousRMS) * 9 + rms * 2))),
            vocalPresence: normalized(vocalRMS, floor: -55, span: 45) * Float(presence))
        previousRMS = rms
        squares = .zero
        count = 0
        return result
    }
}
