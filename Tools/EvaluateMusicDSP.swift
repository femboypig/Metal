import Foundation
import AVFoundation

@main
enum EvaluateMusicDSP {
    struct Reference: Codable {
        let file: String
        let key: String
        let bpm: Double?
    }

    struct Result: Codable {
        let reference: Reference
        let key: String?
        let bpm: Double?
        let correctKey: Bool
        let bpmError: Double?
    }

    static func normalized(_ key: String) -> String {
        let parts = key.lowercased().split(separator: " ")
        guard parts.count == 2 else { return key.lowercased() }
        let aliases = ["cb":"b", "db":"c#", "eb":"d#", "fb":"e", "gb":"f#", "ab":"g#", "bb":"a#", "e#":"f","b#":"c"]
        let note = String(parts[0])
        return (aliases[note] ?? note) + " " + String(parts[1])
    }

    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let refs = try JSONDecoder().decode([Reference].self, from: Data(contentsOf: root.appendingPathComponent("reference.json")))
        var results: [Result] = []
        for ref in refs {
            let file = try AVAudioFile(forReading: root.appendingPathComponent(ref.file),
                commonFormat: .pcmFormatFloat32, interleaved: false)
            var survey = MusicSurvey()
            let duration = Double(file.length) / file.processingFormat.sampleRate
            for start in stride(from: 0.0, to: max(0, duration - 0.01), by: 3) {
                let window = try autoreleasepool { try IntelligenceIndexer.decode(file, start: start) }
                if let slice = MusicDSP.slice(samples: window.samples, start: start, stereo: window.stereoSideEnergy) {
                    survey.slices.append(slice)
                }
            }
            MusicDSP.complete(&survey)
            let bpm = survey.descriptors.first { $0.id == "tempo_bpm" }.map { Double($0.value) }
            let key = survey.key
            results.append(Result(reference: ref, key: key, bpm: bpm,
                correctKey: key.map(normalized) == normalized(ref.key),
                bpmError: bpm.flatMap { estimated in ref.bpm.map { abs($0 - estimated) } }))
        }
        let errors = results.compactMap(\.bpmError)
        print("GiantSteps+: \(results.count) previews, key available \(results.compactMap(\.key).count), exact key \(results.filter(\.correctKey).count)")
        if !errors.isEmpty {
            print("Tempo vs Beatport metadata: coverage \(errors.count)/\(results.filter { $0.reference.bpm != nil }.count), MAE \(errors.reduce(0,+)/Double(errors.count)) BPM, within 4 BPM \(errors.filter { $0 <= 4 }.count)")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(results).write(to: root.appendingPathComponent("dsp-results.json"))
    }
}
