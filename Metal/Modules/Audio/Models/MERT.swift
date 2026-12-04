import CoreML
import Foundation

package enum MERT {
    package static func predict(_ waveform: [Float], using model: MLModel) throws -> [Float] {
        let tensor = try MLMultiArray(shape: [1, NSNumber(value: waveform.count)], dataType: .float32)
        let destination = tensor.dataPointer.bindMemory(to: Float.self, capacity: waveform.count)
        waveform.withUnsafeBufferPointer { input in
            if let start = input.baseAddress { destination.update(from: start, count: input.count) }
        }
        let features = try MLDictionaryFeatureProvider(dictionary: ["waveform": MLFeatureValue(multiArray: tensor)])
        guard let output = try model.prediction(from: features).featureValue(for: "embedding")?.multiArrayValue,
              output.count == 1536 else { throw CocoaError(.fileReadCorruptFile) }
        let values = (0..<output.count).map { output[$0].floatValue }
        let lower = Vectors.unit(Array(values.prefix(768)))
        let upper = Vectors.unit(Array(values.suffix(768)))
        guard lower.count == 768, upper.count == 768 else { throw CocoaError(.fileReadCorruptFile) }
        return Vectors.unit(lower + upper)
    }
}
