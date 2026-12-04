import CoreML
import Foundation

package struct MusicSourceManifest: Codable {
    package struct Label: Codable {
        package let name: String
        package let indices: [Int]
        package let threshold: Float
        package let validation: [String: Double]
        package let test: [String: Double]
        package var evaluatedWith: [String]?

        package var id: String { "instrument---" + name }
        package var reliability: Float { Float(max(0, 2 * (test["AUROC"] ?? 0.5) - 1)) }
    }

    package let revision: String
    package let dataset: String
    package let checkpoint: String
    package let excerpts: Int
    package let labels: [Label]
    package var compatibleVocalGates: [String]?

    package func preservesVocalAnalysis(from previousRevision: String?) -> Bool {
        guard let previousRevision else { return true }
        return previousRevision == revision || compatibleVocalGates?.contains(previousRevision) == true
    }
}

package struct MusicSourceTimeline: Codable {
    package init(
        revision: String, frames: [Frame] = []
    ) {
        self.revision = revision
        self.frames = frames
    }

    package struct Frame: Codable {
        package init(
            start: Double, end: Double, activations: [Float]
        ) {
            self.start = start
            self.end = end
            self.activations = activations
        }

        package let start: Double
        package let end: Double
        package let activations: [Float]
    }

    package let revision: String
    package var cursor = 0.0
    package var frames: [Frame] = []

    package func descriptors(_ manifest: MusicSourceManifest, from start: Double = 0,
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

    package static func merge(_ inferred: [MusicDescriptor], _ observed: [MusicDescriptor]) -> [MusicDescriptor] {
        var sources = Dictionary(inferred.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for descriptor in observed { sources[descriptor.id] = descriptor }
        return sources.values.sorted { $0.id < $1.id }
    }
}

package final class MusicSourceModel {
    package static let sampleRate = 16_000.0
    package static let samples = 15_600
    package static let seconds = Double(samples) / sampleRate
    package static let manifest: MusicSourceManifest? = {
        guard let url = Bundle.main.url(forResource: "MusicSources", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let manifest = try? JSONDecoder().decode(MusicSourceManifest.self, from: data),
              manifest.labels.allSatisfy({ !$0.indices.isEmpty && $0.indices.allSatisfy { (0..<521).contains($0) } })
        else { return nil }
        return manifest
    }()

    package let url: URL
    private var model: MLModel?
    package var loaded: Bool { model != nil }

    package init(url: URL) { self.url = url }
    package func release() { model = nil }

    package func predict(_ pcm: [Float], labels: [MusicSourceManifest.Label]) throws -> [Float] {
        if model == nil {
            let configuration = MLModelConfiguration()
            configuration.computeUnits = .cpuOnly
            model = try MLModel(contentsOf: url, configuration: configuration)
        }
        guard let model else { throw CocoaError(.fileNoSuchFile) }
        let raw = try Self.activations(pcm, model: model)
        return labels.map { label in label.indices.map { raw[$0] }.max() ?? 0 }
    }

    package static func activations(_ pcm: [Float], model: MLModel) throws -> [Float] {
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
