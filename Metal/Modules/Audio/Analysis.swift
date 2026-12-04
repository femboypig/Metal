#if canImport(Core)
import Core
#endif
import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

package struct Segment: Codable {
    package init(
        start: Double, end: Double, embedding: [Float], rmsDBFS: Float, peakDBFS: Float,
        zeroCrossingRate: Float, crestFactorDB: Float, spectrum: IntelligenceSpectrum? = nil,
        stereoSideEnergy: Float? = nil, tags: [MusicDescriptor]? = nil,
        fragmentSignature: Data? = nil
    ) {
        self.start = start
        self.end = end
        self.embedding = embedding
        self.rmsDBFS = rmsDBFS
        self.peakDBFS = peakDBFS
        self.zeroCrossingRate = zeroCrossingRate
        self.crestFactorDB = crestFactorDB
        self.spectrum = spectrum
        self.stereoSideEnergy = stereoSideEnergy
        self.tags = tags
        self.fragmentSignature = fragmentSignature
    }

    package let start: Double
    package let end: Double
    package let embedding: [Float]
    package let rmsDBFS: Float
    package let peakDBFS: Float
    package let zeroCrossingRate: Float
    package let crestFactorDB: Float
    package var spectrum: IntelligenceSpectrum?
    package var stereoSideEnergy: Float?
    package var tags: [MusicDescriptor]?
    package var fragmentSignature: Data?
}

extension Segment {
    private enum CodingKeys: String, CodingKey {
        case start, end, embedding, packedEmbedding, rmsDBFS, peakDBFS, zeroCrossingRate, crestFactorDB
        case spectrum, stereoSideEnergy, tags, fragmentSignature
    }

    package init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        start = try fields.decode(Double.self, forKey: .start)
        end = try fields.decode(Double.self, forKey: .end)
        if let bytes = try fields.decodeIfPresent(Data.self, forKey: .packedEmbedding) {
            let stride = MemoryLayout<Float>.stride
            guard bytes.count.isMultiple(of: stride) else {
                throw DecodingError.dataCorruptedError(forKey: .packedEmbedding, in: fields,
                    debugDescription: "Invalid PCM-independent embedding length")
            }
            var vector = Array(repeating: Float(0), count: bytes.count / stride)
            _ = vector.withUnsafeMutableBytes { bytes.copyBytes(to: $0) }
            embedding = vector
        } else {
            embedding = try fields.decode([Float].self, forKey: .embedding)
        }
        rmsDBFS = try fields.decode(Float.self, forKey: .rmsDBFS)
        peakDBFS = try fields.decode(Float.self, forKey: .peakDBFS)
        zeroCrossingRate = try fields.decode(Float.self, forKey: .zeroCrossingRate)
        crestFactorDB = try fields.decode(Float.self, forKey: .crestFactorDB)
        spectrum = try fields.decodeIfPresent(IntelligenceSpectrum.self, forKey: .spectrum)
        stereoSideEnergy = try fields.decodeIfPresent(Float.self, forKey: .stereoSideEnergy)
        tags = try fields.decodeIfPresent([MusicDescriptor].self, forKey: .tags)
        fragmentSignature = try fields.decodeIfPresent(Data.self, forKey: .fragmentSignature)
    }

    package func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(start, forKey: .start)
        try fields.encode(end, forKey: .end)
        // Apple targets use little-endian IEEE 754 Float32. Keep exact values
        // without encoding a plist object and offset table entry for every component.
        try fields.encode(embedding.withUnsafeBytes { Data($0) }, forKey: .packedEmbedding)
        try fields.encode(rmsDBFS, forKey: .rmsDBFS)
        try fields.encode(peakDBFS, forKey: .peakDBFS)
        try fields.encode(zeroCrossingRate, forKey: .zeroCrossingRate)
        try fields.encode(crestFactorDB, forKey: .crestFactorDB)
        try fields.encodeIfPresent(spectrum, forKey: .spectrum)
        try fields.encodeIfPresent(stereoSideEnergy, forKey: .stereoSideEnergy)
        try fields.encodeIfPresent(tags, forKey: .tags)
        try fields.encodeIfPresent(fragmentSignature, forKey: .fragmentSignature)
    }
}

package struct Analysis: Codable {
    package init(
        revision: String, size: Int, modified: Date, embedding: [Float], segments: [Segment],
        survey: MusicSurvey? = nil, detailCursor: Double? = nil, duration: Double? = nil,
        probeRevision: String? = nil, supplementalProbeRevision: String? = nil,
        lyricEmbedding: [Float]? = nil, tags: [MusicDescriptor]? = nil,
        fragmentRevision: String? = nil, fragmentAnchors: [FragmentAnchor]? = nil,
        quickScanAttempts: Int? = nil, checkpointStage: String? = nil,
        lowVoiceCoverage: Bool? = nil
    ) {
        self.revision = revision
        self.size = size
        self.modified = modified
        self.embedding = embedding
        self.segments = segments
        self.survey = survey
        self.detailCursor = detailCursor
        self.duration = duration
        self.probeRevision = probeRevision
        self.supplementalProbeRevision = supplementalProbeRevision
        self.lyricEmbedding = lyricEmbedding
        self.tags = tags
        self.fragmentRevision = fragmentRevision
        self.fragmentAnchors = fragmentAnchors
        self.quickScanAttempts = quickScanAttempts
        self.checkpointStage = checkpointStage
        self.lowVoiceCoverage = lowVoiceCoverage
    }

    package static let revision = "mert-12af15fe-l6l12-int8-v1"
    package let revision: String
    package let size: Int
    package let modified: Date
    package let embedding: [Float]
    package let segments: [Segment]
    package var survey: MusicSurvey?
    package var detailCursor: Double?
    package var duration: Double?
    package var probeRevision: String?
    package var supplementalProbeRevision: String?
    package var lyricEmbedding: [Float]?
    package var tags: [MusicDescriptor]?
    package var fragmentRevision: String?
    package var fragmentAnchors: [FragmentAnchor]?
    package var quickScanAttempts: Int?
    package var checkpointStage: String?
    package var lowVoiceCoverage: Bool?

    package var suggestsWordlessAudio: Bool {
        if let lowVoiceCoverage { return lowVoiceCoverage }
        guard let duration, duration > 0, let timeline = survey?.soundSources,
              let manifest = MusicSourceModel.manifest, timeline.revision == manifest.revision,
              timeline.cursor >= duration - 0.01,
              let index = manifest.labels.firstIndex(where: { $0.name == "voice" }) else { return false }
        let label = manifest.labels[index]
        guard label.reliability >= 0.8 else { return false }
        var covered = 0.0
        for frame in timeline.frames where frame.activations.indices.contains(index) {
            if frame.activations[index] >= label.threshold { return false }
            covered += max(0, frame.end - frame.start)
        }
        return covered >= duration * 0.95
    }

    package var acousticDescriptors: [MusicDescriptor] { survey?.descriptors ?? [] }
    package var descriptorCount: Int { acousticDescriptors.count + (tags?.count ?? 0) }

    package var neuralCoverage: Double? {
        guard let duration, duration > 0 else { return nil }
        var coverage = ListeningCoverage()
        for s in segments.sorted(by: { $0.start < $1.start }) { coverage.record(from: s.start, to: s.end) }
        // ListeningCoverage limits event storage. Deep analyses can exceed it,
        // but overlapping windows form one contiguous interval.
        return min(1, coverage.uniqueSeconds / duration)
    }

    /// The encoder revision owns only MERT-derived results. Keep non-neural
    /// measurements and independent model cursors when replacing the encoder.
    package var forCurrentEncoder: Analysis {
        guard revision != Self.revision else { return self }
        var preserved = survey
        preserved?.sections = []
        preserved?.rhythmRevision = nil
        return Analysis(revision: Self.revision, size: size, modified: modified, embedding: [],
            segments: [], survey: preserved, detailCursor: 0, duration: duration, lyricEmbedding: lyricEmbedding,
            checkpointStage: "Encoder changed; independent checkpoints retained")
    }

    package var globalOnly: Analysis {
        var compactSurvey = survey
        compactSurvey?.slices = []
        compactSurvey?.sections = []
        compactSurvey?.beatTimes = []
        compactSurvey?.chords = []
        compactSurvey?.loudness = nil
        compactSurvey?.truePeak = nil
        compactSurvey?.transcription?.notes = []
        compactSurvey?.soundSources?.frames = []
        compactSurvey?.vocal?.windows = []
        return Analysis(revision: revision, size: size, modified: modified, embedding: embedding,
            segments: [], survey: compactSurvey, detailCursor: detailCursor, duration: duration, probeRevision: probeRevision,
            supplementalProbeRevision: supplementalProbeRevision, lyricEmbedding: lyricEmbedding, tags: tags,
            fragmentRevision: fragmentRevision, fragmentAnchors: fragmentAnchors, quickScanAttempts: quickScanAttempts,
            checkpointStage: checkpointStage, lowVoiceCoverage: suggestsWordlessAudio)
    }
}

package enum IntelligenceAudio {
    package static let sampleCount = 72_000
    package static let sampleRate = 24_000.0

    package static func normalizedWaveform(_ samples: [Float]) -> [Float] {
        guard !samples.isEmpty else { return [] }
        let mean = samples.reduce(0.0) { $0 + Double($1) } / Double(samples.count)
        let variance = samples.reduce(0.0) { sum, value in
            let centered = Double(value) - mean
            return sum + centered * centered
        } / Double(samples.count)
        let scale = 1 / sqrt(variance + 1e-7)
        return samples.map { Float((Double($0) - mean) * scale) }
    }

    package static func windows(duration: Double) -> [Double] {
        guard duration.isFinite, duration > 0 else { return [] }
        let count = Int(min(8, max(1, floor(duration / 3))))
        guard count > 1 else { return [0] }
        return (0..<count).map { Double($0) * (duration - 3) / Double(count - 1) }
    }
}

package struct IntelligenceSpectrum: Codable {
    package let bandEnergyFractions: [Float]
    package let centroidHz: Float
    package let rolloff85Hz: Float
    package let flatness: Float
    package let flux: Float

    /// A Hann-windowed Welch spectrum with bounded, evenly spaced frames.
    /// Bands are [0, 60, 120, 250, 500, 1000, 2000, 4000, 8000, 12000] Hz.
    package static func measure(_ samples: [Float]) -> IntelligenceSpectrum? {
        let size = 1024
        guard samples.count >= size else { return nil }
        let frameCount = min(24, samples.count / size)
        guard frameCount > 1 else { return nil }
        let bins = size / 2 + 1
        let window = (0..<size).map { 0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(size - 1)) }
        var average = Array(repeating: 0.0, count: bins)
        var previous = average
        var flux = 0.0
        var valid = 0
        for frame in 0..<frameCount {
            let start = frame * (samples.count - size) / (frameCount - 1)
            var real = (0..<size).map { Double(samples[start + $0]) * window[$0] }
            var imaginary = Array(repeating: 0.0, count: size)
            transform(real: &real, imaginary: &imaginary)
            let power = (0..<bins).map { real[$0] * real[$0] + imaginary[$0] * imaginary[$0] }
            let total = power.reduce(0, +)
            guard total > 1e-10 else { continue }
            for bin in 0..<bins {
                let fraction = power[bin] / total
                average[bin] += power[bin]
                if valid > 0 { flux += max(0, fraction - previous[bin]) }
                previous[bin] = fraction
            }
            valid += 1
        }
        let sum = average.reduce(0, +)
        guard sum > 0, valid > 0 else { return nil }
        let limits: [Double] = [60, 120, 250, 500, 1000, 2000, 4000, 8000]
        var bands = Array(repeating: Float(0), count: limits.count + 1)
        var centroid = 0.0
        var cumulative = 0.0
        var rolloff = 0.0
        var logAverage = 0.0
        let resolution = IntelligenceAudio.sampleRate / Double(size)
        for bin in 0..<bins {
            let frequency = resolution * Double(bin)
            let fraction = average[bin] / sum
            let band = limits.firstIndex { frequency < $0 } ?? limits.count
            bands[band] += Float(fraction)
            centroid += frequency * fraction
            if cumulative < 0.85 { rolloff = frequency }
            cumulative += fraction
            logAverage += log(max(1e-14, fraction))
        }
        return IntelligenceSpectrum(bandEnergyFractions: bands, centroidHz: Float(centroid),
            rolloff85Hz: Float(rolloff), flatness: Float(exp(logAverage / Double(bins)) * Double(bins)),
            flux: Float(flux / Double(max(1, valid - 1))))
    }

    package static func transform(real: inout [Double], imaginary: inout [Double]) {
        let size = real.count
        var reverse = 0
        for index in 1..<size {
            var bit = size >> 1
            while reverse & bit != 0 { reverse ^= bit; bit >>= 1 }
            reverse ^= bit
            if index < reverse { real.swapAt(index, reverse) }
        }
        var width = 2
        while width <= size {
            let angle = -2 * Double.pi / Double(width)
            let cosStep = cos(angle)
            let sinStep = sin(angle)
            for start in stride(from: 0, to: size, by: width) {
                var x = 1.0
                var y = 0.0
                for left in start..<(start + width / 2) {
                    let right = left + width / 2
                    let r = x * real[right] - y * imaginary[right]
                    let i = x * imaginary[right] + y * real[right]
                    real[right] = real[left] - r
                    imaginary[right] = imaginary[left] - i
                    real[left] += r
                    imaginary[left] += i
                    (x, y) = (x * cosStep - y * sinStep, y * cosStep + x * sinStep)
                }
            }
            width *= 2
        }
    }
}
