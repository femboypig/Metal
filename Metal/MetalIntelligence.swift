#if canImport(Core)
import Core
#endif
import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

struct IntelligenceSegment: Codable {
    let start: Double
    let end: Double
    let embedding: [Float]
    let rmsDBFS: Float
    let peakDBFS: Float
    let zeroCrossingRate: Float
    let crestFactorDB: Float
    var spectrum: IntelligenceSpectrum?
    var stereoSideEnergy: Float?
    var tags: [MusicDescriptor]?
    var fragmentSignature: Data?
}

extension IntelligenceSegment {
    private enum CodingKeys: String, CodingKey {
        case start, end, embedding, packedEmbedding, rmsDBFS, peakDBFS, zeroCrossingRate, crestFactorDB
        case spectrum, stereoSideEnergy, tags, fragmentSignature
    }

    init(from decoder: Decoder) throws {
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

    func encode(to encoder: Encoder) throws {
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

struct IntelligenceAnalysis: Codable {
    static let revision = "mert-12af15fe-l6l12-int8-v1"
    let revision: String
    let size: Int
    let modified: Date
    let embedding: [Float]
    let segments: [IntelligenceSegment]
    var survey: MusicSurvey?
    var detailCursor: Double?
    var duration: Double?
    var probeRevision: String?
    var supplementalProbeRevision: String?
    var lyricEmbedding: [Float]?
    var tags: [MusicDescriptor]?
    var fragmentRevision: String?
    var fragmentAnchors: [FragmentAnchor]?
    var quickScanAttempts: Int?
    var checkpointStage: String?
    var lowVoiceCoverage: Bool?

    var suggestsWordlessAudio: Bool {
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

    var acousticDescriptors: [MusicDescriptor] { survey?.descriptors ?? [] }
    var descriptorCount: Int { acousticDescriptors.count + (tags?.count ?? 0) }

    var neuralCoverage: Double? {
        guard let duration, duration > 0 else { return nil }
        var coverage = ListeningCoverage()
        for s in segments.sorted(by: { $0.start < $1.start }) { coverage.record(from: s.start, to: s.end) }
        // ListeningCoverage limits event storage. Deep analyses can exceed it,
        // but overlapping windows form one contiguous interval.
        return min(1, coverage.uniqueSeconds / duration)
    }

    /// The encoder revision owns only MERT-derived results. Keep non-neural
    /// measurements and independent model cursors when replacing the encoder.
    var forCurrentEncoder: IntelligenceAnalysis {
        guard revision != Self.revision else { return self }
        var preserved = survey
        preserved?.sections = []
        preserved?.rhythmRevision = nil
        return IntelligenceAnalysis(revision: Self.revision, size: size, modified: modified, embedding: [],
            segments: [], survey: preserved, detailCursor: 0, duration: duration, lyricEmbedding: lyricEmbedding,
            checkpointStage: "Encoder changed; independent checkpoints retained")
    }

    var globalOnly: IntelligenceAnalysis {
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
        return IntelligenceAnalysis(revision: revision, size: size, modified: modified, embedding: embedding,
            segments: [], survey: compactSurvey, detailCursor: detailCursor, duration: duration, probeRevision: probeRevision,
            supplementalProbeRevision: supplementalProbeRevision, lyricEmbedding: lyricEmbedding, tags: tags,
            fragmentRevision: fragmentRevision, fragmentAnchors: fragmentAnchors, quickScanAttempts: quickScanAttempts,
            checkpointStage: checkpointStage, lowVoiceCoverage: suggestsWordlessAudio)
    }
}

enum IntelligenceAudio {
    static let sampleCount = 72_000
    static let sampleRate = 24_000.0

    static func normalizedWaveform(_ samples: [Float]) -> [Float] {
        guard !samples.isEmpty else { return [] }
        let mean = samples.reduce(0.0) { $0 + Double($1) } / Double(samples.count)
        let variance = samples.reduce(0.0) { sum, value in
            let centered = Double(value) - mean
            return sum + centered * centered
        } / Double(samples.count)
        let scale = 1 / sqrt(variance + 1e-7)
        return samples.map { Float((Double($0) - mean) * scale) }
    }

    static func windows(duration: Double) -> [Double] {
        guard duration.isFinite, duration > 0 else { return [] }
        let count = Int(min(8, max(1, floor(duration / 3))))
        guard count > 1 else { return [0] }
        return (0..<count).map { Double($0) * (duration - 3) / Double(count - 1) }
    }
}

struct IntelligenceSpectrum: Codable {
    let bandEnergyFractions: [Float]
    let centroidHz: Float
    let rolloff85Hz: Float
    let flatness: Float
    let flux: Float

    /// A Hann-windowed Welch spectrum with bounded, evenly spaced frames.
    /// Bands are [0, 60, 120, 250, 500, 1000, 2000, 4000, 8000, 12000] Hz.
    static func measure(_ samples: [Float]) -> IntelligenceSpectrum? {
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

    static func transform(real: inout [Double], imaginary: inout [Double]) {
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

/// A bounded mixture of taste clusters with separate recent, contextual and
/// negative evidence. The encoder stays frozen. Clusters are fitted from
/// observed interactions each time a station batch is generated.
enum MetalIntelligence {
    struct Evidence {
        var preference = 0.0
        var recent = 0.0
        var context = 0.0
        var avoidance = 0.0
        var fragment = 0.0
        var session = 0.0
        var features: [String: Double] = [:]
        var semantic = 0.0
        var completion = 0.5
        var skip = 0.5
    }

    struct Cluster {
        var center: [Float]
        var weight: Float
    }

    struct BehaviorHead {
        private var weights: [Float] = []
        private var bias: Float = 0
        private var temporal = SIMD4<Float>.zero
        private var positive = 0
        private var negative = 0
        var trainingCounts: [String: Int] { ["positive": positive, "negative": negative] }

        private static func context(hour: Int, weekday: Int) -> SIMD4<Float> {
            let daily = 2 * Float.pi * Float(hour) / 24
            let weekly = 2 * Float.pi * Float(weekday - 1) / 7
            return SIMD4(sin(daily), cos(daily), sin(weekly), cos(weekly))
        }

        private func probability(vector: [Float], context: SIMD4<Float>) -> Float {
            let time = temporal * context
            let logit = MetalIntelligence.dot(weights, vector) + bias + time.x + time.y + time.z + time.w
            return 1 / (1 + exp(-min(12, max(-12, logit))))
        }

        mutating func observe(_ vector: [Float], hour: Int, weekday: Int, target: Bool, weight: Double) {
            guard !vector.isEmpty else { return }
            if weights.isEmpty { weights = Array(repeating: 0, count: vector.count) }
            guard weights.count == vector.count else { return }
            let context = Self.context(hour: hour, weekday: weekday)
            let error = (target ? Float(1) : 0) - probability(vector: vector, context: context)
            let step = 0.08 * Float(weight) * error
            for index in weights.indices {
                weights[index] = weights[index] * 0.999 + step * vector[index]
            }
            temporal = temporal * 0.999 + context * (step * 0.45)
            bias += step * 0.35
            if target { positive += 1 } else { negative += 1 }
        }

        func estimate(_ vector: [Float], hour: Int, weekday: Int) -> Double? {
            guard positive >= 4, negative >= 4, positive + negative >= 16,
                  !vector.isEmpty, vector.count == weights.count else { return nil }
            return Double(probability(vector: vector, context: Self.context(hour: hour, weekday: weekday)))
        }
    }

    struct Profile {
        var longTerm: [Cluster] = []
        var recent: [Cluster] = []
        var context: [Cluster] = []
        var negative: [Cluster] = []
        var fragments: [Cluster] = []
        var fragmentQueries: [(signature: Data, weight: Float)] = []
        var semantic: [Cluster] = []
        var semanticNegative: [Cluster] = []
        var session: [Cluster] = []
        var musicTaste = MusicTaste()
        var sessionEvents = 0
        var transitions: [String: Double] = [:]
        var completion: [String: Double] = [:]
        var skip: [String: Double] = [:]
        var noveltyAcceptance = 0.5
        var completionHead = BehaviorHead()
        var skipHead = BehaviorHead()
        var hour = 0
        var weekday = 1
    }

    static func unit(_ vector: [Float]) -> [Float] {
        let norm = sqrt(dot(vector, vector))
        return norm.isFinite && norm > 1e-7 ? vector.map { $0 / norm } : []
    }

    static func dot(_ a: [Float], _ b: [Float]) -> Float {
        guard !a.isEmpty, a.count == b.count else { return 0 }
        #if canImport(Accelerate)
        var value: Float = 0
        vDSP_dotpr(a, 1, b, 1, &value, vDSP_Length(a.count))
        return value
        #else
        return zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
        #endif
    }

    private static func learn(_ vector: [Float], weight: Double, clusters: inout [Cluster]) {
        guard !vector.isEmpty, weight > 0.025 else { return }
        let weight = Float(weight)
        let affinities = clusters.map { dot($0.center, vector) }
        let evidence = clusters.reduce(Float(0)) { $0 + $1.weight }
        let capacity = min(12, max(3, 2 + Int(sqrt(evidence))))
        if let index = affinities.indices.max(by: { affinities[$0] < affinities[$1] }),
           affinities[index] >= 0.76 || clusters.count >= capacity {
            let cluster = clusters[index]
            let share = weight / (cluster.weight + weight)
            clusters[index] = Cluster(center: unit(zip(cluster.center, vector).map {
                $0.0 * (1 - share) + $0.1 * share
            }), weight: min(12, cluster.weight + weight))
        } else {
            clusters.append(Cluster(center: vector, weight: weight))
        }
    }

    static func reward(_ event: ListeningSessionEvent) -> Double {
        if event.reason == .failure || event.reason == .sleepTimer || event.reason == .interruption { return 0 }
        if event.isRejection { return event.reward }
        let manual = event.manuallySelected == true && event.engagement >= 0.35 ? 0.18 : 0
        return event.reward * 0.75 + manual + (event.favorited == true ? 0.65 : 0)
    }

    static func fit(events: [ListeningSessionEvent], analyses: [String: IntelligenceAnalysis],
        favorites: Set<String>, previous: String?, now: Double, hour: Int, weekday: Int,
        favoriteChanges: [ListeningFavoriteChange] = []) -> Profile {
        var profile = Profile()
        profile.hour = hour
        profile.weekday = weekday
        var completion: [String: (Double, Double)] = [:]
        var skips: [String: (Double, Double)] = [:]
        var seen = Set<String>()
        var novelty = (total: 0.0, success: 0.0)
        var prior: ListeningSessionEvent?
        var sessionStart = now
        var nextStart = now
        for event in events.reversed() where event.timestamp <= now {
            guard nextStart - event.timestamp <= 25 * 60, event.reason != .interruption else { break }
            let start = event.startedAt ?? event.timestamp
            sessionStart = start
            nextStart = start
            profile.sessionEvents += 1
        }
        for event in events.suffix(1000) where event.timestamp <= now {
            defer { prior = event; seen.insert(event.filename) }
            let age = max(0, now - event.timestamp) / 86_400
            let long = exp(-age / 75)
            let measurable = event.reason != .interruption && event.reason != .sleepTimer && event.reason != .failure
            let repeatPlay = measurable && prior?.filename == event.filename
                && event.manuallySelected == true && event.engagement >= 0.5
            let signal = reward(event) + (repeatPlay ? 0.16 : 0)
            if measurable && (signal != 0 || event.engagement >= 0.35) {
                let id = event.filename
                let complete = completion[id] ?? (0, 0)
                completion[id] = (complete.0 + long * event.engagement, complete.1 + long)
                let skip = skips[id] ?? (0, 0)
                skips[id] = (skip.0 + (event.isRejection ? long : 0), skip.1 + long)
                if event.source == .pulseVibe, !seen.contains(id) {
                    novelty.total += long
                    if signal > 0 { novelty.success += long }
                }
            }
            if let prior, prior.filename == previous, signal > 0,
               (event.startedAt ?? event.timestamp) >= prior.timestamp - 5,
               (event.startedAt ?? event.timestamp) - prior.timestamp < 900 {
                profile.transitions[event.filename, default: 0] += signal * long
            }
            guard let analysis = analyses[event.filename] else { continue }
            let vector = analysis.embedding
            let inSession = event.timestamp >= sessionStart
            if let text = analysis.lyricEmbedding {
                if signal > 0 { learn(text, weight: signal * long, clusters: &profile.semantic) }
                else if signal < 0 { learn(text, weight: -signal * long, clusters: &profile.semanticNegative) }
            }
            profile.musicTaste.observe(analysis.acousticDescriptors + (analysis.tags ?? []),
                reward: signal * long, currentSession: inSession)
            if signal > 0 && inSession {
                learn(vector, weight: signal * exp(-max(0, now - event.timestamp) / 2700), clusters: &profile.session)
            }
            if measurable && (event.isRejection || event.engagement >= 0.35) {
                profile.completionHead.observe(vector, hour: event.hour, weekday: event.weekday,
                    target: event.engagement >= 0.8, weight: long)
                profile.skipHead.observe(vector, hour: event.hour, weekday: event.weekday,
                    target: event.isRejection, weight: long)
            }
            if signal < 0 {
                learn(vector, weight: -signal * exp(-age / 22), clusters: &profile.negative)
            } else if signal > 0 {
                let hourDifference = abs(hour - event.hour)
                let proximity = max(0, 1 - Double(min(hourDifference, 24 - hourDifference)) / 6)
                let dayWeight = weekday == event.weekday ? 1.0 : 0.55
                learn(vector, weight: signal * long, clusters: &profile.longTerm)
                learn(vector, weight: signal * exp(-age / 4), clusters: &profile.recent)
                learn(vector, weight: signal * long * proximity * dayWeight, clusters: &profile.context)
            }
            for replay in event.replayedRanges ?? [] where measurable && signal >= 0 && replay.end - replay.start >= 1 {
                for segment in analysis.segments {
                    let overlap = min(segment.end, replay.end) - max(segment.start, replay.start)
                    if overlap >= 1 {
                        learn(segment.embedding, weight: min(1, overlap / 3) * long, clusters: &profile.fragments)
                    }
                }
            }
        }
        var lastFavoriteChange: [String: ListeningFavoriteChange] = [:]
        for change in favoriteChanges where change.timestamp <= now {
            lastFavoriteChange[change.filename] = change
        }
        for change in lastFavoriteChange.values.sorted(by: { $0.filename < $1.filename })
            where !change.added && !favorites.contains(change.filename) {
            if let analysis = analyses[change.filename] {
                let age = max(0, now - change.timestamp) / 86_400
                learn(analysis.embedding, weight: 0.22 * exp(-age / 12), clusters: &profile.negative)
            }
        }
        for id in favorites.sorted() {
            if let analysis = analyses[id] {
                learn(analysis.embedding, weight: 1.3, clusters: &profile.longTerm)
                profile.musicTaste.observe(analysis.acousticDescriptors + (analysis.tags ?? []),
                    reward: 0.8, currentSession: false)
            }
        }
        if !profile.fragments.isEmpty, let projection = FragmentRetrieval.matrix {
            profile.fragmentQueries = profile.fragments.compactMap { cluster in
                FragmentRetrieval.signature(cluster.center, matrix: projection).map { ($0, cluster.weight) }
            }
        }
        profile.completion = completion.mapValues { ($0.0 + 1) / ($0.1 + 2) }
        profile.skip = skips.mapValues { ($0.0 + 0.5) / ($0.1 + 2) }
        profile.noveltyAcceptance = (novelty.success + 2) / (novelty.total + 4)
        return profile
    }

    static func evidence(for analysis: IntelligenceAnalysis?, id: String, profile: Profile, includeDescriptors: Bool = true) -> Evidence {
        func affinity(_ vector: [Float], _ clusters: [Cluster]) -> Double {
            clusters.map { cluster in
                Double(max(0, (dot(vector, cluster.center) - 0.45) / 0.55))
                    * Double(min(1, cluster.weight / 1.1))
            }.max() ?? 0
        }
        var evidence = Evidence()
        evidence.completion = profile.completion[id] ?? 0.5
        evidence.skip = profile.skip[id] ?? 0.25
        if let analysis {
            if let predicted = profile.completionHead.estimate(analysis.embedding, hour: profile.hour, weekday: profile.weekday) {
                evidence.completion = profile.completion[id].map { $0 * 0.60 + predicted * 0.40 } ?? predicted
            }
            if let predicted = profile.skipHead.estimate(analysis.embedding, hour: profile.hour, weekday: profile.weekday) {
                evidence.skip = profile.skip[id].map { $0 * 0.60 + predicted * 0.40 } ?? predicted
            }
            evidence.preference = affinity(analysis.embedding, profile.longTerm)
            evidence.session = affinity(analysis.embedding, profile.session)
            if includeDescriptors, let text = analysis.lyricEmbedding {
                evidence.semantic = affinity(text, profile.semantic) - 0.75 * affinity(text, profile.semanticNegative)
            }
            if includeDescriptors {
                evidence.features = profile.musicTaste.contributions(analysis.acousticDescriptors + (analysis.tags ?? []))
            }
            evidence.recent = affinity(analysis.embedding, profile.recent)
            evidence.context = affinity(analysis.embedding, profile.context)
            evidence.avoidance = affinity(analysis.embedding, profile.negative)
            if !profile.fragments.isEmpty {
                if !analysis.segments.isEmpty {
                    evidence.fragment = analysis.segments.map { affinity($0.embedding, profile.fragments) }.max() ?? 0
                } else if let anchors = analysis.fragmentAnchors, !anchors.isEmpty, !profile.fragmentQueries.isEmpty {
                    evidence.fragment = anchors.map { anchor in
                        profile.fragmentQueries.map { query in
                            let similarity = FragmentRetrieval.cosine(anchor.signature, query.signature)
                            return max(0, (similarity - 0.45) / 0.55) * Double(min(1, query.weight / 1.1))
                        }.max() ?? 0
                    }.max() ?? 0
                } else {
                    evidence.fragment = affinity(analysis.embedding, profile.fragments) * 0.6
                }
            }
        }
        return evidence
    }

    static func rankingAdjustment(_ evidence: Evidence, candidate: DailyMixCandidate, vibe: PulseVibe,
        profile: Profile, now: Double) -> Double {
        rankingComponents(evidence, candidate: candidate, vibe: vibe, profile: profile, now: now,
            includeDescriptors: true).sorted { $0.key < $1.key }.reduce(0) { $0 + $1.value }
    }

    static func rankingComponents(_ evidence: Evidence, candidate: DailyMixCandidate, vibe: PulseVibe,
        profile: Profile, now: Double, includeDescriptors: Bool) -> [String: Double] {
        var parts = [
            "MERT long-term": evidence.preference * 0.31,
            "Loved fragments": evidence.fragment * 0.22,
            "MERT avoidance": -evidence.avoidance * 0.42,
            "Completion estimate": (evidence.completion - 0.5) * 0.28,
            "Skip estimate": -evidence.skip * 0.18
        ]
        switch vibe {
        case .forYou:
            parts["MERT recent"] = evidence.recent * 0.23
            parts["Time context"] = evidence.context * 0.21
            parts["Session"] = evidence.session * 0.12
            parts["Learned transition"] = min(0.15, profile.transitions[candidate.id, default: 0] * 0.05)
        case .discover:
            let familiarity = candidate.isUnheard ? 0 : min(1, max(0.22, candidate.equivalentPlays / 3))
            parts["Novelty"] = (1 - familiarity) * (0.22 + profile.noveltyAcceptance * 0.30)
            parts["MERT recent"] = evidence.recent * 0.12
            parts["Exploration"] = candidate.isUnheard ? max(0, 0.25 - abs(evidence.preference - 0.5) * 0.4) : 0
        case .favorites:
            parts["Manual favorite"] = candidate.isFavorite ? 0.45 : 0
            parts["Completion preference"] = evidence.completion * 0.22
            parts["MERT recent"] = evidence.recent * 0.10
        case .rediscover:
            let days = candidate.lastPlayedAt.map { max(0, now - $0) / 86_400 } ?? 0
            parts["Rediscovery"] = min(1, days / 35) * max(0, candidate.taste - 0.35) * 0.67
            parts["MERT recent"] = evidence.recent * 0.18
            parts["Prior familiarity"] = candidate.isUnheard ? -0.25 : 0
        }
        if includeDescriptors {
            parts["Lyric semantics"] = evidence.semantic * 0.07
            let weights: [String: Double] = ["mood": 0.05, "genre": 0.05, "instrument": 0.04,
                "acoustic": 0.06, "vocal": 0.035, "rhythm": 0.04, "harmony": 0.03, "structure": 0.02,
                "session_descriptors": vibe == .forYou ? 0.06 : 0.02]
            for (group, weight) in weights {
                if let score = evidence.features[group] { parts["DSP/tag " + group] = score * weight }
            }
        }
        return parts
    }

    /// Chronological holdout. The caller supplies the catalog that existed at
    /// the split. Recent exclusions and available embeddings match live ranking.
    static func evaluate(candidates: [DailyMixCandidate], analyses: [String: IntelligenceAnalysis],
        events: [ListeningSessionEvent], splitAt: Double, vibe: PulseVibe, k: Int)
        -> (recall: Double, ndcg: Double)? {
        let training = events.filter { $0.timestamp < splitAt }
        let known = Set(candidates.map(\.id))
        let holdout = events.filter { $0.timestamp >= splitAt && known.contains($0.filename) }
        let relevant = Set(holdout.filter { reward($0) >= 0.5 }.map(\.filename))
        guard let first = holdout.first, !relevant.isEmpty, k > 0 else { return nil }
        let previous = training.last?.filename
        let profile = fit(events: training, analyses: analyses, favorites: [], previous: previous,
            now: splitAt, hour: first.hour, weekday: first.weekday)
        let scores = Dictionary(candidates.map { candidate in
            let evidence = evidence(for: analyses[candidate.id], id: candidate.id, profile: profile)
            return (candidate.id, rankingAdjustment(evidence, candidate: candidate, vibe: vibe,
                profile: profile, now: splitAt))
        }, uniquingKeysWith: { left, _ in left })
        let ranked = PulseFlowEngine.nextTracks(from: candidates, vibe: vibe, previousTrackID: previous,
            recentTrackIDs: Array(training.suffix(8).map(\.filename)), reservedTrackIDs: Set(previous.map { [$0] } ?? []),
            seed: 0, limit: k, personalization: scores, embeddings: analyses.mapValues(\.embedding))
        return metrics(ranked: ranked, relevant: relevant, k: k)
    }

    static func metrics(ranked: [String], relevant: Set<String>, k: Int) -> (recall: Double, ndcg: Double) {
        guard !relevant.isEmpty, k > 0 else { return (0, 0) }
        var seen = Set<String>()
        let hits = ranked.prefix(k).enumerated().filter {
            relevant.contains($0.element) && seen.insert($0.element).inserted
        }
        let gain = hits.reduce(0.0) { $0 + 1 / log2(Double($1.offset + 2)) }
        let ideal = (0..<min(k, relevant.count)).reduce(0.0) { $0 + 1 / log2(Double($1 + 2)) }
        return (Double(hits.count) / Double(relevant.count), gain / ideal)
    }
}
