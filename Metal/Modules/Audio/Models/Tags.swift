import CoreML
import Foundation

/// Compact logistic probes trained on MTG-Jamendo labels. Input is the exact
/// normalized MERT vector already used by the recommender.
package final class Tags {
    package init() {}

    package static let manifest: MusicTagManifest? = {
        guard let url = Bundle.main.url(forResource: "MusicTags", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(MusicTagManifest.self, from: data)
    }()
    private static let validationReliability: [String: Float] = Dictionary(
        uniqueKeysWithValues: ((manifest?.metrics ?? []) + (manifest?.supplementalProbes ?? [])).compactMap { entry in
            entry.validation["AUROC"].map {
                let reliability = entry.trainingTracks == nil ? $0 : min($0, entry.test?["AUROC"] ?? $0)
                return (entry.label, Float(max(0, 2 * reliability - 1)))
            }
        })
    package static let supplemental: SupplementalMusicWeights? = {
        guard let url = Bundle.main.url(forResource: "MusicTags", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SupplementalMusicWeights.self, from: data)
    }()
    private static let emotionSource = manifest?.emotion?.dataset.contains("/DEAM/") == true ? "DEAM / MERT" : "MERP / MERT"
    private static let emotionReliability: [String: Float] = Dictionary(uniqueKeysWithValues:
        (manifest?.emotion?.metrics ?? []).map { ($0.label, Float(max(0, $0.concordance) * 0.75)) })
    private var model: MLModel?
    package var isLoaded: Bool { model != nil }

    package func release() { model = nil }

    package func predict(_ vector: [Float]) throws -> [MusicDescriptor]? {
        guard let manifest = Self.manifest else { return nil }
        guard let url = Bundle.main.url(forResource: "MusicTags", withExtension: "mlmodelc") else {
            throw CocoaError(.fileNoSuchFile)
        }
        guard vector.count == 1536 else { return nil }
        if model == nil {
            let config = MLModelConfiguration()
            config.computeUnits = .cpuOnly
            model = try MLModel(contentsOf: url, configuration: config)
        }
        guard let model else { return nil }
        let prediction = try Self.predict(model, vector: vector)
        let scores = Self.values(prediction, key: "scores")
        guard scores.count == manifest.labels.count else { throw CocoaError(.fileReadCorruptFile) }
        var result = zip(manifest.labels, scores).compactMap { label, score -> MusicDescriptor? in
            guard score.isFinite else { return nil }
            return MusicDescriptor(id: label, value: score, source: "MTG-Jamendo / MERT",
                confidence: Self.validationReliability[label])
        }
        if let emotion = manifest.emotion {
            let values = Self.values(prediction, key: "emotion")
            guard values.count == emotion.metrics.count else { throw CocoaError(.fileReadCorruptFile) }
            for (metric, score) in zip(emotion.metrics, values) where score.isFinite {
                result.append(MusicDescriptor(id: metric.label, value: score, source: Self.emotionSource,
                    confidence: Self.emotionReliability[metric.label]))
            }
        }
        return result
    }

    package static func values(_ output: MLFeatureProvider, key: String) -> [Float] {
        guard let array = output.featureValue(for: key)?.multiArrayValue else { return [] }
        return (0..<array.count).map { array[$0].floatValue }
    }

    package static func predict(_ model: MLModel, vector: [Float]) throws -> MLFeatureProvider {
        guard vector.count == 1536 else { throw CocoaError(.fileReadCorruptFile) }
        let embedding = try MLMultiArray(shape: [1, 1536], dataType: .float32)
        let to = embedding.dataPointer.bindMemory(to: Float.self, capacity: vector.count)
        vector.withUnsafeBufferPointer { buffer in
            if let start = buffer.baseAddress { to.update(from: start, count: buffer.count) }
        }
        let input = try MLDictionaryFeatureProvider(dictionary: ["embedding": MLFeatureValue(multiArray: embedding)])
        return try model.prediction(from: input)
    }

    package static func average(_ segments: [Segment]) -> [MusicDescriptor] {
        var sums: [String: (sum: Float, count: Int, descriptor: MusicDescriptor)] = [:]
        for segment in segments {
            for tag in segment.tags ?? [] {
                let previous = sums[tag.id] ?? (0, 0, tag)
                sums[tag.id] = (previous.sum + tag.value, previous.count + 1, tag)
            }
        }
        let means = sums.sorted { $0.key < $1.key }.map {
            MusicDescriptor(id: $0.key, value: $0.value.sum / Float($0.value.count),
                source: $0.value.descriptor.source, confidence: $0.value.descriptor.confidence)
        }
        return means + MusicMoodDynamics.summarize(segments, labels: manifest?.temporalEmotionLabels ?? [])
    }
}
