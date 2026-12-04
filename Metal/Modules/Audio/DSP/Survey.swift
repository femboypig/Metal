#if canImport(Core)
import Core
#endif
import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

package struct MusicDescriptor: Codable {
    package init(
        id: String, value: Float, source: String, confidence: Float? = nil
    ) {
        self.id = id
        self.value = value
        self.source = source
        self.confidence = confidence
    }

    package let id: String
    package let value: Float
    package let source: String
    package var confidence: Float?
}

package struct MusicSection: Codable {
    package init(
        start: Double, end: Double, boundaryStrength: Float? = nil, repeatedSection: Int? = nil,
        descriptors: [MusicDescriptor], embedding: [Float]? = nil, boundarySource: String? = nil
    ) {
        self.start = start
        self.end = end
        self.boundaryStrength = boundaryStrength
        self.repeatedSection = repeatedSection
        self.descriptors = descriptors
        self.embedding = embedding
        self.boundarySource = boundarySource
    }

    package let start: Double
    package let end: Double
    package let boundaryStrength: Float?
    package let repeatedSection: Int?
    package let descriptors: [MusicDescriptor]
    package var embedding: [Float]?
    package var boundarySource: String?
}

package struct MusicSlice: Codable {
    package init(
        start: Double, end: Double, values: [Float], onset: [Float]
    ) {
        self.start = start
        self.end = end
        self.values = values
        self.onset = onset
    }

    package let start: Double
    package let end: Double
    package let values: [Float]
    package let onset: [Float]
}

package struct MusicSurvey: Codable {
    package init(
        slices: [MusicSlice] = [], descriptors: [MusicDescriptor] = [],
        sections: [MusicSection] = [], beatTimes: [Double] = [], chords: [String?] = [],
        key: String? = nil, keyConfidence: Float? = nil, loudness: IntegratedLoudness? = nil,
        loudnessComplete: Bool? = nil, truePeak: TruePeakMeter? = nil,
        truePeakComplete: Bool? = nil, truePeakRateRevision: Int? = nil,
        loudnessLayoutChecked: Bool? = nil, loudnessLayoutRevision: Int? = nil,
        dspComplete: Bool? = nil, rhythmRevision: Int? = nil,
        transcription: TranscribedMusic? = nil, soundSources: MusicSourceTimeline? = nil,
        vocal: VocalAnalysis? = nil
    ) {
        self.slices = slices
        self.descriptors = descriptors
        self.sections = sections
        self.beatTimes = beatTimes
        self.chords = chords
        self.key = key
        self.keyConfidence = keyConfidence
        self.loudness = loudness
        self.loudnessComplete = loudnessComplete
        self.truePeak = truePeak
        self.truePeakComplete = truePeakComplete
        self.truePeakRateRevision = truePeakRateRevision
        self.loudnessLayoutChecked = loudnessLayoutChecked
        self.loudnessLayoutRevision = loudnessLayoutRevision
        self.dspComplete = dspComplete
        self.rhythmRevision = rhythmRevision
        self.transcription = transcription
        self.soundSources = soundSources
        self.vocal = vocal
    }

    package var slices: [MusicSlice] = []
    package var descriptors: [MusicDescriptor] = []
    package var sections: [MusicSection] = []
    package var beatTimes: [Double] = []
    package var chords: [String?] = []
    package var key: String?
    package var keyConfidence: Float?
    package var loudness: IntegratedLoudness?
    package var loudnessComplete: Bool?
    package var truePeak: TruePeakMeter?
    package var truePeakComplete: Bool?
    package var truePeakRateRevision: Int?
    package var loudnessLayoutChecked: Bool?
    package var loudnessLayoutRevision: Int?
    package var dspComplete: Bool?
    package var rhythmRevision: Int?
    package var transcription: TranscribedMusic?
    package var soundSources: MusicSourceTimeline?
    package var vocal: VocalAnalysis?
    package var coveredUntil: Double { slices.last?.end ?? 0 }
}

/// Features describe the signal. None of these measurements imply a genre,
/// instrument, editing operation, or named musical section.
package enum MusicDSP {
    package static let bands = [60.0, 120, 250, 500, 1000, 2000, 4000, 8000]
    package static let notes = ["C", "C#","D","D#","E","F","F#","G","G#","A","A#","B"]
    package static let spectralNames = ["centroid_hz", "bandwidth_hz", "rolloff_85_hz", "rolloff_95_hz",
        "flatness", "spectral_flux", "spectral_entropy"]
    package static let frameNames = spectralNames
        + (0...8).map { "band_\($0)_energy_fraction" }
        + (0..<6).map { "contrast_band_\($0)_db" }
        + (1...13).map { "mfcc_\($0)" }
        + notes.map { "chroma_\($0)" }
    package static let signalNames = ["rms_dbfs", "peak_dbfs", "crest_db", "clip_candidate_fraction",
        "zero_crossing_fraction", "stereo_side_energy", "onset_strength", "rms_range_p90_p10_db"]
    package static let rhythmRevision = 4
    package static let syncopationID = "binary_grid_syncopation"
    package static let upbeatRatioID = "beat_upbeat_ratio"
    package static let phaseNames = ["beat_aligned_onset_fraction", "half_beat_onset_fraction",
        "triplet_onset_fraction", "rhythmic_phase_entropy"]
    package static let rhythmNames = ["tempo_bpm", "pulse_periodicity", "onsets_per_second", "tempo_stability", "local_tempo_range_bpm"]
        + phaseNames + [syncopationID, upbeatRatioID]
    package static let descriptorIDs = signalNames + frameNames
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

    package static func slice(samples: [Float], start: Double, stereo: Float?) -> MusicSlice? {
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

    package static func descriptors(_ slices: ArraySlice<MusicSlice>, variation: Bool) -> [MusicDescriptor] {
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

    package static func pulse(_ envelope: [Float]) -> (bpm: Float, strength: Float, period: Double)? {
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

    package static func onsetEnvelope(_ slices: [MusicSlice]) -> [Float] {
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

    package static func rhythmGrid(_ envelope: [Float], onsets: [Int], period: Double) -> (beats: [Double], features: [Float])? {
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
    package static func binaryGridSyncopation(beats: [Double], onsets: [Int]) -> Float? {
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
    package static func beatUpbeatRatio(beats: [Double], onsets: [Int]) -> Float? {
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
        return Vectors.unit(x)
    }

    package static func complete(_ survey: inout MusicSurvey, neural: [Segment] = []) {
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
                let a = Vectors.unit(chroma(pair.0))
                let b = Vectors.unit(chroma(pair.1))
                return a.isEmpty || b.isEmpty ? nil : 1 - Vectors.dot(a, b)
            }
            if !changes.isEmpty { add("chroma_change", changes.reduce(0, +) / Float(changes.count)) }
        }
        let major: [Float] = [6.35,2.23,3.48,2.33,4.38,4.09,2.52,5.19,2.39,3.66,2.29,2.88]
        let minor: [Float] = [6.33,2.68,3.52,5.38,2.6,3.53,2.54,4.75,3.98,2.69,3.34,3.17]
        func centered(_ values: [Float]) -> [Float] {
            let mean = values.reduce(0, +) / 12
            return Vectors.unit(values.map { $0 - mean })
        }
        let observed = centered(whole)
        var keys: [(String, Float)] = []
        for (mode, template) in [("major", major), ("minor", minor)] {
            let reference = centered(template)
            for pitch in 0..<12 {
                let rotated = (0..<12).map { reference[($0 - pitch + 12) % 12] }
                keys.append(("\(notes[pitch]) \(mode)", Vectors.dot(observed, rotated)))
            }
        }
        keys.sort { $0.1 > $1.1 }
        if keys[0].1 >= 0.50, keys[0].1 - keys[1].1 >= 0.025 {
            survey.key = keys[0].0
            survey.keyConfidence = keys[0].1 - keys[1].1
        }
        survey.chords = slices.map { slice in
            let features = Vectors.unit(chroma(slice))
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

    private static func sections(_ slices: [MusicSlice], neural: [Segment]) -> [MusicSection] {
        func embedding(start: Double, end: Double) -> [Float] {
            guard !neural.isEmpty else { return [] }
            var sum = Array(repeating: Float(0), count: 1536)
            var found = false
            for vector in neural where (start..<end).contains((vector.start + vector.end) / 2)
                && vector.embedding.count == sum.count {
                found = true
                for i in sum.indices { sum[i] += vector.embedding[i] }
            }
            return found ? Vectors.unit(sum) : []
        }
        let chromas = slices.map { Vectors.unit(chroma($0)) }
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
            let chromaDistance = a.isEmpty || b.isEmpty ? 0 : 1 - Vectors.dot(a, b)
            let meanSquare = zip(texture[left], texture[right]).reduce(Float(0)) {
                $0 + ($1.0 - $1.1) * ($1.0 - $1.1)
            } / Float(indices.count)
            let acoustic = 0.5 * chromaDistance + 0.5 * (1 - exp(-0.4 * meanSquare))
            if !neuralVectors.isEmpty, !neuralVectors[left].isEmpty, !neuralVectors[right].isEmpty {
                return acoustic * 0.78 + (1 - Vectors.dot(neuralVectors[left], neuralVectors[right])) * 0.22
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
                guard $0 < prior.count - 1, Vectors.dot(prior[$0], feature) > 0.94 else { return false }
                return sectionEmbedding.isEmpty || priorEmbeddings[$0].isEmpty
                    || Vectors.dot(priorEmbeddings[$0], sectionEmbedding) > 0.82
            }
                .max { Vectors.dot(prior[$0], feature) < Vectors.dot(prior[$1], feature) }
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

package enum MusicMoodDynamics {
    package static let suffix = "_temporal_sd"

    package static func summarize(_ segments: [Segment], labels: [String]) -> [MusicDescriptor] {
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

package struct MusicTagManifest: Codable {
    package struct TagMetric: Codable {
        package let label: String
        package let validation: [String: Double]
        package let test: [String: Double]?
        package var validationThreshold: Double?
        package var architecture: String?
        package var architecturesCompared: [String: [String: Double]]?
        package var calibration: [String: Double]?
        package var previousProbeOnSameTest: [String: Double]?
        package var originalRevision: String?
        package var trainingTracks: Int?
        package var trainingAnnotations: String?
        package var evaluationSplit: String?
        package var independentTest: [String: Double]?
        package var scoreSource: String?
    }
    package struct Emotion: Codable {
        package struct Metric: Codable {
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
        package let dataset: String
        package let revision: String
        package let tracks: Int
        package let evaluation: String
        package let source: String
        package let metrics: [Metric]
        package var splitCounts: [String: Int]?
        package var artistMetadataCount: Int?
        package var windowsPerRecording: Int?
    }
    package var temporalEmotionLabels: [String] {
        emotion?.metrics.filter { ($0.holdout?["withinRecording"]?["pearson"] ?? 0) >= 0.20 }.map(\.label) ?? []
    }
    package var descriptorIDs: [String] {
        labels + (supplementalProbes?.map(\.label) ?? []) + (emotion?.metrics.map(\.label) ?? [])
            + temporalEmotionLabels.map { $0 + MusicMoodDynamics.suffix }
    }
    package var classificationThresholds: [String: Double] {
        Dictionary((metrics + (supplementalProbes ?? [])).compactMap { row -> (String, Double)? in
            guard let threshold = row.validationThreshold,
                  threshold > 0, threshold < 1 else { return nil }
            return (row.label, threshold)
        }, uniquingKeysWith: { first, _ in first })
    }
    package var customizationThresholds: [String: Double] {
        let moodIDs = Set(PulseMood.allCases.map(\.descriptorID))
        return classificationThresholds.filter { moodIDs.contains($0.key) }
    }
    package var emotion: Emotion?
    package let revision: String
    package let dataset: String
    package let labels: [String]
    package let metrics: [TagMetric]
    package let trackCounts: [String: Int]
    package var artistMapping: String?
    package var splitPolicy: String?
    package var artistCounts: [String: Int]?
    package var supplementalRevision: String?
    package var supplementalProbes: [TagMetric]?
}

package struct SupplementalMusicWeights: Decodable {
    package struct Probe: Decodable {
        let weights: [Float]
        let bias: Float
    }

    package let supplementalWeights: [String: Probe]

    package func classify(_ embedding: [Float], using rows: [MusicTagManifest.TagMetric]) -> [MusicDescriptor] {
        guard embedding.count == 1536 else { return [] }
        return rows.compactMap { row in
            guard let probe = supplementalWeights[row.label], probe.weights.count == embedding.count else { return nil }
            let logit = Vectors.dot(probe.weights, embedding) + probe.bias
            guard logit.isFinite else { return nil }
            let score: Float = 1 / (1 + exp(-max(-24, min(24, logit))))
            return MusicDescriptor(id: row.label, value: score, source: row.scoreSource ?? "MTG-Jamendo / MERT",
                confidence: row.validation["AUROC"].map {
                    Float(max(0, 2 * min($0, row.test?["AUROC"] ?? $0) - 1))
                })
        }
    }
}
