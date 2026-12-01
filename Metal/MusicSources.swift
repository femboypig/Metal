import CoreML
import Foundation

struct MusicSourceManifest: Codable {
    struct Label: Codable {
        let name: String
        let indices: [Int]
        let threshold: Float
        let validation: [String: Double]
        let test: [String: Double]
        var evaluatedWith: [String]?

        var id: String { "instrument---" + name }
        var reliability: Float { Float(max(0, 2 * (test["AUROC"] ?? 0.5) - 1)) }
    }

    let revision: String
    let dataset: String
    let checkpoint: String
    let excerpts: Int
    let labels: [Label]
    var compatibleVocalGates: [String]?

    func preservesVocalAnalysis(from previousRevision: String?) -> Bool {
        guard let previousRevision else { return true }
        return previousRevision == revision || compatibleVocalGates?.contains(previousRevision) == true
    }
}

struct MusicSourceTimeline: Codable {
    struct Frame: Codable {
        let start: Double
        let end: Double
        let activations: [Float]
    }

    let revision: String
    var cursor = 0.0
    var frames: [Frame] = []

    func descriptors(_ manifest: MusicSourceManifest, from start: Double = 0,
                     through end: Double = .infinity) -> [MusicDescriptor] {
        guard manifest.revision == revision else { return [] }
        var sums = Array(repeating: Float(0), count: manifest.labels.count)
        var covered: Float = 0
        for frame in frames where frame.end > start && frame.start < end {
            guard frame.activations.count == sums.count else { continue }
            let duration = Float(min(frame.end, end) - max(frame.start, start))
            for i in sums.indices { sums[i] += frame.activations[i] * duration }
            covered += duration
        }
        guard covered > 0 else { return [] }
        return manifest.labels.enumerated().map { index, label in
            MusicDescriptor(id: label.id, value: sums[index] / covered,
                source: "Google YAMNet / AudioSet", confidence: label.reliability)
        }
    }

    static func merge(_ inferred: [MusicDescriptor], _ observed: [MusicDescriptor]) -> [MusicDescriptor] {
        var sources = Dictionary(inferred.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for descriptor in observed { sources[descriptor.id] = descriptor }
        return sources.values.sorted { $0.id < $1.id }
    }
}

final class MusicSourceModel {
    static let sampleRate = 16_000.0
    static let samples = 15_600
    static let seconds = Double(samples) / sampleRate
    static let manifest: MusicSourceManifest? = {
        guard let url = Bundle.main.url(forResource: "MusicSources", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let manifest = try? JSONDecoder().decode(MusicSourceManifest.self, from: data),
              manifest.labels.allSatisfy({ !$0.indices.isEmpty && $0.indices.allSatisfy { (0..<521).contains($0) } })
        else { return nil }
        return manifest
    }()

    let url: URL
    private var model: MLModel?
    var loaded: Bool { model != nil }

    init(url: URL) { self.url = url }
    func release() { model = nil }

    func predict(_ pcm: [Float], labels: [MusicSourceManifest.Label]) throws -> [Float] {
        if model == nil {
            let configuration = MLModelConfiguration()
            configuration.computeUnits = .cpuOnly
            model = try MLModel(contentsOf: url, configuration: configuration)
        }
        guard let model else { throw CocoaError(.fileNoSuchFile) }
        let raw = try Self.activations(pcm, model: model)
        return labels.map { label in label.indices.map { raw[$0] }.max() ?? 0 }
    }

    static func activations(_ pcm: [Float], model: MLModel) throws -> [Float] {
        guard pcm.count <= samples, !pcm.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let tensor = try MLMultiArray(shape: [1, NSNumber(value: samples)], dataType: .float32)
        let target = tensor.dataPointer.bindMemory(to: Float.self, capacity: samples)
        for i in 0..<samples { target[i] = i < pcm.count ? min(1, max(-1, pcm[i])) : 0 }
        let input = try MLDictionaryFeatureProvider(dictionary: ["waveform": MLFeatureValue(multiArray: tensor)])
        guard let output = try model.prediction(from: input).featureValue(for: "scores")?.multiArrayValue,
              output.count == 521 else { throw CocoaError(.fileReadCorruptFile) }
        let values = (0..<521).map { output[$0].floatValue }
        guard values.allSatisfy(\.isFinite) else { throw CocoaError(.fileReadCorruptFile) }
        return values
    }
}
