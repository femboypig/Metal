import AVFoundation
import CoreML
import Foundation

@main
enum VocalAnalysisChecks {
    private struct Sample: Decodable {
        let index: Int
        let magnitude: Float
        let estimated: Float
    }

    private struct PitchPoint: Decodable {
        let time: Double
        let hertz: Float
    }

    static func main() throws {
        let dir = URL(fileURLWithPath: CommandLine.arguments[2])
        let fixture = try JSONDecoder().decode([Sample].self,
            from: Data(contentsOf: dir.appendingPathComponent("reference.json")))
        let audio = try AVAudioFile(forReading: dir.appendingPathComponent("vocadito.wav"),
            commonFormat: .pcmFormatFloat32, interleaved: false)
        let pcm = try VocalSeparator.decodeStereo(audio, start: 0)
        let pitchReference = try JSONDecoder().decode([PitchPoint].self,
            from: Data(contentsOf: dir.appendingPathComponent("pitch-reference.json")))
        let detected = VocalPitch.observations(left: pcm[0], right: pcm[1], lower: 0, upper: pcm[0].count)
        let errors = pitchReference.compactMap { point -> Float? in
            guard let match = detected.min(by: { abs($0.time - point.time) < abs($1.time - point.time) }),
                  abs(match.time - point.time) < 0.013 else { return nil }
            return abs(1200 * log2(match.hertz / point.hertz))
        }
        precondition(errors.count >= 36 && errors.filter { $0 <= 50 }.count >= 34,
                     "F0 disagreement on the annotated Vocadito excerpt")
        let silent = Array(repeating: Float.zero, count: pcm[0].count)
        precondition(VocalPitch.summary(left: silent, right: silent, lower: 0, upper: silent.count) == nil)
        let spectrum = try VocalSeparator.spectrum(pcm)
        let magnitudes = fixture.map { spectrum.magnitude[$0.index] }
        let expected = fixture.map(\.magnitude)
        let spectralError = zip(magnitudes, expected).map { abs($0 - $1) }.max() ?? 1
        precondition(spectralError < 0.005, "STFT parity with torch: \(spectralError)")
        let waveform = try VocalSeparator.reconstruct(spectrum, estimated: spectrum.magnitude)
        let waveformError = zip(waveform[0].prefix(pcm[0].count), pcm[0]).map { abs($0 - $1) }.max() ?? 1
        precondition(waveformError < 0.0005, "STFT→inverse STFT reconstruction: \(waveformError)")
        let compiled = try MLModel.compileModel(at: URL(fileURLWithPath: CommandLine.arguments[1]))
        defer { try? FileManager.default.removeItem(at: compiled) }
        let config = MLModelConfiguration()
        config.computeUnits = .cpuOnly
        let model = try MLModel(contentsOf: compiled, configuration: config)
        let actual = try VocalSeparator.predict(spectrum, model: model)
        let target = fixture.map(\.estimated)
        let projected = fixture.map { actual[$0.index] }
        let similarity = MetalIntelligence.dot(MetalIntelligence.unit(projected), MetalIntelligence.unit(target))
        precondition(similarity > 0.998, "Original Open-Unmix to Core ML cosine: \(similarity)")
        let separator = VocalSeparator(compiled: compiled)
        guard let observation = try separator.estimate(pcm, start: 9) else {
            fatalError("No vocal observation on source fixture")
        }
        let saved = try PropertyListEncoder().encode(VocalAnalysis(cursor: 13, windows: [observation]))
        let restored = try PropertyListDecoder().decode(VocalAnalysis.self, from: saved)
        let descriptors = restored.descriptors()
        precondition(descriptors.count == VocalAnalysis.ids.count
            && observation.start > 9 && observation.end < 12 && observation.energyFraction > 0
            && observation.levelDBFS.isFinite && observation.dynamicsDB >= 0 && restored.windows.first?.pitch != nil)
        var taste = MusicTaste()
        for _ in 0..<6 { taste.observe(descriptors, reward: 1, currentSession: true) }
        let matchingPitch = descriptors.filter { $0.source.hasPrefix("YIN") }
        let higherPitch = matchingPitch.map { MusicDescriptor(id: $0.id, value: $0.value + 12, source: $0.source) }
        precondition((taste.contributions(matchingPitch)["vocal"] ?? 0) > (taste.contributions(higherPitch)["vocal"] ?? 0))
        let savedContour = restored.windows.first?.pitch?.contour ?? []
        precondition(savedContour.count >= 24 && savedContour.first?.hertz.isFinite == true)
        precondition(zip(savedContour, savedContour.dropFirst()).allSatisfy { $0.time < $1.time })
        precondition(savedContour.allSatisfy { $0.hertz > 0 && $0.hertz.isFinite })
        print("Vocal analysis: STFT \(spectralError), waveform \(waveformError), Core ML cosine \(similarity), F0 \(errors.filter { $0 <= 50 }.count)/\(pitchReference.count) within 50 cents")
    }
}
