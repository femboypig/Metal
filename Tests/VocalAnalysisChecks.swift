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

    static func main() throws {
        let dir = URL(fileURLWithPath: CommandLine.arguments[2])
        let fixture = try JSONDecoder().decode([Sample].self,
            from: Data(contentsOf: dir.appendingPathComponent("reference.json")))
        let audio = try AVAudioFile(forReading: dir.appendingPathComponent("vocadito.wav"),
            commonFormat: .pcmFormatFloat32, interleaved: false)
        let pcm = try VocalSeparator.decodeStereo(audio, start: 0)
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
        precondition(restored.descriptors().count == VocalAnalysis.ids.count
            && observation.start > 9 && observation.end < 12 && observation.energyFraction > 0
            && observation.levelDBFS.isFinite && observation.dynamicsDB >= 0)
        print("Vocal analysis: STFT \(spectralError), waveform \(waveformError), Core ML cosine \(similarity)")
    }
}
