import AVFoundation
import CoreML
import Foundation

@main
enum BasicPitchChecks {
    private struct Fixture: Decodable {
        let notes: [String: Float]
        let onsets: [String: Float]
    }

    static func main() throws {
        let modelURL = URL(fileURLWithPath: CommandLine.arguments[1])
        let fixtures = URL(fileURLWithPath: CommandLine.arguments[2])
        let compiled = try MLModel.compileModel(at: modelURL)
        defer { try? FileManager.default.removeItem(at: compiled) }
        let config = MLModelConfiguration()
        config.computeUnits = .cpuOnly
        let model = try MLModel(contentsOf: compiled, configuration: config)
        for id in ["vocadito_10", "vocadito_14"] {
            let audio = try AVAudioFile(forReading: fixtures.appendingPathComponent(id + ".wav"),
                commonFormat: .pcmFormatFloat32, interleaved: false)
            let wave = try IntelligenceIndexer.decode(audio, start: 0, sampleRate: MusicNoteDecoder.sampleRate,
                sampleCount: MusicNoteDecoder.samplesPerWindow)
            let (notes, onsets) = try IntelligenceIndexer.pitchActivations(wave.samples, using: model)
            let reference = try JSONDecoder().decode(Fixture.self,
                from: Data(contentsOf: fixtures.appendingPathComponent(id + ".json")))
            var errors: [Float] = []
            for (reference, actual) in [(reference.notes, notes), (reference.onsets, onsets)] {
                for (index, value) in reference {
                    guard let index = Int(index) else { fatalError("Invalid fixture index") }
                    errors.append(abs(value - actual[index]))
                }
            }
            let mae = errors.reduce(0, +) / Float(errors.count)
            guard mae < 0.025, let max = errors.max(), max < 0.12 else { fatalError("Basic Pitch backend parity: \(mae)") }
            let events = MusicNoteDecoder.decode(activations: notes, onsets: onsets,
                start: 0, end: MusicNoteDecoder.windowAdvance)
            guard !events.isEmpty, events.allSatisfy({ $0.end > $0.start && $0.activation.isFinite }) else {
                fatalError("Expected pitched events in solo vocals")
            }
            print("\(id): ONNX to Core ML MAE \(mae); \(events.count) note estimates")
        }

        var song = TranscribedMusic()
        song.append([.init(start: 1000, end: 4000, midi: 60, activation: 0.8, continues: true)], through: 4000)
        let saved = try PropertyListEncoder().encode(song)
        song = try PropertyListDecoder().decode(TranscribedMusic.self, from: saved)
        song.append([.init(start: 4000, end: 12000, midi: 60, activation: 0.7, continues: false),
                     .init(start: 5000, end: 8500, midi: 64, activation: 0.8, continues: false)], through: 30_000)
        assert(song.notes.count == 2 && song.notes[0].end == 12000)
        let descriptors = song.descriptors()
        assert(descriptors.count == TranscribedMusic.descriptorIDs.count)
        assert(abs(descriptors[5].value - Float(3500) / 30_000) < 0.0001)
        print("Basic Pitch: checkpoint recovery, boundary stitching and polyphony passed")
    }
}
