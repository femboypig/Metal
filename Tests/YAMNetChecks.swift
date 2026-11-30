import AVFoundation
import CoreML
import Foundation

@main
enum YAMNetChecks {
    static func main() throws {
        let compiled = try MLModel.compileModel(at: URL(fileURLWithPath: CommandLine.arguments[1]))
        defer { try? FileManager.default.removeItem(at: compiled) }
        let config = MLModelConfiguration()
        config.computeUnits = .cpuOnly
        let model = try MLModel(contentsOf: compiled, configuration: config)
        let root = URL(fileURLWithPath: CommandLine.arguments[2])
        let references = try JSONDecoder().decode([String: [Float]].self,
            from: Data(contentsOf: root.appendingPathComponent("reference.json")))
        for (clip, reference) in references.sorted(by: { $0.key < $1.key }) {
            let file = try AVAudioFile(forReading: root.appendingPathComponent(clip + ".wav"),
                commonFormat: .pcmFormatFloat32, interleaved: false)
            let samples = try IntelligenceIndexer.decode(file, start: 0, sampleRate: MusicSourceModel.sampleRate,
                sampleCount: MusicSourceModel.samples).samples
            let available = try MusicSourceModel.activations(samples, model: model)
            let errors = zip(available, reference).map { abs($0 - $1) }
            let mae = errors.reduce(0, +) / Float(max(1, errors.count))
            let peakError = errors.max() ?? 1
            precondition(available.count == 521 && reference.count == 521 && mae < 0.006 && peakError < 0.07,
                "YAMNet Core ML parity: MAE \(mae), maximum \(peakError)")
            print("YAMNet \(clip): mean absolute error \(mae), maximum \(peakError)")
        }
    }
}
