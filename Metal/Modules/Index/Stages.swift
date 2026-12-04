#if SWIFT_PACKAGE
import Audio
#endif
#if canImport(Core)
import Core
#endif
import AVFoundation
import CoreML
import CryptoKit
import os

extension Worker {
    func advanceVocal(_ file: AVAudioFile, duration: Double, survey: inout MusicSurvey,
                              timeline: MusicSourceTimeline, manifest: MusicSourceManifest, separator: VocalSeparator) {
        guard #available(iOS 16, *),
              let label = manifest.labels.firstIndex(where: { $0.name == "voice" }) else {
            vocalUnavailable = true
            diagnostics.vocalStatus = "A compatible on-device vocal classifier is unavailable"
            return
        }
        var state = survey.vocal.flatMap { $0.revision == VocalAnalysis.revision ? $0 : nil } ?? VocalAnalysis()
        guard (1...2).contains(file.processingFormat.channelCount) else {
            state.cursor = duration
            survey.vocal = state
            diagnostics.vocalStatus = "Vocal separation accepts mono and stereo PCM"
            return
        }
        let analysisLength = Double(VocalSeparator.samples) / VocalSeparator.sampleRate
        let threshold = manifest.labels[label].threshold
        for _ in 0..<(environment().0 == .serious ? 1 : 3) where canAnalyze && state.cursor < duration - 0.0001 {
            let lower = state.cursor
            let upper = min(duration, lower + 12)
            let candidates = timeline.frames.filter { frame in
                frame.start >= lower && frame.start < upper && frame.activations.indices.contains(label)
            }
            guard let selected = candidates.max(by: { $0.activations[label] < $1.activations[label] }),
                  selected.activations[label] >= threshold else {
                state.cursor = upper
                continue
            }
            let center = (selected.start + selected.end) / 2
            let start = min(max(0, duration - analysisLength), max(0, center - analysisLength / 2))
            guard !state.windows.contains(where: { abs(($0.start - Double(VocalSeparator.fftSize / 2) / VocalSeparator.sampleRate) - start) < 0.1 })
            else {
                state.cursor = upper
                continue
            }
            let pcm: [[Float]]
            do {
                pcm = try VocalSeparator.decodeStereo(file, start: start)
            } catch {
                diagnostics.vocalStatus = "PCM unavailable for vocal separation: " + error.localizedDescription
                break
            }
            do {
                let began = ProcessInfo.processInfo.systemUptime
                if let value = try vocalCalls.run { try separator.estimate(pcm, start: start) } {
                    state.windows.append(value)
                }
                var windowTimes = diagnostics.vocalWindowSeconds ?? []
                windowTimes.append(ProcessInfo.processInfo.systemUptime - began)
                if windowTimes.count > 512 { windowTimes.removeFirst(128) }
                diagnostics.vocalWindowSeconds = windowTimes
                if let value = separator.lastPredictionSeconds {
                    var modelTimes = diagnostics.vocalInferenceSeconds ?? []
                    modelTimes.append(value)
                    if modelTimes.count > 512 { modelTimes.removeFirst(128) }
                    diagnostics.vocalInferenceSeconds = modelTimes
                }
                diagnostics.vocalStatus = "Inference completed"
                state.cursor = upper
                break
            } catch {
                vocalUnavailable = true
                diagnostics.vocalStatus = "Inference failed: " + error.localizedDescription
                break
            }
        }
        if state.cursor >= duration, state.windows.isEmpty, !vocalUnavailable {
            diagnostics.vocalStatus = "No qualifying vocal window"
        }
        survey.vocal = state
    }

    func advanceSources(_ file: AVAudioFile, duration: Double, survey: inout MusicSurvey,
                                classifier: MusicSourceModel, manifest: MusicSourceManifest) {
        guard #available(iOS 16, *) else {
            sourceUnavailable = true
            diagnostics.soundSourceStatus = "Requires iOS 16"
            return
        }
        var state = survey.soundSources.flatMap { $0.revision == manifest.revision ? $0 : nil }
            ?? MusicSourceTimeline(revision: manifest.revision)
        let count = environment().0 == .serious ? 1 : (playbackID == nil ? 6 : 2)
        for _ in 0..<count where canAnalyze && state.cursor < duration - 0.0001 {
            let from = state.cursor
            let to = min(duration, from + MusicSourceModel.seconds)
            let wave: [Float]
            do {
                wave = try Decode.window(file, start: from, sampleRate: MusicSourceModel.sampleRate,
                    sampleCount: MusicSourceModel.samples).samples
            } catch {
                diagnostics.soundSourceStatus = "PCM window unavailable: " + error.localizedDescription
                state.cursor = to
                continue
            }
            do {
                try autoreleasepool {
                    guard wave.count >= 4_000 else { return }
                    let started = ProcessInfo.processInfo.systemUptime
                    let activations = try sourceCalls.run { try classifier.predict(wave, labels: manifest.labels) }
                    let elapsed = ProcessInfo.processInfo.systemUptime - started
                    state.frames.append(.init(start: from, end: min(to, from + Double(wave.count) / MusicSourceModel.sampleRate),
                                               activations: activations))
                    var measurements = diagnostics.soundSourceInferenceSeconds ?? []
                    measurements.append(elapsed)
                    if measurements.count > 512 { measurements.removeFirst(128) }
                    diagnostics.soundSourceInferenceSeconds = measurements
                    diagnostics.soundSourceStatus = "Inference completed"
                }
            } catch {
                sourceUnavailable = true
                diagnostics.soundSourceStatus = "Inference failed: " + error.localizedDescription
                break
            }
            state.cursor = to
        }
        survey.soundSources = state
    }

    func advancePitch(_ file: AVAudioFile, duration: Double, survey: inout MusicSurvey, modelURL: URL) {
        var state = survey.transcription.flatMap { $0.revision == TranscribedMusic.revision ? $0 : nil } ?? TranscribedMusic()
        let sampleCount = Int((duration * MusicNoteDecoder.sampleRate).rounded(.down))
        let count = environment().0 == .serious ? 1 : (playbackID == nil ? 4 : 2)
        for _ in 0..<count where canAnalyze && state.checkpoint < sampleCount {
            do {
                try autoreleasepool {
                    if pitchModel == nil {
                        pitchModel = try pitchCalls.run(timeout: 45) {
                            let config = MLModelConfiguration()
                            config.computeUnits = .cpuOnly
                            return try MLModel(contentsOf: modelURL, configuration: config)
                        }
                    }
                    guard let pitchModel else { throw CocoaError(.fileNoSuchFile) }
                    let origin = state.checkpoint - MusicNoteDecoder.context
                    let decoded = try Decode.window(file, start: Double(max(0, origin)) / MusicNoteDecoder.sampleRate,
                        sampleRate: MusicNoteDecoder.sampleRate, sampleCount: MusicNoteDecoder.samplesPerWindow - max(0, -origin))
                    var samples = Array(repeating: Float(0), count: max(0, -origin)) + decoded.samples
                    samples += Array(repeating: 0, count: MusicNoteDecoder.samplesPerWindow - samples.count)
                    let start = ProcessInfo.processInfo.systemUptime
                    let input = samples
                    let (notes, attacks) = try pitchCalls.run { try Self.pitchActivations(input, using: pitchModel) }
                    let elapsed = ProcessInfo.processInfo.systemUptime - start
                    var times = diagnostics.pitchInferenceSeconds ?? []
                    times.append(elapsed)
                    if times.count > 512 { times.removeFirst(128) }
                    diagnostics.pitchInferenceSeconds = times
                    diagnostics.pitchStatus = "Inference completed"
                    let end = min(sampleCount, state.checkpoint + MusicNoteDecoder.windowAdvance)
                    state.append(MusicNoteDecoder.decode(activations: notes, onsets: attacks,
                        start: state.checkpoint, end: end), through: end)
                }
            } catch {
                pitchUnavailable = true
                diagnostics.pitchStatus = "Inference failed: " + error.localizedDescription
                break
            }
        }
        survey.transcription = state
    }

    static func pitchActivations(_ samples: [Float], using model: MLModel) throws -> ([Float], [Float]) {
        guard samples.count == MusicNoteDecoder.samplesPerWindow else { throw CocoaError(.fileReadCorruptFile) }
        let tensor = try MLMultiArray(shape: [1, NSNumber(value: samples.count), 1], dataType: .float32)
        let destination = tensor.dataPointer.bindMemory(to: Float.self, capacity: samples.count)
        samples.withUnsafeBufferPointer { source in
            if let pointer = source.baseAddress { destination.update(from: pointer, count: source.count) }
        }
        let input = try MLDictionaryFeatureProvider(dictionary: ["input_2": MLFeatureValue(multiArray: tensor)])
        let outputs = try model.prediction(from: input)
        func matrix(_ name: String) throws -> [Float] {
            guard let value = outputs.featureValue(for: name)?.multiArrayValue,
                  value.shape.map({ $0.intValue }) == [1, MusicNoteDecoder.frameCount, MusicNoteDecoder.pitches] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return (0..<value.count).map { value[$0].floatValue }
        }
        return try (matrix("Identity_1"), matrix("Identity_2"))
    }

    func advanceLoudness(_ file: AVAudioFile, survey: inout MusicSurvey) throws {
        let format = file.processingFormat
        let channelCount = Int(format.channelCount)
        let gains = Self.surroundGains(format)
        if layoutNeedsCheck(survey) {
            if gains != nil && survey.loudness == nil { survey.loudnessComplete = false }
            survey.loudnessLayoutChecked = true
            survey.loudnessLayoutRevision = IntegratedLoudness.layoutRevision
        }
        var state = survey.loudness
        if survey.loudnessComplete != true, state == nil {
            state = IntegratedLoudness(rate: format.sampleRate, channels: channelCount, surroundGains: gains)
        }
        var peak = survey.truePeak
        if peakNeedsCheck(survey), peak == nil {
            peak = TruePeakMeter(rate: format.sampleRate, channels: channelCount)
            survey.truePeakComplete = false
        }
        survey.truePeakRateRevision = TruePeakMeter.rateRevision
        let loudnessStart = survey.loudnessComplete == true ? file.length : state.map { Int64($0.frames) } ?? file.length
        let peakStart = survey.truePeakComplete == true ? file.length : peak.map { Int64($0.frames) } ?? file.length
        let capacity = AVAudioFrameCount(min(format.sampleRate, 96_000, Double(384_000 / max(1, channelCount))))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity),
              let values = buffer.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
        file.framePosition = min(loudnessStart, peakStart, file.length)
        for _ in 0..<(environment().0 == .serious ? 2 : 12) where canAnalyze && file.framePosition < file.length {
            let origin = file.framePosition
            let count = min(Int64(capacity), file.length - file.framePosition)
            try file.read(into: buffer, frameCount: AVAudioFrameCount(count))
            guard buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
            let end = Int(buffer.frameLength)
            let loudnessOffset = Int(max(0, loudnessStart - origin))
            if loudnessOffset < end {
                for position in loudnessOffset..<end {
                    if channelCount <= 2 {
                        state?.consume(values[0][position], channelCount == 2 ? values[1][position] : 0)
                    } else {
                        state?.consumeSurround { values[$0][position] }
                    }
                }
            }
            let peakOffset = Int(max(0, peakStart - origin))
            if peakOffset < end {
                for channel in 0..<channelCount {
                    peak?.consume(channel: channel,
                        samples: UnsafeBufferPointer(start: values[channel] + peakOffset, count: end - peakOffset))
                }
            }
        }
        survey.loudness = state
        survey.truePeak = peak
        survey.loudnessComplete = state == nil || max(loudnessStart, file.framePosition) >= file.length
        survey.truePeakComplete = peak == nil || max(peakStart, file.framePosition) >= file.length
    }

    static func surroundGains(_ format: AVAudioFormat) -> [Double]? {
        guard let layout = format.channelLayout else { return nil }
        switch layout.layoutTag {
        case kAudioChannelLayoutTag_UseChannelDescriptions:
            let raw = layout.layout
            let count = Int(raw.pointee.mNumberChannelDescriptions)
            guard (1...32).contains(count), count == Int(format.channelCount),
                  let offset = MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions) else { return nil }
            let channels = UnsafeRawPointer(raw).advanced(by: offset).assumingMemoryBound(to: AudioChannelDescription.self)
            let gains = UnsafeBufferPointer(start: channels, count: count).compactMap(Self.positionedChannelGain)
            return gains.count == count && gains.contains { $0 > 0 } ? gains : nil
        // Core Audio PCM channel order, with BS.1770-5 position weights.
        case kAudioChannelLayoutTag_Atmos_5_1_2: return [1, 1, 1, 0, 1.41, 1.41, 1, 1]
        case kAudioChannelLayoutTag_Atmos_5_1_4: return [1, 1, 1, 0, 1.41, 1.41, 1, 1, 1, 1]
        case kAudioChannelLayoutTag_Atmos_7_1_2: return [1, 1, 1, 0, 1.41, 1.41, 1, 1, 1, 1]
        case kAudioChannelLayoutTag_Atmos_7_1_4: return [1, 1, 1, 0, 1.41, 1.41, 1, 1, 1, 1, 1, 1]
        case kAudioChannelLayoutTag_MPEG_3_0_A, kAudioChannelLayoutTag_MPEG_3_0_B: return [1, 1, 1]
        case kAudioChannelLayoutTag_MPEG_4_0_A: return [1, 1, 1, 1]
        case kAudioChannelLayoutTag_MPEG_5_0_A, kAudioChannelLayoutTag_AAC_5_0: return [1, 1, 1, 1.41, 1.41]
        case kAudioChannelLayoutTag_MPEG_5_0_B: return [1, 1, 1.41, 1.41, 1]
        case kAudioChannelLayoutTag_AAC_6_0: return [1, 1, 1, 1.41, 1.41, 1]
        case kAudioChannelLayoutTag_MPEG_6_1_A: return [1, 1, 1, 0, 1.41, 1.41, 1]
        case kAudioChannelLayoutTag_AAC_6_1: return [1, 1, 1, 1.41, 1.41, 1, 0]
        // Core Audio's four PCM orders for MPEG 5.1. In BS.1770,
        // surrounds carry a 1.41 power weight and LFE is excluded.
        case kAudioChannelLayoutTag_MPEG_5_1_A: return [1, 1, 1, 0, 1.41, 1.41]
        case kAudioChannelLayoutTag_MPEG_5_1_B: return [1, 1, 1.41, 1.41, 1, 0]
        case kAudioChannelLayoutTag_MPEG_5_1_C: return [1, 1, 1, 1.41, 1.41, 0]
        case kAudioChannelLayoutTag_MPEG_5_1_D: return [1, 1, 1, 1.41, 1.41, 0]
        // BS.1770-5 Table 5: ±90° sides carry 1.41, ±135° rears
        // carry 1.0, and the LFE channel is excluded.
        case kAudioChannelLayoutTag_MPEG_7_1_A: return [1, 1, 1, 0, 1.41, 1.41, 1, 1]
        case kAudioChannelLayoutTag_MPEG_7_1_B: return [1, 1, 1, 1, 1, 1.41, 1.41, 0]
        case kAudioChannelLayoutTag_MPEG_7_1_C: return [1, 1, 1, 0, 1.41, 1.41, 1, 1]
        case kAudioChannelLayoutTag_AAC_7_1_B: return [1, 1, 1, 1.41, 1.41, 1, 1, 0]
        case kAudioChannelLayoutTag_AAC_7_1_C: return [1, 1, 1, 1.41, 1.41, 0, 1, 1]
        case kAudioChannelLayoutTag_WAVE_7_1: return [1, 1, 1, 0, 1, 1, 1.41, 1.41]
        default: return nil
        }
    }

    static func positionedChannelGain(_ description: AudioChannelDescription) -> Double? {
        switch description.mChannelLabel {
        case kAudioChannelLabel_LFEScreen, kAudioChannelLabel_LFE2: return 0
        case kAudioChannelLabel_Left, kAudioChannelLabel_Right, kAudioChannelLabel_Center,
             kAudioChannelLabel_CenterSurround, kAudioChannelLabel_RearSurroundLeft,
             kAudioChannelLabel_RearSurroundRight: return 1
        case kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RightSurround,
             kAudioChannelLabel_LeftSurroundDirect, kAudioChannelLabel_RightSurroundDirect: return 1.41
        case kAudioChannelLabel_UseCoordinates:
            let (x, y, z) = (Double(description.mCoordinates.0),
                             Double(description.mCoordinates.1), Double(description.mCoordinates.2))
            guard x.isFinite, y.isFinite, z.isFinite else { return nil }
            let flags = description.mChannelFlags
            let spherical = flags.contains(.sphericalCoordinates)
            let rectangular = flags.contains(.rectangularCoordinates)
            switch (spherical, rectangular) {
            case (true, false):
                guard z > 0 else { return nil }
                return IntegratedLoudness.speakerGain(azimuth: x, elevation: y)
            case (false, true):
                guard x != 0 || y != 0 || z != 0 else { return nil }
                return IntegratedLoudness.speakerGain(azimuth: atan2(x, y) * 180 / .pi,
                    elevation: atan2(z, hypot(x, y)) * 180 / .pi)
            default: return nil
            }
        default: return nil
        }
    }
}
