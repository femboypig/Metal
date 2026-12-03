import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

struct MusicDescriptor: Codable {
    let id: String
    let value: Float
    let source: String
    var confidence: Float?
}

enum IntelligenceTasteLines {
    private struct Tag {
        let id: String
        let name: String
    }

    private static let moods = [
        Tag(id: PulseMood.calm.descriptorID, name: "calm"),
        Tag(id: PulseMood.energetic.descriptorID, name: "energetic"),
        Tag(id: PulseMood.cheerful.descriptorID, name: "cheerful"),
        Tag(id: PulseMood.sad.descriptorID, name: "sad"),
        Tag(id: "mood/theme---dark", name: "dark"),
        Tag(id: "mood/theme---melancholic", name: "melancholic"),
        Tag(id: "mood/theme---nostalgic", name: "nostalgic"),
        Tag(id: "mood/theme---tense", name: "tense"),
        Tag(id: "mood/theme---romantic", name: "romantic")
    ]
    private static let genres = [
        Tag(id: "genre---indie", name: "indie"),
        Tag(id: "genre---atmospheric", name: "atmospheric"),
        Tag(id: "genre---electronic", name: "electronic"),
        Tag(id: "genre---ambient", name: "ambient"),
        Tag(id: "genre---hiphop", name: "hip-hop"),
        Tag(id: "genre---house", name: "house"),
        Tag(id: "genre---techno", name: "techno"),
        Tag(id: "genre---metal", name: "metal"),
        Tag(id: "genre---punk", name: "punk"),
        Tag(id: "genre---experimental", name: "experimental"),
        Tag(id: "genre---rock", name: "rock"),
        Tag(id: "genre---pop", name: "pop"),
        Tag(id: "genre---jazz", name: "jazz"),
        Tag(id: "genre---soul", name: "soul"),
        Tag(id: "genre---classical", name: "classical")
    ]

    private struct Evidence {
        var known = Set<String>()
        var matching = Set<String>()

        func share(in tracks: Set<String>, minimum: Int = 6) -> Double? {
            let count = known.intersection(tracks).count
            guard count >= minimum, count * 3 >= tracks.count * 2 else { return nil }
            return Double(matching.intersection(tracks).count) / Double(count)
        }
    }

    static func make(events: [ListeningSessionEvent], analyses: [String: IntelligenceAnalysis],
                     thresholds: [String: Double], now: TimeInterval) -> [String] {
        let recent = events.filter {
            $0.timestamp <= now && $0.timestamp >= now - 30 * 86_400 && $0.engagement >= 0.65
                && MetalIntelligence.reward($0) > 0
        }
        let attended = Dictionary(grouping: recent, by: \.filename)
        let tracks = Set(attended.keys)
        guard tracks.count >= 6 else { return [] }
        let repeats = Set(attended.compactMap { id, plays -> String? in
            guard let first = plays.map(\.timestamp).min(), let last = plays.map(\.timestamp).max(),
                  last - first >= 86_400 else { return nil }
            return id
        })
        let night = Set(recent.filter { (0..<5).contains($0.hour) || (21..<24).contains($0.hour) }.map(\.filename))
        let day = Set(recent.filter { (5..<21).contains($0.hour) }.map(\.filename))
        let tags = moods + genres
        let tagIDs = Set(tags.map(\.id))
        var evidence: [String: Evidence] = [:]
        for id in tracks {
            for descriptor in analyses[id]?.tags ?? [] {
                guard tagIDs.contains(descriptor.id), let threshold = thresholds[descriptor.id], threshold > 0, threshold < 1,
                      descriptor.value.isFinite, (descriptor.confidence ?? 0) > 0 else { continue }
                evidence[descriptor.id, default: Evidence()].known.insert(id)
                if Double(descriptor.value) >= threshold {
                    evidence[descriptor.id, default: Evidence()].matching.insert(id)
                }
            }
        }

        func strongest(_ tags: [Tag], in focus: Set<String>, comparedWith other: Set<String>) -> Tag? {
            var best: (tag: Tag, lift: Double)?
            for tag in tags {
                guard let marks = evidence[tag.id], let focusShare = marks.share(in: focus),
                      let otherShare = marks.share(in: other), focusShare >= 0.60 else { continue }
                let lift = focusShare - otherShare
                if lift >= 0.25, lift > (best?.lift ?? 0) { best = (tag, lift) }
            }
            return best?.tag
        }

        var signature: (mood: Tag, genre: Tag, share: Double)?
        for mood in moods {
            guard let feeling = evidence[mood.id] else { continue }
            for genre in genres {
                guard let sound = evidence[genre.id] else { continue }
                let pair = Evidence(known: feeling.known.intersection(sound.known),
                    matching: feeling.matching.intersection(sound.matching))
                guard pair.matching.count >= 4, let share = pair.share(in: tracks, minimum: 8),
                      share >= 0.35, share > (signature?.share ?? 0) else { continue }
                signature = (mood, genre, share)
            }
        }

        var lines: [String] = []
        var mentioned = Set<String>()
        if let signature {
            let description = "\(signature.mood.name) \(signature.genre.name)"
            lines.append("You often listen to \(description) music.")
            mentioned.formUnion([signature.mood.id, signature.genre.id])
        } else {
            let recurring = tags.compactMap { tag -> (tag: Tag, share: Double)? in
                guard let share = evidence[tag.id]?.share(in: tracks), share >= 0.60 else { return nil }
                return (tag, share)
            }.max { $0.share < $1.share }
            if let recurring {
                lines.append("You often listen to \(recurring.tag.name) music.")
                mentioned.insert(recurring.tag.id)
            }
        }

        let nightOnly = night.subtracting(day)
        let dayOnly = day.subtracting(night)
        if let nocturnal = strongest(moods, in: nightOnly, comparedWith: dayOnly) {
            if let daytime = strongest(moods, in: dayOnly, comparedWith: nightOnly) {
                lines.append("You tend to play \(daytime.name) music during the day and \(nocturnal.name) music at night.")
                mentioned.insert(daytime.id)
            } else {
                lines.append("You listen to \(nocturnal.name) music more often at night.")
            }
            mentioned.insert(nocturnal.id)
        }
        if lines.count < 3, let repeatSound = strongest(tags.filter { !mentioned.contains($0.id) }, in: repeats,
                                       comparedWith: tracks.subtracting(repeats)) {
            lines.append("You’re more likely to replay \(repeatSound.name) music.")
            mentioned.insert(repeatSound.id)
        }

        if lines.count < 3, let calm = evidence[PulseMood.calm.descriptorID],
           let energy = evidence[PulseMood.energetic.descriptorID] {
            let compared = calm.known.intersection(energy.known)
            let calmOnly = calm.matching.subtracting(energy.matching).intersection(compared).count
            let energyOnly = energy.matching.subtracting(calm.matching).intersection(compared).count
            if compared.count >= 8, compared.count * 3 >= tracks.count * 2, calmOnly >= 4, energyOnly >= 4,
               mentioned.isDisjoint(with: [PulseMood.calm.descriptorID, PulseMood.energetic.descriptorID]) {
                lines.append("You regularly listen to both calm and energetic music.")
            }
        }
        return lines
    }
}

struct MusicSection: Codable {
    let start: Double
    let end: Double
    let boundaryStrength: Float?
    let repeatedSection: Int?
    let descriptors: [MusicDescriptor]
    var embedding: [Float]?
    var boundarySource: String?
}

struct MusicSlice: Codable {
    let start: Double
    let end: Double
    let values: [Float]
    let onset: [Float]
}

struct MusicSurvey: Codable {
    var slices: [MusicSlice] = []
    var descriptors: [MusicDescriptor] = []
    var sections: [MusicSection] = []
    var beatTimes: [Double] = []
    var chords: [String?] = []
    var key: String?
    var keyConfidence: Float?
    var loudness: IntegratedLoudness?
    var loudnessComplete: Bool?
    var truePeak: TruePeakMeter?
    var truePeakComplete: Bool?
    var truePeakRateRevision: Int?
    var loudnessLayoutChecked: Bool?
    var loudnessLayoutRevision: Int?
    var dspComplete: Bool?
    var rhythmRevision: Int?
    var transcription: TranscribedMusic?
    var soundSources: MusicSourceTimeline?
    var vocal: VocalAnalysis?
    var coveredUntil: Double { slices.last?.end ?? 0 }
}

/// Features describe the signal. None of these measurements imply a genre,
/// instrument, editing operation, or named musical section.
enum MusicDSP {
    static let bands = [60.0, 120, 250, 500, 1000, 2000, 4000, 8000]
    static let notes = ["C", "C#","D","D#","E","F","F#","G","G#","A","A#","B"]
    static let spectralNames = ["centroid_hz", "bandwidth_hz", "rolloff_85_hz", "rolloff_95_hz",
        "flatness", "spectral_flux", "spectral_entropy"]
    static let frameNames = spectralNames
        + (0...8).map { "band_\($0)_energy_fraction" }
        + (0..<6).map { "contrast_band_\($0)_db" }
        + (1...13).map { "mfcc_\($0)" }
        + notes.map { "chroma_\($0)" }
    static let signalNames = ["rms_dbfs", "peak_dbfs", "crest_db", "clip_candidate_fraction",
        "zero_crossing_fraction", "stereo_side_energy", "onset_strength", "rms_range_p90_p10_db"]
    static let rhythmRevision = 4
    static let syncopationID = "binary_grid_syncopation"
    static let upbeatRatioID = "beat_upbeat_ratio"
    static let phaseNames = ["beat_aligned_onset_fraction", "half_beat_onset_fraction",
        "triplet_onset_fraction", "rhythmic_phase_entropy"]
    static let rhythmNames = ["tempo_bpm", "pulse_periodicity", "onsets_per_second", "tempo_stability", "local_tempo_range_bpm"]
        + phaseNames + [syncopationID, upbeatRatioID]
    static let descriptorIDs = signalNames + frameNames
        + (spectralNames + (1...13).map { "mfcc_\($0)" }).map { "\($0)_temporal_sd" }
        + rhythmNames + ["chroma_entropy", "chroma_change", "section_boundaries_per_minute",
                         IntegratedLoudness.descriptorID, TruePeakMeter.descriptorID]

    private static let fftSize = 4096
    private static let taper = (0..<fftSize).map { 0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(fftSize - 1)) }
    private static let resolution = 24_000.0 / Double(fftSize)
    private static let melCenters = (0...27).map { index in
        let low = 2595 * log10(1 + 40.0 / 700)
        let high = 2595 * log10(1 + 12_000.0 / 700)
        return 700 * (pow(10, (low + (high - low) * Double(index) / 27) / 2595) - 1)
    }

    static func slice(samples: [Float], start: Double, stereo: Float?) -> MusicSlice? {
        guard !samples.isEmpty else { return nil }
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        let meanSquare = samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count)
        let rms = 10 * log10(max(1e-12, meanSquare))
        let peakDB = 20 * log10(max(1e-6, peak))
        let clip = samples.reduce(0) { $0 + (abs($1) >= 0.999 ? 1 : 0) }
        let crossings = zip(samples, samples.dropFirst()).reduce(0) { $0 + (($1.0 < 0) != ($1.1 < 0) ? 1 : 0) }
        var envelope: [Float] = []
        for start in stride(from: 0, to: samples.count, by: 480) {
            let slice = samples[start..<min(samples.count, start + 480)]
            let power = slice.reduce(Float(0)) { $0 + $1 * $1 } / Float(slice.count)
            envelope.append(log1p(sqrt(power) * 40))
        }
        let onset = zip(envelope, envelope.dropFirst()).map { max(0, $1 - $0) }
        let sorted = envelope.sorted()
        let dynamics = sorted.count > 1 ? 20 * log10(max(0.001, expm1(sorted[sorted.count * 9 / 10]))
            / max(0.001, expm1(sorted[sorted.count / 10]))) : 0
        var features = Array(repeating: Float(0), count: frameNames.count)
        var previous: [Double] = []
        var count: Float = 0
        // Eight windows per second cover the whole track. Envelope uses 50 Hz.
        for offset in stride(from: 0, to: samples.count, by: 3000) {
            var real = Array(repeating: 0.0, count: fftSize)
            var imaginary = real
            let available = min(fftSize, samples.count - offset)
            guard available >= 1024 else { break }
            for i in 0..<available { real[i] = Double(samples[offset + i]) * taper[i] }
            IntelligenceSpectrum.transform(real: &real, imaginary: &imaginary)
            let power = (0...fftSize / 2).map { real[$0] * real[$0] + imaginary[$0] * imaginary[$0] }
            let sum = power.reduce(0, +)
            guard sum > 1e-8 else { continue }
            let normalized = power.map { $0 / sum }
            let frame = spectral(normalized, previous: previous)
            for i in features.indices { features[i] += frame[i] }
            previous = normalized
            count += 1
        }
        if count > 0 { features = features.map { $0 / count } }
        else { features = Array(repeating: .nan, count: features.count) }
        let signal: [Float] = [rms, peakDB, peakDB - rms, Float(clip) / Float(samples.count),
            Float(crossings) / Float(max(1, samples.count - 1)), stereo ?? .nan,
            onset.reduce(0, +) / Float(max(1, onset.count)), dynamics]
        // Binary property lists support NaN. Reports omit missing observations.
        return MusicSlice(start: start, end: start + Double(samples.count) / 24_000,
            values: signal + features, onset: onset + [0])
    }

    private static func spectral(_ power: [Double], previous: [Double]) -> [Float] {
        var bandEnergy = Array(repeating: 0.0, count: 9)
        var chroma = Array(repeating: 0.0, count: 12)
        var mel = Array(repeating: 0.0, count: 26)
        var contrast = Array(repeating: [Double](), count: 6)
        var first = 0.0, second = 0.0, integral = 0.0, lowRolloff = 0.0, highRolloff = 0.0
        var logarithm = 0.0, entropy = 0.0, flux = 0.0
        let tonalFloor = max(0.00004, (power.max() ?? 0) * 0.003)
        var band = 0, melBand = 0
        for (i, value) in power.enumerated() {
            let hz = Double(i) * resolution
            first += hz * value
            second += hz * hz * value
            if integral < 0.85 { lowRolloff = hz }
            if integral < 0.95 { highRolloff = hz }
            integral += value
            let logValue = log(max(1e-14, value))
            logarithm += logValue
            entropy -= value * logValue
            if previous.count == power.count { flux += max(0, value - previous[i]) }
            while band < bands.count && hz >= bands[band] { band += 1 }
            bandEnergy[band] += value
            if band >= 2 && band <= 7 { contrast[band - 2].append(value) }
            while melBand + 1 < melCenters.count && hz > melCenters[melBand + 1] { melBand += 1 }
            if melBand + 1 < melCenters.count && hz >= melCenters[melBand] {
                let mix = (hz - melCenters[melBand]) / (melCenters[melBand + 1] - melCenters[melBand])
                if (1...26).contains(melBand) { mel[melBand - 1] += value * (1 - mix) }
                if melBand < 26 { mel[melBand] += value * mix }
            }
            if hz >= 36, hz <= 3000, i > 0, i + 1 < power.count, value >= tonalFloor,
               value > power[i - 1], value >= power[i + 1] {
                let left = log(max(1e-12, power[i - 1]))
                let right = log(max(1e-12, power[i + 1]))
                let divisor = left - 2 * logValue + right
                let delta = abs(divisor) > 1e-8 ? min(0.5, max(-0.5, 0.5 * (left - right) / divisor)) : 0
                let midi = Int((69 + 12 * log2((Double(i) + delta) * resolution / 440)).rounded())
                let emphasis = hz < 200 ? 1.4 : hz > 1100 ? 0.65 : 1
                chroma[(midi % 12 + 12) % 12] += sqrt(value) * emphasis
            }
        }
        let chromaSum = max(1e-9, chroma.reduce(0, +))
        let mfcc = (1...13).map { coefficient in
            mel.enumerated().reduce(0.0) { sum, band in
                sum + log(max(1e-10, band.element)) * cos(.pi * Double(coefficient) * (Double(band.offset) + 0.5) / 26)
            } / sqrt(13)
        }
        let contrastDB = contrast.map { values -> Double in
            guard values.count > 1 else { return 0 }
            let sorted = values.sorted()
            return 10 * log10(max(1e-14, sorted[sorted.count * 9 / 10]) / max(1e-14, sorted[sorted.count / 10]))
        }
        let scalar = [first, sqrt(max(0, second - first * first)), lowRolloff, highRolloff,
            exp(logarithm / Double(power.count)) * Double(power.count), flux, entropy / log(Double(power.count))]
        return (scalar + bandEnergy + contrastDB + mfcc + chroma.map { $0 / chromaSum }).map(Float.init)
    }

    private static let chromaStart = signalNames.count + frameNames.count - 12

    static func descriptors(_ slices: ArraySlice<MusicSlice>, variation: Bool) -> [MusicDescriptor] {
        let names = signalNames + frameNames
        return names.enumerated().flatMap { index, name -> [MusicDescriptor] in
            let values = slices.compactMap { slice in
                slice.values.indices.contains(index) && slice.values[index].isFinite ? slice.values[index] : nil
            }
            guard !values.isEmpty else { return [] }
            let mean = values.reduce(0, +) / Float(values.count)
            let value: Float
            switch name {
            case "peak_dbfs":
                value = values.max() ?? mean
            case "rms_dbfs", "crest_db":
                let seconds = slices.reduce(0.0) { $0 + $1.end - $1.start }
                let power = slices.reduce(0.0) { $0 + pow(10, Double($1.values[0]) / 10) * ($1.end - $1.start) }
                let rms = Float(10 * log10(max(1e-12, power / max(0.001, seconds))))
                value = name == "rms_dbfs" ? rms : (slices.map { $0.values[1] }.max() ?? rms) - rms
            default:
                value = mean
            }
            let source = "DSP"
            var result = [MusicDescriptor(id: name, value: value, source: source)]
            if variation && (spectralNames.contains(name) || name.hasPrefix("mfcc_")) && values.count > 1 {
                let sd = sqrt(values.reduce(Float(0)) { $0 + ($1 - mean) * ($1 - mean) } / Float(values.count))
                result.append(MusicDescriptor(id: name + "_temporal_sd", value: sd, source: source))
            }
            return result
        }
    }

    static func pulse(_ envelope: [Float]) -> (bpm: Float, strength: Float, period: Double)? {
        guard envelope.count >= 250 else { return nil }
        let average = envelope.reduce(0, +) / Float(envelope.count)
        let centered = envelope.map { $0 - average }
        let power = centered.reduce(0) { $0 + $1 * $1 }
        guard power > 1e-5 else { return nil }
        func correlation(at lag: Int) -> Float {
            zip(centered, centered.dropFirst(lag)).reduce(Float(0)) { $0 + $1.0 * $1.1 } / power
        }
        let lags = (15...57).map { ($0, correlation(at: $0)) }
        guard var best = lags.max(by: { $0.1 < $1.1 }), best.1 >= 0.18 else { return nil }
        // An accent alternating between strong/weak often puts the largest
        // autocorrelation peak at two beats. Require an observed subdivision.
        if best.0 >= 34, let faster = lags.filter({ abs(2 * $0.0 - best.0) <= 2 })
            .max(by: { $0.1 < $1.1 }), faster.1 >= max(0.16, best.1 * 0.34) {
            best = faster
        }
        // Infer the fractional period from recurring peaks several beats apart.
        // The long-lag evidence is optional for recordings with unstable tempo.
        var estimates: [(Double, Double)] = [(Double(best.0), 1)]
        for beats in [2, 4, 8] {
            let center = best.0 * beats
            let radius = Int(ceil(0.55 * Double(beats)))
            guard center + radius + 1 < centered.count / 2 else { continue }
            let candidates = ((center - radius)...(center + radius)).map { ($0, correlation(at: $0)) }
            if let peak = candidates.max(by: { $0.1 < $1.1 }),
               peak.1 >= max(0.13, best.1 * 0.72) {
                let left = correlation(at: peak.0 - 1), right = correlation(at: peak.0 + 1)
                let curvature = left - 2 * peak.1 + right
                let fraction: Float = curvature < -0.0001 ? min(0.5, max(-0.5, (left - right) / (2 * curvature))) : 0
                let period = (Double(peak.0) + Double(fraction)) / Double(beats)
                if abs(period - Double(best.0)) <= 0.75 {
                    estimates.append((period, Double(beats) * Double(peak.1)))
                }
            }
        }
        let period = estimates.reduce(0) { $0 + $1.0 * $1.1 } / estimates.reduce(0) { $0 + $1.1 }
        return (Float(3000 / period), best.1, period)
    }

    static func onsetEnvelope(_ slices: [MusicSlice]) -> [Float] {
        // Codec tail padding and partial resampler frames can shorten any
        // window. Restore its position on the track clock before beat analysis.
        guard let end = slices.last?.end, end > 0 else { return [] }
        var result = Array(repeating: Float(0), count: Int(ceil(end * 50)))
        for slice in slices {
            let start = max(0, Int((slice.start * 50).rounded()))
            guard start < result.count else { break }
            for i in 0..<min(result.count - start, slice.onset.count) {
                result[start + i] = slice.onset[i]
            }
        }
        return result
    }

    static func rhythmGrid(_ envelope: [Float], onsets: [Int], period: Double) -> (beats: [Double], features: [Float])? {
        guard period >= 14, period <= 58, !onsets.isEmpty else { return nil }
        let bins = 24
        var phase = Array(repeating: Float(0), count: bins)
        for index in onsets {
            let position = Double(index).truncatingRemainder(dividingBy: period) / period * Double(bins)
            let nearest = Int(position.rounded()) % bins
            let strength = envelope[index]
            phase[nearest] += strength
            phase[(nearest + 1) % bins] += strength * 0.33
            phase[(nearest + bins - 1) % bins] += strength * 0.33
        }
        let center = phase.indices.max(by: { phase[$0] < phase[$1] }) ?? 0
        let origin = Double(center) / Double(bins) * period
        let beats = stride(from: origin, to: Double(envelope.count), by: period).map { $0 / 50 }
        var histogram = Array(repeating: Float(0), count: 12)
        var aligned: Float = 0, half: Float = 0, triplet: Float = 0, total: Float = 0
        for index in onsets {
            let relative = (Double(index) - origin) / period
            let fraction = relative - floor(relative)
            let weight = envelope[index]
            total += weight
            histogram[Int((fraction * 12).rounded()) % 12] += weight
            if min(fraction, 1 - fraction) <= 0.11 { aligned += weight }
            else if abs(fraction - 0.5) <= 0.09 { half += weight }
            else if min(abs(fraction - 1.0 / 3), abs(fraction - 2.0 / 3)) <= 0.055 { triplet += weight }
        }
        guard total > 1e-5 else { return nil }
        let entropy = histogram.lazy.filter { $0 > 0 }.map { $0 / total }.reduce(Float(0)) { $0 - $1 * log($1) }
        return (beats, [aligned / total, half / total, triplet / total, entropy / log(12)])
    }

    /// Onset syncopation on a binary subdivision of the estimated beat.
    /// Following Longuet-Higgins and Lee, a weaker onset contributes only
    /// when the next stronger slot has no onset. No bar-level meter is inferred.
    static func binaryGridSyncopation(beats: [Double], onsets: [Int]) -> Float? {
        guard beats.count >= 8, let origin = beats.first else { return nil }
        let period = beats[1] - origin
        guard period.isFinite, period > 0 else { return nil }
        let weights = [0, -2, -1, -2]
        let end = (beats.count - 1) * 4
        var slots = Array(repeating: false, count: end + 1)
        var inRange = 0, onGrid = 0
        for onset in onsets {
            let time = (Double(onset) / 50 - origin) / period * 4
            guard time >= -0.5, time <= Double(end) + 0.5 else { continue }
            inRange += 1
            let nearest = Int(time.rounded())
            let tolerance = min(0.40, 0.04 / period * 4)
            if slots.indices.contains(nearest), abs(time - Double(nearest)) <= tolerance {
                slots[nearest] = true
                onGrid += 1
            }
        }
        guard onGrid >= 8, Double(onGrid) / Double(max(1, inRange)) >= 0.72 else { return nil }
        var cost = 0
        for slot in 0..<end where slots[slot] {
            let weight = weights[slot % 4]
            for following in (slot + 1)...end {
                let nextWeight = weights[following % 4]
                if nextWeight > weight {
                    if !slots[following] { cost += nextWeight - weight }
                    break
                }
                if slots[following] { break }
                if following % 4 == 0 { break }
            }
        }
        return min(1, Float(cost) / Float((beats.count - 1) * 2))
    }

    // Measure paired eighth-note timing only in intervals bounded by
    // observed beat onsets and containing a single intermediate onset.
    static func beatUpbeatRatio(beats: [Double], onsets: [Int]) -> Float? {
        guard beats.count >= 9, let origin = beats.first else { return nil }
        let period = beats[1] - origin
        guard period.isFinite, period > 0 else { return nil }
        var anchors = Array(repeating: false, count: beats.count)
        var upbeats = Array(repeating: [Double](), count: beats.count - 1)
        for onset in onsets {
            let time = (Double(onset) / 50 - origin) / period
            guard time >= -0.1, time <= Double(beats.count - 1) + 0.1 else { continue }
            let nearest = Int(time.rounded())
            let fraction = time - floor(time)
            if abs(time - Double(nearest)) <= 0.10, anchors.indices.contains(nearest) {
                anchors[nearest] = true
            } else {
                let interval = Int(floor(time))
                if upbeats.indices.contains(interval) { upbeats[interval].append(fraction) }
            }
        }
        let phases = upbeats.indices.compactMap { i -> Double? in
            guard anchors[i], anchors[i + 1], upbeats[i].count == 1, let phase = upbeats[i].first,
                  (0.32...0.77).contains(phase) else { return nil }
            return phase
        }.sorted()
        guard phases.count >= 8, phases.count * 3 >= upbeats.count,
              phases[3 * phases.count / 4] - phases[phases.count / 4] <= 0.09 else { return nil }
        let center = phases[phases.count / 2]
        return Float(center / (1 - center))
    }

    private static func chroma(_ slice: MusicSlice) -> [Float] {
        Array(slice.values[chromaStart..<(chromaStart + 12)]).map { $0.isFinite ? $0 : 0 }
    }

    private static func normalizedChroma(_ slices: ArraySlice<MusicSlice>) -> [Float] {
        var x = Array(repeating: Float(0), count: 12)
        for slice in slices {
            for (i, value) in chroma(slice).enumerated() { x[i] += value }
        }
        return MetalIntelligence.unit(x)
    }

    static func complete(_ survey: inout MusicSurvey, neural: [IntelligenceSegment] = []) {
        let slices = survey.slices
        guard !slices.isEmpty else { return }
        survey.descriptors = descriptors(slices[...], variation: true)
        func add(_ id: String, _ value: Float, _ confidence: Float? = nil) {
            survey.descriptors.append(MusicDescriptor(id: id, value: value, source: "DSP", confidence: confidence))
        }
        survey.rhythmRevision = rhythmRevision
        survey.beatTimes.removeAll(keepingCapacity: true)
        let envelope = onsetEnvelope(slices)
        let duration = survey.coveredUntil
        let avg = envelope.reduce(0, +) / Float(max(1, envelope.count))
        let onsets = envelope.indices.dropFirst().dropLast().filter {
            envelope[$0] > avg * 2.5 && envelope[$0] > 0.05
                && envelope[$0] >= envelope[$0 - 1] && envelope[$0] > envelope[$0 + 1]
        }
        add("onsets_per_second", Float(Double(onsets.count) / max(1, duration)))
        if let tempo = pulse(envelope) {
            add("tempo_bpm", tempo.bpm, tempo.strength)
            add("pulse_periodicity", tempo.strength)
            if let grid = rhythmGrid(envelope, onsets: onsets, period: tempo.period) {
                survey.beatTimes = grid.beats
                for (name, value) in zip(phaseNames, grid.features) { add(name, value, tempo.strength) }
                if tempo.strength >= 0.3, let ratio = beatUpbeatRatio(beats: grid.beats, onsets: onsets) {
                    survey.descriptors.append(MusicDescriptor(id: upbeatRatioID, value: ratio,
                        source: "DSP / paired beat and upbeat onset timing", confidence: tempo.strength))
                }
                if tempo.strength >= 0.3, grid.features[2] < 0.2,
                   let syncopation = binaryGridSyncopation(beats: grid.beats, onsets: onsets) {
                    survey.descriptors.append(MusicDescriptor(id: syncopationID, value: syncopation,
                        source: "DSP / binary beat-grid onset syncopation", confidence: tempo.strength))
                }
            }
        }
        let local = stride(from: 0, to: envelope.count, by: 500).compactMap {
            pulse(Array(envelope[$0..<min($0 + 500, envelope.count)]))?.bpm
        }
        if let minBPM = local.min(), let maxBPM = local.max(), local.count >= 2 {
            let mean = local.reduce(0, +) / Float(local.count)
            let deviation = sqrt(local.reduce(Float(0)) { $0 + ($1 - mean) * ($1 - mean) } / Float(local.count))
            add("tempo_stability", 1 / (1 + deviation / max(1, mean)))
            add("local_tempo_range_bpm", maxBPM - minBPM)
        }
        let whole = normalizedChroma(slices[...])
        if !whole.isEmpty {
            let sum = max(1e-6, whole.reduce(0, +))
            let entropy = whole.reduce(Float(0)) { sumLog, weight in
                let p = weight / sum
                return sumLog - p * log(max(1e-8, p))
            }
            add("chroma_entropy", entropy / log(12))
            let changes = zip(slices, slices.dropFirst()).compactMap { pair -> Float? in
                let a = MetalIntelligence.unit(chroma(pair.0))
                let b = MetalIntelligence.unit(chroma(pair.1))
                return a.isEmpty || b.isEmpty ? nil : 1 - MetalIntelligence.dot(a, b)
            }
            if !changes.isEmpty { add("chroma_change", changes.reduce(0, +) / Float(changes.count)) }
        }
        let major: [Float] = [6.35,2.23,3.48,2.33,4.38,4.09,2.52,5.19,2.39,3.66,2.29,2.88]
        let minor: [Float] = [6.33,2.68,3.52,5.38,2.6,3.53,2.54,4.75,3.98,2.69,3.34,3.17]
        func centered(_ values: [Float]) -> [Float] {
            let mean = values.reduce(0, +) / 12
            return MetalIntelligence.unit(values.map { $0 - mean })
        }
        let observed = centered(whole)
        var keys: [(String, Float)] = []
        for (mode, template) in [("major", major), ("minor", minor)] {
            let reference = centered(template)
            for pitch in 0..<12 {
                let rotated = (0..<12).map { reference[($0 - pitch + 12) % 12] }
                keys.append(("\(notes[pitch]) \(mode)", MetalIntelligence.dot(observed, rotated)))
            }
        }
        keys.sort { $0.1 > $1.1 }
        if keys[0].1 >= 0.50, keys[0].1 - keys[1].1 >= 0.025 {
            survey.key = keys[0].0
            survey.keyConfidence = keys[0].1 - keys[1].1
        }
        survey.chords = slices.map { slice in
            let features = MetalIntelligence.unit(chroma(slice))
            guard !features.isEmpty else { return nil }
            let scores = (0..<24).map { index -> Float in
                let root = index % 12
                return (features[root] + features[(root + (index < 12 ? 4 : 3)) % 12] + features[(root + 7) % 12]) / sqrt(3)
            }
            let sorted = scores.indices.sorted { scores[$0] > scores[$1] }
            let best = sorted[0]
            guard scores[best] >= 0.66, scores[best] - scores[sorted[1]] >= 0.055 else { return nil }
            return notes[best % 12] + (best >= 12 ? "m" : "")
        }
        survey.sections = sections(slices, neural: neural)
        add("section_boundaries_per_minute", Float(Double(max(0, survey.sections.count - 1)) * 60 / max(1, duration)))
    }

    private static func sections(_ slices: [MusicSlice], neural: [IntelligenceSegment]) -> [MusicSection] {
        func embedding(start: Double, end: Double) -> [Float] {
            guard !neural.isEmpty else { return [] }
            var sum = Array(repeating: Float(0), count: 1536)
            var found = false
            for vector in neural where (start..<end).contains((vector.start + vector.end) / 2)
                && vector.embedding.count == sum.count {
                found = true
                for i in sum.indices { sum[i] += vector.embedding[i] }
            }
            return found ? MetalIntelligence.unit(sum) : []
        }
        let chromas = slices.map { MetalIntelligence.unit(chroma($0)) }
        let neuralVectors = neural.isEmpty ? [] : slices.map { embedding(start: $0.start, end: $0.end) }
        let indices = [0, 2, 6, 8, 9, 12] + Array(30..<42)
        let deviations: [(Float, Float)] = indices.map { index in
            let values = slices.map { $0.values[index] }.filter(\.isFinite)
            let mean = values.reduce(0, +) / Float(max(1, values.count))
            let variance = values.reduce(Float(0)) { $0 + ($1 - mean) * ($1 - mean) } / Float(max(1, values.count))
            return (mean, max(0.001, sqrt(variance)))
        }
        let texture: [[Float]] = slices.map { slice in
            zip(indices, deviations).map { index, stats in
                let value = slice.values[index]
                return value.isFinite ? min(3, max(-3, (value - stats.0) / stats.1)) : 0
            }
        }
        func distance(_ left: Int, _ right: Int) -> Float {
            let a = chromas[left], b = chromas[right]
            let chromaDistance = a.isEmpty || b.isEmpty ? 0 : 1 - MetalIntelligence.dot(a, b)
            let meanSquare = zip(texture[left], texture[right]).reduce(Float(0)) {
                $0 + ($1.0 - $1.1) * ($1.0 - $1.1)
            } / Float(indices.count)
            let acoustic = 0.5 * chromaDistance + 0.5 * (1 - exp(-0.4 * meanSquare))
            if !neuralVectors.isEmpty, !neuralVectors[left].isEmpty, !neuralVectors[right].isEmpty {
                return acoustic * 0.78 + (1 - MetalIntelligence.dot(neuralVectors[left], neuralVectors[right])) * 0.22
            }
            return acoustic
        }
        func meanDistance(_ left: Range<Int>, _ right: Range<Int>) -> Float {
            var sum: Float = 0
            var count = 0
            for a in left {
                for b in right where a != b {
                    sum += distance(a, b)
                    count += 1
                }
            }
            return sum / Float(max(1, count))
        }
        // Checkerboard novelty: a boundary should increase cross-side distance
        // relative to variation already present within the two neighborhoods.
        var novelty = Array(repeating: Float(0), count: slices.count)
        if slices.count >= 6 {
            for i in 2..<(slices.count - 2) {
                for radius in [2, 4] {
                    let left = max(0, i - radius)..<i
                    let right = i..<min(slices.count, i + radius)
                    let within = (meanDistance(left, left) + meanDistance(right, right)) / 2
                    novelty[i] += max(0, meanDistance(left, right) - within) / 2
                }
            }
        }
        let sorted = novelty.sorted()
        let median = sorted[sorted.count / 2]
        let deviationsFromMedian = novelty.map { abs($0 - median) }.sorted()
        let threshold = max(0.016, median + deviationsFromMedian[sorted.count / 2] * 0.4)
        let peaks = novelty.indices.dropFirst(2).dropLast(2).filter { i in
            novelty[i] >= threshold && novelty[i] > novelty[i - 1] && novelty[i] >= novelty[i + 1]
        }.sorted { novelty[$0] > novelty[$1] }
        var bounds = [0]
        for peak in peaks where bounds.allSatisfy({ abs($0 - peak) >= 2 }) {
            bounds.append(peak)
        }
        bounds.sort()
        bounds.append(slices.count)
        var result: [MusicSection] = []
        var prior: [[Float]] = []
        var priorEmbeddings: [[Float]] = []
        for (left, right) in zip(bounds, bounds.dropFirst()) {
            let group = slices[left..<right]
            let feature = normalizedChroma(group)
            let sectionEmbedding = embedding(start: group.first!.start, end: group.last!.end)
            let match = prior.indices.filter {
                guard $0 < prior.count - 1, MetalIntelligence.dot(prior[$0], feature) > 0.94 else { return false }
                return sectionEmbedding.isEmpty || priorEmbeddings[$0].isEmpty
                    || MetalIntelligence.dot(priorEmbeddings[$0], sectionEmbedding) > 0.82
            }
                .max { MetalIntelligence.dot(prior[$0], feature) < MetalIntelligence.dot(prior[$1], feature) }
            result.append(MusicSection(start: group.first!.start, end: group.last!.end,
                boundaryStrength: left == 0 ? nil : novelty[left], repeatedSection: match,
                descriptors: descriptors(group, variation: false),
                embedding: sectionEmbedding.isEmpty ? nil : sectionEmbedding, boundarySource: !neuralVectors.isEmpty && !neuralVectors[left].isEmpty ? "DSP + MERT" : "DSP"))
            prior.append(feature)
            priorEmbeddings.append(sectionEmbedding)
        }
        return result
    }
}

enum MusicMoodDynamics {
    static let suffix = "_temporal_sd"

    static func summarize(_ segments: [IntelligenceSegment], labels: [String]) -> [MusicDescriptor] {
        let ordered = segments.sorted { $0.start < $1.start }
        return labels.compactMap { label in
            var samples: [(MusicDescriptor, Double)] = []
            var usedUntil = -Double.infinity
            var duration = 0.0
            for segment in ordered {
                guard let tag = segment.tags?.first(where: { $0.id == label && $0.value.isFinite }) else { continue }
                let fresh = segment.end - max(segment.start, usedUntil)
                guard fresh >= 1 else { continue }
                samples.append((tag, fresh))
                usedUntil = segment.end
                duration += fresh
            }
            guard samples.count >= 5, duration >= 12,
                  let first = samples.first?.0, let beginning = ordered.first?.start,
                  duration >= (usedUntil - beginning) * 0.6 else { return nil }
            let average = samples.reduce(0.0) { $0 + Double($1.0.value) * $1.1 } / duration
            let variance = samples.reduce(0.0) { partial, sample in
                let residual = Double(sample.0.value) - average
                return partial + residual * residual * sample.1
            } / duration
            return MusicDescriptor(id: label + suffix, value: Float(sqrt(variance)),
                source: first.source + " / temporal spread", confidence: first.confidence)
        }
    }
}

struct MusicTagManifest: Codable {
    struct TagMetric: Codable {
        let label: String
        let validation: [String: Double]
        let test: [String: Double]?
        var validationThreshold: Double?
        var architecture: String?
        var architecturesCompared: [String: [String: Double]]?
        var calibration: [String: Double]?
        var previousProbeOnSameTest: [String: Double]?
        var originalRevision: String?
        var trainingTracks: Int?
        var trainingAnnotations: String?
        var evaluationSplit: String?
        var independentTest: [String: Double]?
        var scoreSource: String?
    }
    struct Emotion: Codable {
        struct Metric: Codable {
            let label: String
            let mae: Double
            let baselineMAE: Double
            let improvement: Double
            let concordance: Double
            var architecture: String?
            var holdout: [String: [String: Double]]?
            var merpBaseline: [String: [String: Double]]?
            var meanBaseline: [String: [String: Double]]?
            var validationArchitectures: [String: [String: [String: Double]]]?
        }
        let dataset: String
        let revision: String
        let tracks: Int
        let evaluation: String
        let source: String
        let metrics: [Metric]
        var splitCounts: [String: Int]?
        var artistMetadataCount: Int?
        var windowsPerRecording: Int?
    }
    var temporalEmotionLabels: [String] {
        emotion?.metrics.filter { ($0.holdout?["withinRecording"]?["pearson"] ?? 0) >= 0.20 }.map(\.label) ?? []
    }
    var descriptorIDs: [String] {
        labels + (supplementalProbes?.map(\.label) ?? []) + (emotion?.metrics.map(\.label) ?? [])
            + temporalEmotionLabels.map { $0 + MusicMoodDynamics.suffix }
    }
    var classificationThresholds: [String: Double] {
        Dictionary((metrics + (supplementalProbes ?? [])).compactMap { row -> (String, Double)? in
            guard let threshold = row.validationThreshold,
                  threshold > 0, threshold < 1 else { return nil }
            return (row.label, threshold)
        }, uniquingKeysWith: { first, _ in first })
    }
    var customizationThresholds: [String: Double] {
        let moodIDs = Set(PulseMood.allCases.map(\.descriptorID))
        return classificationThresholds.filter { moodIDs.contains($0.key) }
    }
    var emotion: Emotion?
    let revision: String
    let dataset: String
    let labels: [String]
    let metrics: [TagMetric]
    let trackCounts: [String: Int]
    var artistMapping: String?
    var splitPolicy: String?
    var artistCounts: [String: Int]?
    var supplementalRevision: String?
    var supplementalProbes: [TagMetric]?
}

struct SupplementalMusicWeights: Decodable {
    struct Probe: Decodable {
        let weights: [Float]
        let bias: Float
    }

    let supplementalWeights: [String: Probe]

    func classify(_ embedding: [Float], using rows: [MusicTagManifest.TagMetric]) -> [MusicDescriptor] {
        guard embedding.count == 1536 else { return [] }
        return rows.compactMap { row in
            guard let probe = supplementalWeights[row.label], probe.weights.count == embedding.count else { return nil }
            let logit = MetalIntelligence.dot(probe.weights, embedding) + probe.bias
            guard logit.isFinite else { return nil }
            let score: Float = 1 / (1 + exp(-max(-24, min(24, logit))))
            return MusicDescriptor(id: row.label, value: score, source: row.scoreSource ?? "MTG-Jamendo / MERT",
                confidence: row.validation["AUROC"].map {
                    Float(max(0, 2 * min($0, row.test?["AUROC"] ?? $0) - 1))
                })
        }
    }
}

struct IntelligenceFragmentMatch: Codable {
    let trackID: String
    let start: Double
    let end: Double
    let similarity: Float
}

struct IntelligenceCoverage: Codable {
    var dsp: Double
    var mert: Double
    var pitch: Double?
    var soundSources: Double?
    var vocalCoverage: Double?
    let segments: Int
    let characteristics: Int
    var completedSurvey: Bool?
    var denseCursor: Double?
    var soundSourceCursor: Double?
    var vocalCursor: Double?
    init(_ result: IntelligenceAnalysis) {
        let duration = max(0.001, result.duration ?? 0)
        dsp = min(1, (result.survey?.coveredUntil ?? 0) / duration)
        completedSurvey = result.survey?.dspComplete ?? (dsp >= 0.999)
        mert = result.neuralCoverage ?? 0
        denseCursor = result.detailCursor.map { min(1, max(0, $0 / duration)) }
        soundSourceCursor = result.survey?.soundSources.map { min(1, $0.cursor / duration) }
        vocalCursor = result.survey?.vocal.map { min(1, $0.cursor / duration) }
        vocalCoverage = result.survey?.vocal.map {
            min(1, $0.windows.reduce(0) { $0 + $1.end - $1.start } / duration)
        }
        soundSources = result.survey?.soundSources.map {
            min(1, $0.frames.reduce(0) { $0 + $1.end - $1.start } / duration)
        }
        pitch = result.survey?.transcription.map { min(1, Double($0.checkpoint) / MusicNoteDecoder.sampleRate / duration) }
        segments = result.segments.count
        characteristics = result.descriptorCount
    }

    func fraction(for stage: String) -> Double? {
        switch stage {
        case "Dense MERT": return denseCursor
        case "Basic Pitch": return pitch
        case "YAMNet": return soundSourceCursor
        case "Open-Unmix": return vocalCursor
        default: return nil
        }
    }
}

struct IntelligenceStageProgress: Codable {
    let name: String
    let fraction: Double?
}

struct IntelligenceDetailTargets: Codable, Equatable {
    static let storageKey = "Metal_IndexingLibraryDetailTargets"
    let enriched: Set<String>
    let full: Set<String>

    static func select(library: Set<String>, favorites: Set<String>,
                       events: [ListeningSessionEvent]) -> Self {
        var counts: [String: Int] = [:]
        var latest: [String: Double] = [:]
        var replayed = Set<String>()
        for event in events where library.contains(event.filename) && MetalIntelligence.reward(event) >= 0.5 {
            counts[event.filename, default: 0] += 1
            latest[event.filename] = max(latest[event.filename] ?? 0, event.timestamp)
            if event.replayedRanges?.isEmpty == false { replayed.insert(event.filename) }
        }
        let ranked = library.filter { favorites.contains($0) || counts[$0, default: 0] >= 2 || replayed.contains($0) }
            .sorted { a, b in
                func score(_ id: String) -> Int {
                    (favorites.contains(id) ? 4 : 0) + (replayed.contains(id) ? 2 : 0) + min(3, counts[id, default: 0])
                }
                if score(a) != score(b) { return score(a) > score(b) }
                if latest[a] != latest[b] { return (latest[a] ?? 0) > (latest[b] ?? 0) }
                return a < b
            }
        let enriched = ranked.prefix(12)
        return Self(enriched: Set(enriched),
                    full: Set(enriched.filter { favorites.contains($0) || replayed.contains($0) }.prefix(3)))
    }
}

struct IntelligenceIndexError: Codable {
    let trackID: String
    let error: String
}

struct IntelligenceIndexStep: Codable {
    let time: Date
    let stage: String
    let detail: String
}

enum LibraryIndexBackgroundWork {
    static func shouldRequest(_ stats: IntelligenceIndexStats, retryOpeningLibrary: Bool,
                              leavingForeground: Bool) -> Bool {
        stats.hasSchedulableWork || retryOpeningLibrary ||
            (leavingForeground && stats.queueReady != true && stats.submittedFiles > 0)
    }

    static func earliestStart(now: Date, notBefore: Date, activeGrant: Bool) -> Date {
        max(notBefore, now.addingTimeInterval(activeGrant ? 15 * 60 : 60))
    }
}

struct IntelligenceIndexStats: Codable {
    var queueReady: Bool?
    var pendingTrackIDs: Set<String>?
    var pendingInitialTrackIDs: Set<String>?
    var completedStages: [String: Int]?
    var completedTracks: Int?
    var savedCheckpoints: Int?
    var detailProgress: IntelligenceStageProgress?
    var lastBackgroundCheckpointAt: Date?
    var activeCheckpoint: String?
    var hasSchedulableWork: Bool {
        queueReady == true && !(pendingTrackIDs ?? []).isEmpty
    }

    var snapshotAt: Date?
    var workerState: String?
    var workerReason: String?
    var queuedQuick: Int?
    var pendingStages: [String: Int]?
    var deferredStages: [String: Int]?
    var blockedStages: [String]?
    var lastCheckpointAt: Date?
    var lastCheckpointTrack: String?
    var lastCheckpointStage: String?
    var submittedFiles = 0
    var activeTrack: String?
    var inFlightStage: String?
    var stageStartedAt: Date?
    var libraryRegistered = false
    var storageError: String?
    var phase = "Waiting for library"
    var analysisPace: String?
    var queuedSurvey = 0
    var queuedDetail = 0
    var priorityTracks: [String] = []
    var playbackTrack: String?
    var tracedTrack: String?
    var trace: [IntelligenceIndexStep] = []
    var pitchLoaded = false
    var richCacheEntries = 0
    var total = 0
    var eligible = 0
    var skipped: [String: String] = [:]
    var mertStatus = "Idle"
    var mertComputeUnits: String?
    var mertFailureStage: String?
    var mertLoadSeconds: [Double] = []
    var mertUsesCPUFallback = false
    var mertFallbackReason: String?
    var tagStatus = "Idle"
    var coverage: [String: IntelligenceCoverage] = [:]
    var errors: [IntelligenceIndexError] = []
    var errorCount = 0
    var analysisSeconds: [String: Double] = [:]
    var mertInferenceSeconds: [Double] = []
    var tagInferenceSeconds: [Double] = []
    var mertLoaded = false
    var tagsLoaded = false
    var tagError: String?
    var vocalStatus: String?
    var vocalLoaded: Bool?
    var vocalInferenceSeconds: [Double]?
    var vocalWindowSeconds: [Double]?
    var soundSourceStatus: String?
    var soundSourceLoaded: Bool?
    var soundSourceInferenceSeconds: [Double]?
    var pitchStatus: String?
    var pitchInferenceSeconds: [Double]?
    var indexBytes = 0
    var cacheEntries = 0
    var pauseReason: String?

    var completedDSP: Int { coverage.values.filter { $0.completedSurvey ?? ($0.dsp >= 0.999) }.count }

    var visibleProgress: IntelligenceStageProgress? {
        let files = max(0, total - skipped.count)
        guard queueReady == true, files > 0 else { return nil }
        if let quick = queuedQuick, quick > 0 {
            return IntelligenceStageProgress(name: "Quick MERT",
                fraction: Double(max(0, files - quick)) / Double(files))
        }
        if queuedSurvey > 0 {
            let finished = Double(max(0, files - queuedSurvey))
            let partial = coverage.reduce(0.0) { value, entry in
                let (id, track) = entry
                return value + (skipped[id] != nil || track.completedSurvey == true ? 0 : track.dsp)
            }
            return IntelligenceStageProgress(name: "DSP Survey", fraction: min(1, (finished + partial) / Double(files)))
        }
        if completedTracks == files { return IntelligenceStageProgress(name: "Indexing complete", fraction: 1) }
        return detailProgress
    }

    var averageAnalysisSeconds: Double? {
        let completed = analysisSeconds.filter { coverage[$0.key]?.completedSurvey == true }
        return completed.isEmpty ? nil : completed.values.reduce(0, +) / Double(completed.count)
    }

    mutating func record(id: String, duration: Double, result: IntelligenceAnalysis) {
        analysisSeconds[id, default: 0] += duration
        coverage[id] = IntelligenceCoverage(result)
    }

    mutating func addInference(_ seconds: Double, isTag: Bool) {
        if isTag {
            tagInferenceSeconds.append(seconds)
            if tagInferenceSeconds.count > 512 { tagInferenceSeconds.removeFirst(128) }
        } else {
            mertInferenceSeconds.append(seconds)
            if mertInferenceSeconds.count > 512 { mertInferenceSeconds.removeFirst(128) }
        }
    }
}

/// Each descriptor learns its own scale from listening history. Contributions
/// are averaged within families, capping the total influence of extra features.
struct MusicTaste: Codable {
    struct Moment: Codable {
        var weight = 0.0
        var sum = 0.0
        var squares = 0.0
        mutating func add(_ value: Double, _ importance: Double) {
            weight += importance
            sum += value * importance
            squares += value * value * importance
        }
        var mean: Double { sum / max(0.001, weight) }
        var variance: Double { max(0, squares / max(0.001, weight) - mean * mean) }
    }
    struct Evidence: Codable {
        var positive = Moment()
        var negative = Moment()
        var session = Moment()
    }
    var measurements: [String: Evidence] = [:]

    static func group(_ id: String) -> String {
        if let prefix = id.components(separatedBy: "---").first, prefix != id {
            return prefix == "mood/theme" ? "mood" : prefix
        }
        if id.hasPrefix("chroma") { return "harmony" }
        if MusicDSP.rhythmNames.contains(id) { return "rhythm" }
        if id == "section_boundaries_per_minute" { return "structure" }
        return "acoustic"
    }

    private static func measurementKey(_ descriptor: MusicDescriptor) -> String {
        // Models that estimate the same instrument can have different score
        // distributions. Keep their learned scales separate during migration.
        if group(descriptor.id) == "instrument" {
            return descriptor.id + " · " + descriptor.source
        }
        return descriptor.id
    }

    private static func reliability(_ descriptor: MusicDescriptor) -> Double {
        descriptor.confidence.map { max(0.10, min(1, Double($0))) } ?? 1
    }

    mutating func observe(_ descriptors: [MusicDescriptor], reward: Double, currentSession: Bool) {
        guard reward.isFinite, abs(reward) > 0.02 else { return }
        for descriptor in descriptors where descriptor.value.isFinite {
            let key = Self.measurementKey(descriptor)
            let weight = abs(reward) * Self.reliability(descriptor)
            let value = Double(descriptor.value)
            if reward > 0 {
                measurements[key, default: Evidence()].positive.add(value, weight)
                if currentSession { measurements[key, default: Evidence()].session.add(value, weight) }
            } else {
                measurements[key, default: Evidence()].negative.add(value, weight)
            }
        }
    }

    func contributions(_ descriptors: [MusicDescriptor]) -> [String: Double] {
        var scores: [String: (Double, Double)] = [:]
        for descriptor in descriptors {
            guard let learned = measurements[Self.measurementKey(descriptor)], descriptor.value.isFinite else { continue }
            let group = Self.group(descriptor.id)
            let scaleFloor: Double
            if descriptor.id.contains("hz") { scaleFloor = 180 }
            else if descriptor.id.hasSuffix("_midi") || descriptor.id.hasSuffix("_semitones") { scaleFloor = 3 }
            else if descriptor.id.hasSuffix("_db") || descriptor.id.hasSuffix("_dbtp") || descriptor.id.contains("dbfs") { scaleFloor = 5 }
            else if descriptor.id.contains("bpm") { scaleFloor = 10 }
            else if descriptor.id.hasPrefix("mfcc_") { scaleFloor = 2 }
            else { scaleFloor = 0.12 }
            let scale = max(scaleFloor, sqrt(max(learned.positive.variance, learned.negative.variance)))
            let value = Double(descriptor.value)
            func match(_ moment: Moment) -> Double {
                min(1, moment.weight / 4) * exp(-abs(value - moment.mean) / scale)
            }
            let reliability = Self.reliability(descriptor)
            let signed = match(learned.positive) - 0.75 * match(learned.negative)
            let old = scores[group] ?? (0, 0)
            scores[group] = (old.0 + signed * reliability, old.1 + 1)
            let session = scores["session_descriptors"] ?? (0, 0)
            if learned.session.weight > 0 {
                scores["session_descriptors"] = (session.0 + match(learned.session) * reliability, session.1 + 1)
            }
        }
        return scores.mapValues { $0.0 / max(1, $0.1) }
    }
}

struct IntelligenceRankItem: Codable {
    let trackID: String
    let score: Double
    let contributions: [String: Double]
    let completion: Double?
    let skip: Double?
}

struct IntelligenceRankComparison: Codable {
    let seed: UInt64
    let candidates: Int
    let vibe: String
    let legacy: [IntelligenceRankItem]
    let mert: [IntelligenceRankItem]
    let expanded: [IntelligenceRankItem]
    var holdout: [String: IntelligenceHoldout]?
    var mertCandidates: Int?
    var featureCandidates: Int?
    var contributionCounts: [String: Int]?
    var holdoutByVibe: [String: [String: IntelligenceHoldout]]?
    var diversityByVibe: [String: [String: Double]]?
    var featureAblationByVibe: [String: [String: IntelligenceHoldout]]?
    var featureCandidatesBySource: [String: Int]?
    var featureAblationScope: String?
    var baselineDescription: String?
    var customized: [IntelligenceRankItem]?
}

enum IntelligenceFeatureSource: String, CaseIterable {
    case basicPitch, yamnet, openUnmix, loudness, truePeak, moodTags, mertInstrumentTags

    func contains(_ descriptor: MusicDescriptor) -> Bool {
        switch self {
        case .basicPitch: return descriptor.source == "Basic Pitch"
        case .yamnet: return descriptor.source == "Google YAMNet / AudioSet"
        case .openUnmix: return VocalAnalysis.ids.contains(descriptor.id)
        case .loudness: return descriptor.id == IntegratedLoudness.descriptorID
        case .truePeak: return descriptor.id == TruePeakMeter.descriptorID
        case .moodTags:
            return descriptor.id.hasPrefix("mood/theme---")
                && (descriptor.source == "MTG-Jamendo / MERT" || descriptor.source == "Emotify / MERT")
        case .mertInstrumentTags:
            return descriptor.id.hasPrefix("instrument---") && descriptor.source == "MTG-Jamendo / MERT"
        }
    }

    var resultKey: String { "without_" + rawValue }
}

struct IntelligenceHoldout: Codable {
    let recallAt10: Double
    let ndcgAt10: Double
    let relevantTracks: Int
    let holdoutInteractions: Int
    var windows: Int?
}

struct IntelligenceRankingContext {
    enum Variant: Equatable { case legacy, mert, expanded }
    let candidates: [DailyMixCandidate]
    let profile: MetalIntelligence.Profile
    let analyses: [String: IntelligenceAnalysis]
    var vibe: PulseVibe
    let now: Double
    let previous: String?
    let recent: [String]
    let reserved: Set<String>
    let upcoming: [String]
    let seed: UInt64
    var events: [ListeningSessionEvent] = []
    var favoriteChanges: [ListeningFavoriteChange] = []
    var mood: PulseMood?

    var moodThresholds: [String: Double] = [:]

    static func belongsToMode(_ candidate: DailyMixCandidate, vibe: PulseVibe) -> Bool {
        switch vibe {
        case .forYou: return true
        case .favorites: return candidate.isFavorite || (candidate.equivalentPlays >= 2 && candidate.taste >= 0.58)
        case .discover: return !candidate.isFavorite && (candidate.isUnheard || candidate.equivalentPlays < 1)
        case .rediscover: return candidate.isRediscovery
        }
    }

    private func moodScore(_ mood: PulseMood, candidate: DailyMixCandidate) -> Double? {
        let id = mood.descriptorID
        if candidate.explicitMoodLabels.contains(id) { return 1 }
        guard let threshold = moodThresholds[id], let tag = analyses[candidate.id]?.tags?.first(where: { $0.id == id }),
              let confidence = tag.confidence else { return nil }
        return mood.boost(score: Double(tag.value), threshold: threshold, reliability: Double(confidence))
    }

    func rank(_ variant: Variant, omitting source: IntelligenceFeatureSource? = nil) -> [IntelligenceRankItem] {
        rank(variant, omitting: source, evidenceCache: [:])
    }

    private func rank(_ variant: Variant, omitting source: IntelligenceFeatureSource?,
                      evidenceCache: [String: MetalIntelligence.Evidence]) -> [IntelligenceRankItem] {
        var evidenceByID: [String: MetalIntelligence.Evidence] = [:]
        var components: [String: [String: Double]] = [:]
        var adjustment: [String: Double] = [:]
        var eligible: [DailyMixCandidate] = []
        let selectedMood = variant == .expanded ? mood : nil
        var moodMatches: [String: Double] = [:]
        if let selectedMood {
            for candidate in candidates where Self.belongsToMode(candidate, vibe: vibe) && !reserved.contains(candidate.id) {
                if let score = moodScore(selectedMood, candidate: candidate) {
                    moodMatches[candidate.id] = score
                }
            }
        }
        for candidate in candidates {
            guard Self.belongsToMode(candidate, vibe: vibe) else { continue }
            var parts: [String: Double] = [:]
            if let mood = selectedMood, !moodMatches.isEmpty {
                parts["Mood · " + mood.rawValue] = moodMatches[candidate.id]
            }
            eligible.append(candidate)
            if variant != .legacy, let analysis = analyses[candidate.id] {
                let filtered = source.map { omitted in
                    (analysis.acousticDescriptors + (analysis.tags ?? [])).filter { !omitted.contains($0) }
                }
                let hasFeatures = variant == .expanded && (analysis.lyricEmbedding?.isEmpty == false ||
                    (filtered.map { !$0.isEmpty } ?? (analysis.descriptorCount > 0)))
                if !analysis.embedding.isEmpty || hasFeatures {
                    var evidence = evidenceCache[candidate.id] ?? MetalIntelligence.evidence(for: analysis, id: candidate.id,
                        profile: profile, includeDescriptors: variant == .expanded)
                    if variant == .expanded, let filtered {
                        evidence.features = profile.musicTaste.contributions(filtered)
                    }
                    parts.merge(MetalIntelligence.rankingComponents(evidence, candidate: candidate, vibe: vibe,
                        profile: profile, now: now, includeDescriptors: variant == .expanded), uniquingKeysWith: +)
                    evidenceByID[candidate.id] = evidence
                }
            }
            if !parts.isEmpty {
                components[candidate.id] = parts
                adjustment[candidate.id] = parts.sorted { $0.key < $1.key }.reduce(0) { $0 + $1.value }
            }
        }
        var selected: [IntelligenceRankItem] = []
        _ = PulseFlowEngine.nextTracks(from: eligible, vibe: vibe, previousTrackID: previous,
            recentTrackIDs: recent, reservedTrackIDs: reserved, previousUpcoming: upcoming, seed: seed,
            personalization: adjustment, embeddings: variant == .legacy ? [:] : analyses.mapValues(\.embedding),
            useModeAudioTarget: moodMatches.isEmpty) {
                id, score, base in
                let parts = (components[id] ?? [:]).merging(base) { first, second in first + second }
                selected.append(IntelligenceRankItem(trackID: id, score: score, contributions: parts,
                    completion: evidenceByID[id]?.completion, skip: evidenceByID[id]?.skip))
            }
        return selected
    }

    private func holdout(sources: [IntelligenceFeatureSource]) -> [String: [String: IntelligenceHoldout]] {
        let ordered = events.sorted { $0.timestamp < $1.timestamp }
        guard ordered.count >= 24 else { return [:] }
        let cutoff = ordered.count * 4 / 5
        let windowSize = max(5, (ordered.count - cutoff + 5) / 6)
        let variants: [(String, Variant, IntelligenceFeatureSource?)] =
            [("legacy", .legacy, nil), ("mert", .mert, nil), ("expanded", .expanded, nil)]
            + sources.map { ($0.resultKey, .expanded, $0) }
        var totals: [PulseVibe: [String: (recall: Double, ndcg: Double)]] = [:]
        var relevantTracks = Set<String>()
        var interactions = 0
        var windows = 0
        for start in stride(from: cutoff, to: ordered.count, by: windowSize) {
            let first = ordered[start]
            let date = min(first.startedAt ?? first.timestamp, first.timestamp) - 0.001
            let prefix = ordered[..<start].filter { $0.timestamp <= date }
            let suffix = ordered[start..<min(ordered.count, start + windowSize)]
            let prior = prefix.last?.filename
            let history = Dictionary(grouping: prefix, by: \.filename)
            let available = candidates.filter { candidate in
                history[candidate.id] != nil || candidate.availableSince.map { $0 <= date } != false
            }
            let known = Set(available.map(\.id))
            let relevant = Set(suffix.filter {
                known.contains($0.filename) && $0.filename != prior && MetalIntelligence.reward($0) >= 0.5
            }.map(\.filename))
            guard !relevant.isEmpty, !prefix.isEmpty else { continue }
            windows += 1
            interactions += suffix.count
            relevantTracks.formUnion(relevant)
            let changes = favoriteChanges.filter { $0.timestamp <= date }
            var observations: [String: (time: Double, favorite: Bool)] = [:]
            for event in prefix {
                guard let favorite = event.favorited else { continue }
                let time = event.startedAt ?? event.timestamp
                if observations[event.filename].map({ $0.time <= time }) ?? true {
                    observations[event.filename] = (time, favorite)
                }
            }
            for change in changes {
                if observations[change.filename].map({ $0.time <= change.timestamp }) ?? true {
                    observations[change.filename] = (change.timestamp, change.added)
                }
            }
            let favorites = Set(observations.filter { $0.value.favorite }.keys)
            let historicalCandidates = available.map { candidate -> DailyMixCandidate in
                let events = history[candidate.id] ?? []
                let reward = events.reduce(0) { $0 + MetalIntelligence.reward($1) }
                let taste = max(0, min(1, 0.55 + 0.35 * reward / Double(events.count + 2)))
                let listened = events.reduce(0) { $0 + $1.listenedSeconds }
                let completions = events.filter { $0.reason == .completed || $0.engagement >= 0.85 }.count
                let isFavorite = favorites.contains(candidate.id)
                let isUnheard = completions == 0 && listened < min(30, candidate.duration > 0 ? candidate.duration / 2 : 30)
                let last = events.last?.timestamp
                let rediscover = !isUnheard && (last.map { date - $0 >= 14 * 86_400 } ?? false) &&
                    (isFavorite || (completions >= 2 && completions * 2 >= events.count) ||
                     events.filter { $0.manuallySelected == true }.count >= 3)
                return DailyMixCandidate(id: candidate.id, artist: candidate.artist, duration: candidate.duration,
                    taste: taste, isUnheard: isUnheard, lastPlayedAt: last, vibe: candidate.vibe,
                    hasAnalyzedVibe: candidate.hasAnalyzedVibe, isFavorite: isFavorite,
                    equivalentPlays: events.reduce(0) { $0 + $1.engagement }, isRediscovery: rediscover)
            }
            let learned = MetalIntelligence.fit(events: prefix, analyses: analyses, favorites: favorites,
                previous: prior, now: date, hour: first.hour, weekday: first.weekday, favoriteChanges: changes)
            let evidenceCache = Dictionary(historicalCandidates.compactMap { candidate
                -> (String, MetalIntelligence.Evidence)? in
                guard let analysis = analyses[candidate.id] else { return nil }
                return (candidate.id, MetalIntelligence.evidence(for: analysis, id: candidate.id, profile: learned))
            }, uniquingKeysWith: { first, _ in first })
            let recentTracks = prefix.suffix(40).map(\.filename)
            for mode in PulseVibe.allCases {
                let replay = IntelligenceRankingContext(candidates: historicalCandidates, profile: learned, analyses: analyses,
                    vibe: mode, now: date, previous: prior, recent: recentTracks,
                    reserved: Set(prior.map { [$0] } ?? []), upcoming: [], seed: seed ^ UInt64(start))
                for (name, variant, source) in variants {
                    let ranked = replay.rank(variant, omitting: source, evidenceCache: evidenceCache)
                    let metrics = MetalIntelligence.metrics(ranked: ranked.map(\.trackID), relevant: relevant, k: 10)
                    let previous = totals[mode]?[name] ?? (0, 0)
                    totals[mode, default: [:]][name] = (previous.recall + metrics.recall, previous.ndcg + metrics.ndcg)
                }
            }
        }
        guard windows > 0 else { return [:] }
        return Dictionary(uniqueKeysWithValues: totals.map { mode, scores in
            (mode.rawValue, scores.mapValues {
                IntelligenceHoldout(recallAt10: $0.recall / Double(windows), ndcgAt10: $0.ndcg / Double(windows),
                    relevantTracks: relevantTracks.count, holdoutInteractions: interactions, windows: windows)
            })
        })
    }

    func comparison() -> IntelligenceRankComparison {
        var comparisonContext = self
        comparisonContext.mood = nil
        let outputs = comparisonContext.rank(.expanded)
        let candidateAnalyses = candidates.compactMap { analyses[$0.id] }
        let sourceCounts = IntelligenceFeatureSource.allCases.map { source in
            (source, candidateAnalyses.filter {
                ($0.acousticDescriptors + ($0.tags ?? [])).contains(where: source.contains)
            }.count)
        }
        let evaluations = holdout(sources: sourceCounts.filter { $0.1 > 0 }.map { $0.0 })
        let baseline = evaluations.mapValues { $0.filter { !$0.key.hasPrefix("without_") } }
        let ablations = evaluations.mapValues { $0.filter { $0.key.hasPrefix("without_") } }
        var diversity: [String: [String: Double]] = [:]
        let byID = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let recentIDs = Set(recent.suffix(40))
        for mode in PulseVibe.allCases {
            let ranked = mode == vibe ? outputs : IntelligenceRankingContext(candidates: candidates, profile: profile,
                analyses: analyses, vibe: mode, now: now, previous: previous, recent: recent,
                reserved: reserved, upcoming: upcoming, seed: seed).rank(.expanded)
            let chosen = ranked.compactMap { byID[$0.trackID] }
            let count = Double(max(1, chosen.count))
            diversity[mode.rawValue] = [
                "uniqueArtistShare": Double(Set(chosen.map { $0.artist.isEmpty ? $0.id : $0.artist.lowercased() }).count) / count,
                "recentTrackShare": Double(chosen.filter { recentIDs.contains($0.id) }.count) / count,
                "unheardShare": Double(chosen.filter(\.isUnheard).count) / count,
                "favoriteShare": Double(chosen.filter(\.isFavorite).count) / count,
                "rediscoveryShare": Double(chosen.filter(\.isRediscovery).count) / count
            ]
        }
        let counts = outputs.flatMap { $0.contributions.filter { abs($0.value) > 1e-8 }.map(\.key) }
        return IntelligenceRankComparison(seed: seed, candidates: candidates.count, vibe: vibe.title,
            legacy: comparisonContext.rank(.legacy), mert: comparisonContext.rank(.mert),
            expanded: outputs, holdout: baseline[vibe.rawValue],
            mertCandidates: candidateAnalyses.filter { !$0.embedding.isEmpty }.count,
            featureCandidates: candidateAnalyses.filter { $0.descriptorCount > 0 || $0.lyricEmbedding?.isEmpty == false }.count,
            contributionCounts: Dictionary(grouping: counts, by: { $0 }).mapValues(\.count),
            holdoutByVibe: baseline, diversityByVibe: diversity,
            featureAblationByVibe: ablations, featureCandidatesBySource: Dictionary(uniqueKeysWithValues:
                sourceCounts.map { ($0.0.rawValue, $0.1) }),
            featureAblationScope: "Retrospective replay with the current audio index and preferences learned only before each evaluation window.",
            baselineDescription: "Current Pulse queue rules without Intelligence features. Comparison queues share the mode and omit mood customization.",
            customized: mood == nil ? nil : rank(.expanded))
    }
}

/// ITU-R BS.1770-5 integrated programme loudness for mono or stereo PCM.
/// K weights operate at the decoded sample rate, before any mono downmix.
/// Accumulated 100 ms energy blocks and filter delays survive a checkpoint.
struct IntegratedLoudness: Codable {
    static let descriptorID = "integrated_lufs"
    static let source = "DSP / ITU-R BS.1770-5"
    static let layoutRevision = 5

    static func speakerGain(azimuth: Double, elevation: Double) -> Double? {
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

    let sampleRate: Double
    let channels: Int
    private let hop: Int
    private var left: Channel
    private var right: Channel
    private var surround: [Channel]?
    private var surroundGains: [Double]?
    private var pendingEnergy = 0.0
    private var blocks: [Double] = []
    private(set) var frames = 0

    init?(rate: Double, channels: Int, surroundGains: [Double]? = nil) {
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

    mutating func consume(_ first: Float, _ second: Float = 0) {
        pendingEnergy += left.energy(first)
        if channels == 2 { pendingEnergy += right.energy(second) }
        finishFrame()
    }

    mutating func consumeSurround(sample: (Int) -> Float) {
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

    func integrated() -> Float? {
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
struct TruePeakMeter: Codable {
    static let descriptorID = "true_peak_dbtp"
    // The Annex 2 interpolator operates on normalized sample times. Its
    // filter coefficients do not depend on the input PCM sample rate.
    static let rateRevision = 2
    static let source = "DSP / ITU-R BS.1770-5 Annex 2"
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
    private(set) var frames = 0

    init?(rate: Double, channels: Int) {
        guard rate.isFinite, (8_000...384_000).contains(rate), (1...32).contains(channels) else { return nil }
        tails = Array(repeating: Array(repeating: 0, count: 11), count: channels)
    }

    mutating func consume(channel: Int, samples: UnsafeBufferPointer<Float>) {
        guard !samples.isEmpty, tails.indices.contains(channel) else { return }
        let block = tails[channel] + samples.map { $0.isFinite ? $0 : 0 }
        tails[channel] = Array(block.suffix(11))
        if channel == 0 { frames += samples.count }
        peak = max(peak, Self.peak(block, count: samples.count))
    }

    func integrated() -> Float? {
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
