import Foundation

@main
enum MusicAnalysisChecks {
    static func main() throws {
        let ids = MusicDSP.descriptorIDs
        guard ids.count == 91, Set(ids).count == ids.count else { fatalError("Descriptor catalog mismatch: \(ids.count)") }

        let valence = "mood/theme---valence"
        let samples = (0..<6).map { i in
            IntelligenceSegment(start: Double(i * 3), end: Double(i * 3 + 3), embedding: [],
                rmsDBFS: -12, peakDBFS: -2, zeroCrossingRate: 0.01, crestFactorDB: 10,
                tags: [MusicDescriptor(id: valence, value: i.isMultiple(of: 2) ? 1 : -1, source: "fixture")])
        }
        let peakSamples = (0..<48_000).map { i in
            let ramp = min(1, Double(min(i, 47_999 - i)) / 500)
            return Float(ramp * 0.8 * sin(Double(i % 4) * .pi / 2 + .pi / 4))
        }
        var truePeak = TruePeakMeter(rate: 48_000, channels: 1)!
        var whole = truePeak
        peakSamples.withUnsafeBufferPointer { whole.consume(channel: 0, samples: $0) }
        let split = 17_979
        peakSamples.withUnsafeBufferPointer {
            truePeak.consume(channel: 0, samples: UnsafeBufferPointer(rebasing: $0[..<split]))
        }
        truePeak = try PropertyListDecoder().decode(TruePeakMeter.self, from: PropertyListEncoder().encode(truePeak))
        peakSamples.withUnsafeBufferPointer {
            truePeak.consume(channel: 0, samples: UnsafeBufferPointer(rebasing: $0[split...]))
        }
        guard let peak = truePeak.integrated(), abs(Double(peak) - 20 * log10(0.8)) < 0.3,
              let wholePeak = whole.integrated(), abs(peak - wholePeak) < 0.0001,
              truePeak.frames == peakSamples.count else {
            fatalError("True peak checkpoint parity or intersample sine level is incorrect")
        }
        for rate in [8_000.0, 22_050, 32_000, 352_800, 384_000] {
            var meter = TruePeakMeter(rate: rate, channels: 1)!
            peakSamples.withUnsafeBufferPointer { meter.consume(channel: 0, samples: $0) }
            precondition(abs((meter.integrated() ?? -100) - peak) < 0.0001)
        }
        precondition(TruePeakMeter(rate: 7_999, channels: 1) == nil)
        precondition(TruePeakMeter(rate: 48_000, channels: 33) == nil)
        var twelveChannels = TruePeakMeter(rate: 48_000, channels: 12)!
        let zeroPeak = Array(repeating: Float(0), count: peakSamples.count)
        zeroPeak.withUnsafeBufferPointer { twelveChannels.consume(channel: 0, samples: $0) }
        peakSamples.withUnsafeBufferPointer { twelveChannels.consume(channel: 11, samples: $0) }
        precondition(abs((twelveChannels.integrated() ?? -100) - peak) < 0.0001)
        let syncBeats = (0..<13).map { Double($0) * 0.5 }
        let straightOnsets = (0..<13).map { $0 * 25 }
        let anticipations = [0, 12, 50, 62, 100, 112, 150, 162, 200, 212, 250, 262, 300]
        let misplaced = (0..<12).map { $0 * 25 + 3 }
        precondition(MusicDSP.binaryGridSyncopation(beats: syncBeats, onsets: straightOnsets) == 0)
        precondition(MusicDSP.binaryGridSyncopation(beats: syncBeats, onsets: anticipations) == 0.25)
        precondition(MusicDSP.binaryGridSyncopation(beats: syncBeats, onsets: misplaced) == nil)
        let upbeatBeats = (0...12).map(Double.init)
        let beatOnsets = (0...12).map { $0 * 50 }
        let straightUpbeats = beatOnsets + (0..<12).map { $0 * 50 + 25 }
        let swungUpbeats = beatOnsets + (0..<12).map { $0 * 50 + 33 }
        precondition(MusicDSP.beatUpbeatRatio(beats: upbeatBeats, onsets: straightUpbeats) == 1)
        precondition(abs((MusicDSP.beatUpbeatRatio(beats: upbeatBeats, onsets: swungUpbeats) ?? 0) - 1.94) < 0.02)
        precondition(MusicDSP.beatUpbeatRatio(beats: upbeatBeats, onsets: beatOnsets) == nil)
        var surround = IntegratedLoudness(rate: 48_000, channels: 6, surroundGains: [1, 1, 1, 0, 1.41, 1.41])!
        for i in 0..<96_000 {
            let time = Double(i) / 48_000
            surround.consumeSurround { channel in
                if channel == 3 { return Float(0.8 * sin(2 * .pi * 80 * time)) }
                if channel == 4 { return Float(0.1 * sin(2 * .pi * 997 * time)) }
                return 0
            }
        }
        guard let level = surround.integrated(), abs(level - -21.5) < 0.15 else {
            fatalError("5.1 K-weighted programme loudness disagrees with FFmpeg")
        }
        let gains71: [Double] = [1, 1, 1, 0, 1.41, 1.41, 1, 1]
        var sides = IntegratedLoudness(rate: 48_000, channels: 8, surroundGains: gains71)!
        var rears = sides
        for i in 0..<48_000 {
            let tone = Float(0.1 * sin(2 * .pi * 997 * Double(i) / 48_000))
            sides.consumeSurround { $0 == 4 ? tone : 0 }
            rears.consumeSurround { $0 == 6 ? tone : 0 }
        }
        precondition(abs((sides.integrated()! - rears.integrated()!) - Float(10 * log10(1.41))) < 0.001)
        let spread = MusicMoodDynamics.summarize(samples, labels: [valence])
        precondition(spread.count == 1 && abs(spread[0].value - 1) < 1e-5)
        precondition(MusicMoodDynamics.summarize(Array(samples.prefix(4)), labels: [valence]).isEmpty)
        let period = 3000.0 / 123
        var clickEnvelope = Array(repeating: Float(0), count: 9_000)
        let beatPositions = stride(from: 0.0, to: Double(clickEnvelope.count), by: period)
        for beat in beatPositions {
            let index = Int(beat.rounded())
            if index < clickEnvelope.count { clickEnvelope[index] = 1 }
        }
        let pulse = MusicDSP.pulse(clickEnvelope)
        precondition(abs((pulse?.bpm ?? 0) - 123) < 0.7)
        let withOffbeats = clickEnvelope.indices.filter { clickEnvelope[$0] > 0 }
        let grid = MusicDSP.rhythmGrid(clickEnvelope, onsets: withOffbeats, period: period)
        precondition(grid?.features[0] == 1 && grid?.features[1] == 0)
        let sparse = [MusicSlice(start: 0, end: 2.98, values: [], onset: [0, 1]),
            MusicSlice(start: 3, end: 6, values: [], onset: [1, 0])]
        let aligned = MusicDSP.onsetEnvelope(sparse)
        precondition(aligned.count == 300 && aligned[1] == 1 && aligned[2] == 0 && aligned[150] == 1)
        // Same four-second fixtures measured with FFmpeg's ebur128 filter.
        for (rate, channels, reference) in [(48_000.0, 1, -15.4), (44_100.0, 2, -12.4)] {
            var meter = IntegratedLoudness(rate: rate, channels: channels)!
            for i in 0..<Int(4 * rate) {
                let t = Double(i) / rate
                let level = t < 2 ? 0.25 : 0.0025
                let value = Float(level * sin(2 * .pi * 997 * t))
                meter.consume(value, value)
                if i == Int(rate * 1.25) {
                    let checkpoint = try PropertyListEncoder().encode(meter)
                    meter = try PropertyListDecoder().decode(IntegratedLoudness.self, from: checkpoint)
                }
            }
            guard let lufs = meter.integrated(), abs(Double(lufs) - reference) < 0.15 else {
                fatalError("BS.1770 loudness mismatch against FFmpeg: \(String(describing: meter.integrated()))")
            }
        }
        let click: [Float] = (0..<500).map { $0 % 25 == 3 ? 1 : 0 }
        guard let pulse = MusicDSP.pulse(click), abs(pulse.bpm - 120) <= 0.08 else {
            fatalError("Expected a stable 120 BPM pulse")
        }
        let slow: [Float] = (0..<500).map { $0 % 40 == 3 ? 1 : 0 }
        guard abs((MusicDSP.pulse(slow)?.bpm ?? 0) - 75) <= 0.08 else { fatalError("A slow pulse without a subdivision must not double") }
        let accents: [Float] = (0..<500).map { $0 % 50 == 3 ? 1 : $0 % 50 == 28 ? 0.55 : 0 }
        guard abs((MusicDSP.pulse(accents)?.bpm ?? 0) - 120) <= 0.08 else { fatalError("Expected the confirmed subdivision") }
        guard MusicDSP.pulse(Array(repeating: 0, count: 500)) == nil else { fatalError("Silence has no tempo") }

        func chord(frequencies: [Double], start: Double) -> MusicSlice {
            let samples: [Float] = (0..<72_000).map { i in
                let t = Double(i) / 24_000
                let envelope = 0.5 + 0.3 * exp(-15 * t.truncatingRemainder(dividingBy: 0.5))
                return Float(envelope * frequencies.reduce(0.0) { $0 + sin(2 * .pi * $1 * t) } / Double(frequencies.count))
            }
            return MusicDSP.slice(samples: samples, start: start, stereo: nil)!
        }
        let first = chord(frequencies: [261.626, 329.628, 391.995], start: 0)
        let second = chord(frequencies: [369.994, 466.164, 554.365], start: 0)
        var survey = MusicSurvey()
        survey.slices = (0..<10).map { i in
            let source = i < 5 ? first : second
            return MusicSlice(start: Double(i * 3), end: Double((i + 1) * 3),
                values: source.values, onset: source.onset)
        }
        MusicDSP.complete(&survey)
        guard survey.coveredUntil == 30,
              survey.sections.contains(where: { abs($0.start - 15) <= 3 && $0.boundaryStrength != nil }),
              survey.sections.first?.start == 0, survey.sections.last?.end == 30 else {
            fatalError("DSP did not recover the known transition: \(survey.sections.map(\.start))")
        }
        guard survey.chords.first! == "C", survey.chords.last! == "F#" else {
            fatalError("Expected C and F# triads: \(survey.chords)")
        }
        guard survey.descriptors.contains(where: { $0.id == "mfcc_13_temporal_sd" }),
              !survey.descriptors.contains(where: { $0.id == "stereo_side_energy" }) else {
            fatalError("Availability and temporal descriptors are incorrect")
        }

        let warm = [MusicDescriptor(id: "centroid_hz", value: 400, source: "DSP")]
        let bright = [MusicDescriptor(id: "centroid_hz", value: 4000, source: "DSP")]
        var profile = MetalIntelligence.Profile()
        for _ in 0..<6 {
            profile.musicTaste.observe(warm, reward: 1, currentSession: true)
            profile.musicTaste.observe(bright, reward: -0.7, currentSession: false)
        }
        let fit = profile.musicTaste.contributions(warm)
        let reject = profile.musicTaste.contributions(bright)
        guard fit["acoustic"]! > 0.8, reject["acoustic"]! < -0.5 else { fatalError("DSP taste cannot distinguish the examples") }
        var a = MusicSurvey(), b = MusicSurvey()
        a.descriptors = warm
        b.descriptors = bright
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let common = [Float(1), 0, 0]
        let catalog = [
            "warm": IntelligenceAnalysis(revision: IntelligenceAnalysis.revision, size: 1, modified: date,
                embedding: common, segments: [], survey: a),
            "bright": IntelligenceAnalysis(revision: IntelligenceAnalysis.revision, size: 1, modified: date,
                embedding: common, segments: [], survey: b)
        ]
        let vibe = AudioVibeProfile(bpm: 100, energy: 0.5, brightness: 0.5, dynamics: 0.5)
        let candidates = ["bright", "warm"].map { id in
            DailyMixCandidate(id: id, artist: id, duration: 30, taste: 0.7, isUnheard: true,
                lastPlayedAt: nil, vibe: vibe)
        }
        var changed = false
        for seed in 0..<16 {
            let context = IntelligenceRankingContext(candidates: candidates, profile: profile,
                analyses: catalog, vibe: .forYou, now: date.timeIntervalSince1970,
                previous: nil, recent: [], reserved: [], upcoming: [], seed: UInt64(seed))
            let comparison = context.comparison()
            guard comparison.expanded.first?.trackID == "warm" else { fatalError("DSP fit did not affect the actual queue") }
            changed = changed || comparison.mert.first?.trackID == "bright"
            for item in comparison.expanded {
                guard abs(item.score - item.contributions.values.reduce(0, +)) < 1e-8 else {
                    fatalError("Trace does not add up to the actual score")
                }
            }
        }
        guard changed else { fatalError("Test did not distinguish pre/post ranking") }

        let checkpoint = try PropertyListEncoder().encode(survey)
        let resumed = try PropertyListDecoder().decode(MusicSurvey.self, from: checkpoint)
        guard resumed.slices.count == 10, resumed.slices[0].values[5].isNaN else {
            fatalError("Checkpoint must preserve unavailable per-window stereo data")
        }
        let data = try PropertyListEncoder().encode(catalog["warm"]!)
        let restored = try PropertyListDecoder().decode(IntelligenceAnalysis.self, from: data)
        guard restored.acousticDescriptors.first?.value == 400 else { fatalError("New index data did not round-trip") }
        let legacy: [String: Any] = ["revision": IntelligenceAnalysis.revision, "size": 4,
            "modified": Date(), "embedding": [1, 0, 0], "segments": []]
        let old = try PropertyListSerialization.data(fromPropertyList: legacy, format: .binary, options: 0)
        let migrated = try PropertyListDecoder().decode(IntelligenceAnalysis.self, from: old)
        guard migrated.survey == nil, migrated.embedding == common else { fatalError("Legacy embeddings lost on migration") }

        print("Music DSP: \(ids.count) descriptor definitions, tempo, chords, boundary, storage migration and A/B ranking passed")
    }
}
