import Accelerate
import Foundation

package struct IntegratedLoudness: Codable {
    package static let descriptorID = "integrated_lufs"
    package static let source = "DSP / ITU-R BS.1770-5"
    package static let layoutRevision = 5

    package static func speakerGain(azimuth: Double, elevation: Double) -> Double? {
        guard (-180...180).contains(azimuth), (-90...90).contains(elevation) else { return nil }
        return abs(elevation) < 30 && (60...120).contains(abs(azimuth)) ? 1.41 : 1
    }
    private struct Biquad: Codable {
        let b0: Double
        let b1: Double
        let b2: Double
        let a1: Double
        let a2: Double
        var d1 = 0.0
        var d2 = 0.0

        mutating func filter(_ input: Double) -> Double {
            let output = input * b0 + d1
            d1 = input * b1 - output * a1 + d2
            d2 = input * b2 - output * a2
            return output
        }
    }
    private struct Channel: Codable {
        var shelf: Biquad
        var highPass: Biquad

        mutating func energy(_ value: Float) -> Double {
            let input = value.isFinite ? Double(value) : 0
            let weighted = highPass.filter(shelf.filter(input))
            return weighted * weighted
        }
    }

    package let sampleRate: Double
    package let channels: Int
    private let hop: Int
    private var left: Channel
    private var right: Channel
    private var surround: [Channel]?
    private var surroundGains: [Double]?
    private var pendingEnergy = 0.0
    private var blocks: [Double] = []
    package private(set) var frames = 0

    package init?(rate: Double, channels: Int, surroundGains: [Double]? = nil) {
        guard rate.isFinite, (8000...384_000).contains(rate),
              (channels == 1 || channels == 2 || surroundGains?.count == channels) else { return nil }
        self.sampleRate = rate
        self.channels = channels
        self.hop = Int((rate / 10).rounded())
        // Bilinear mapping of the BS.1770 K-weighting filters.
        // Reference parameters: Annex 1 and the libebur128 filter design.
        let shelfK = tan(Double.pi * 1681.974450955533 / rate)
        let shelfSquared = shelfK * shelfK
        let shelfDamping = shelfK / 0.7071752369554196
        let shelfNorm = 1 + shelfDamping + shelfSquared
        let highShelfGain = pow(10, 3.999843853973347 / 20)
        let transitionGain = pow(highShelfGain, 0.4996667741545416)
        let shelf = Biquad(b0: (highShelfGain + transitionGain * shelfDamping + shelfSquared) / shelfNorm,
            b1: 2 * (shelfSquared - highShelfGain) / shelfNorm,
            b2: (highShelfGain - transitionGain * shelfDamping + shelfSquared) / shelfNorm,
            a1: 2 * (shelfSquared - 1) / shelfNorm, a2: (1 - shelfDamping + shelfSquared) / shelfNorm)
        let passK = tan(Double.pi * 38.13547087602444 / rate)
        let passSquared = passK * passK
        let passDamping = passK / 0.5003270373238773
        let passNorm = 1 + passDamping + passSquared
        let highPass = Biquad(b0: 1, b1: -2, b2: 1,
            a1: 2 * (passSquared - 1) / passNorm, a2: (1 - passDamping + passSquared) / passNorm)
        left = Channel(shelf: shelf, highPass: highPass)
        right = left
        self.surroundGains = surroundGains
        if surroundGains != nil { surround = Array(repeating: left, count: channels) }
    }

    package mutating func consume(_ first: Float, _ second: Float = 0) {
        pendingEnergy += left.energy(first)
        if channels == 2 { pendingEnergy += right.energy(second) }
        finishFrame()
    }

    package mutating func consumeSurround(sample: (Int) -> Float) {
        guard let gains = surroundGains, surround != nil else { return }
        for i in gains.indices where gains[i] > 0 {
            pendingEnergy += gains[i] * surround![i].energy(sample(i))
        }
        finishFrame()
    }

    private mutating func finishFrame() {
        frames += 1
        if frames % hop == 0 {
            blocks.append(pendingEnergy / Double(hop))
            pendingEnergy = 0
        }
    }

    package func integrated() -> Float? {
        guard blocks.count >= 4 else { return nil }
        let absolute = pow(10.0, (-70 + 0.691) / 10)
        var gated: [Double] = []
        for i in 0...(blocks.count - 4) {
            let energy = (blocks[i] + blocks[i + 1] + blocks[i + 2] + blocks[i + 3]) * 0.25
            if energy.isFinite, energy >= absolute { gated.append(energy) }
        }
        guard !gated.isEmpty else { return nil }
        let relative = gated.reduce(0, +) / Double(gated.count) * 0.1
        let final = gated.filter { $0 >= relative }
        guard !final.isEmpty else { return nil }
        return Float(-0.691 + 10 * log10(final.reduce(0, +) / Double(final.count)))
    }
}


/// Four-phase interpolating peak meter from BS.1770-5 Annex 2. Each
/// channel keeps eleven samples across a checkpoint so peaks at window
/// boundaries are measured identically to peaks inside a window.
package struct TruePeakMeter: Codable {
    package static let descriptorID = "true_peak_dbtp"
    // The Annex 2 interpolator operates on normalized sample times. Its
    // filter coefficients do not depend on the input PCM sample rate.
    package static let rateRevision = 2
    package static let source = "DSP / ITU-R BS.1770-5 Annex 2"
    private static let phases: [[Float]] = [
        [0.0017089843750, 0.0109863281250, -0.0196533203125, 0.0332031250000, -0.0594482421875, 0.1373291015625,
         0.9721679687500, -0.1022949218750, 0.0476074218750, -0.0266113281250, 0.0148925781250, -0.0083007812500],
        [-0.0291748046875, 0.0292968750000, -0.0517578125000, 0.0891113281250, -0.1665039062500, 0.4650878906250,
         0.7797851562500, -0.2003173828125, 0.1015625000000, -0.0582275390625, 0.0330810546875, -0.0189208984375],
        [-0.0189208984375, 0.0330810546875, -0.0582275390625, 0.1015625000000, -0.2003173828125, 0.7797851562500,
         0.4650878906250, -0.1665039062500, 0.0891113281250, -0.0517578125000, 0.0292968750000, -0.0291748046875],
        [-0.0083007812500, 0.0148925781250, -0.0266113281250, 0.0476074218750, -0.1022949218750, 0.9721679687500,
         0.1373291015625, -0.0594482421875, 0.0332031250000, -0.0196533203125, 0.0109863281250, 0.0017089843750],
    ]
    private var tails: [[Float]]
    private var peak: Float = 0
    package private(set) var frames = 0

    package init?(rate: Double, channels: Int) {
        guard rate.isFinite, (8_000...384_000).contains(rate), (1...32).contains(channels) else { return nil }
        tails = Array(repeating: Array(repeating: 0, count: 11), count: channels)
    }

    package mutating func consume(channel: Int, samples: UnsafeBufferPointer<Float>) {
        guard !samples.isEmpty, tails.indices.contains(channel) else { return }
        let block = tails[channel] + samples.map { $0.isFinite ? $0 : 0 }
        tails[channel] = Array(block.suffix(11))
        if channel == 0 { frames += samples.count }
        peak = max(peak, Self.peak(block, count: samples.count))
    }

    package func integrated() -> Float? {
        guard frames > 0 else { return nil }
        let tailPeak = tails.map { Self.peak($0 + Array(repeating: 0, count: 11), count: 11) }.max() ?? 0
        return 20 * log10(max(1e-12, max(peak, tailPeak)))
    }

    private static func peak(_ block: [Float], count: Int) -> Float {
        var largest = block.reduce(Float(0)) { max($0, abs($1)) }
        #if canImport(Accelerate)
        var interpolated = Array(repeating: Float(0), count: count)
        for phase in phases {
            vDSP_conv(block, 1, phase, 1, &interpolated, 1, vDSP_Length(count), 12)
            var maximum: Float = 0
            vDSP_maxmgv(interpolated, 1, &maximum, vDSP_Length(count))
            largest = max(largest, maximum)
        }
        #else
        for phase in phases {
            for index in 0..<count {
                var value: Float = 0
                for tap in 0..<12 { value += block[index + tap] * phase[tap] }
                largest = max(largest, abs(value))
            }
        }
        #endif
        return largest
    }
}
