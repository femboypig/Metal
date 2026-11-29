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
        guard parts.count >= 2 else { return key.lowercased() }
        let aliases = ["cb":"b", "db":"c#", "eb":"d#", "fb":"e", "gb":"f#", "ab":"g#", "bb":"a#", "e#":"f","b#":"c"]
        let note = String(parts[0])
        return (aliases[note] ?? note) + " " + String(parts[1])
    }

    struct StructureReference: Codable {
        let file: String
        let duration: Double
        let boundaries: [Double]
    }

    static func analyze(_ url: URL) throws -> MusicSurvey {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        var survey = MusicSurvey()
        let duration = Double(file.length) / file.processingFormat.sampleRate
        for start in stride(from: 0.0, to: max(0, duration - 0.01), by: 3) {
            let window = try autoreleasepool { try IntelligenceIndexer.decode(file, start: start) }
            if let slice = MusicDSP.slice(samples: window.samples, start: start, stereo: window.stereoSideEnergy) {
                survey.slices.append(slice)
            }
        }
        MusicDSP.complete(&survey)
        return survey
    }

    static func structure(_ root: URL) throws {
        let refs = try JSONDecoder().decode([StructureReference].self,
            from: Data(contentsOf: root.appendingPathComponent("structure.json")))
        var comparisons: [[String: Double]] = []
        for ref in refs {
            let survey = try analyze(root.appendingPathComponent(ref.file))
            // Compare only audio aligned to the annotation. Boundary tolerance
            // reflects the three-second DSP survey resolution.
            guard abs(survey.coveredUntil - ref.duration) <= 2 else { continue }
            let actual = survey.sections.dropFirst().map(\.start)
            let expected = ref.boundaries
            var left = 0, right = 0, matches = 0
            while left < actual.count && right < expected.count {
                if actual[left] < expected[right] - 3 { left += 1 }
                else if expected[right] < actual[left] - 3 { right += 1 }
                else { matches += 1; left += 1; right += 1 }
            }
            comparisons.append(["reference": Double(expected.count), "estimated": Double(actual.count),
                "matched": Double(matches)])
        }
        let truth = comparisons.reduce(0) { $0 + $1["reference", default: 0] }
        let found = comparisons.reduce(0) { $0 + $1["estimated", default: 0] }
        let hits = comparisons.reduce(0) { $0 + $1["matched", default: 0] }
        guard comparisons.count >= 6, truth > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let p = hits / max(1, found), r = hits / truth
        let f = 2 * p * r / max(0.001, p + r)
        print("SALAMI, coarse structure, ±3 s, \(comparisons.count) aligned tracks: precision \(p), recall \(r), F1 \(f)")
        let output = try JSONEncoder().encode([["tracks": Double(comparisons.count), "precision": p, "recall": r, "f1": f]] + comparisons)
        try output.write(to: root.appendingPathComponent("dsp-results.json"))
    }

    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        if FileManager.default.fileExists(atPath: root.appendingPathComponent("structure.json").path) {
            try structure(root)
            return
        }
        let refs = try JSONDecoder().decode([Reference].self, from: Data(contentsOf: root.appendingPathComponent("reference.json")))
        var results: [Result] = []
        for ref in refs {
            let survey = try analyze(root.appendingPathComponent(ref.file))
            let bpm = survey.descriptors.first { $0.id == "tempo_bpm" }.map { Double($0.value) }
            let key = survey.key
            results.append(Result(reference: ref, key: key, bpm: bpm,
                correctKey: key.map(normalized) == normalized(ref.key),
                bpmError: bpm.flatMap { estimated in ref.bpm.map { abs($0 - estimated) } }))
        }
        let errors = results.compactMap(\.bpmError)
        print("GiantSteps+: \(results.count) previews, key available \(results.compactMap(\.key).count), exact tonic + major/minor \(results.filter(\.correctKey).count)")
        if !errors.isEmpty {
            print("Tempo vs Beatport metadata: coverage \(errors.count)/\(results.filter { $0.reference.bpm != nil }.count), MAE \(errors.reduce(0,+)/Double(errors.count)) BPM, within 4 BPM \(errors.filter { $0 <= 4 }.count)")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(results).write(to: root.appendingPathComponent("dsp-results.json"))
    }
}
