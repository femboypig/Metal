import Foundation
import AVFoundation
import CoreML

@main
enum ExtractMusicProbes {
    static func main() throws {
        let args = CommandLine.arguments
        let root = URL(fileURLWithPath: args[2])
        let starts = args.count > 3 ? args[3].split(separator: ",").compactMap { Double($0) } : [1.5, 5.0]
        guard !starts.isEmpty && starts.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let compiled = try MLModel.compileModel(at: URL(fileURLWithPath: args[1]))
        let config = MLModelConfiguration()
        config.computeUnits = .cpuOnly
        let model = try MLModel(contentsOf: compiled, configuration: config)
        let paths = try String(contentsOf: root.appendingPathComponent("paths.txt"), encoding: .utf8)
            .split(separator: "\n")
        let output = root.appendingPathComponent("vectors-raw")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let tensor = try MLMultiArray(shape: [1, 72_000], dataType: .float32)
        let pointer = tensor.dataPointer.bindMemory(to: Float.self, capacity: 72_000)
        let features = try MLDictionaryFeatureProvider(dictionary: ["waveform": MLFeatureValue(multiArray: tensor)])
        for (index, path) in paths.enumerated() {
            do {
                let url = URL(fileURLWithPath: String(path))
                let vectors: [[Float]] = try autoreleasepool {
                    let source = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
                    return try starts.compactMap { start in
                        guard start * source.processingFormat.sampleRate < Double(source.length) else { return nil }
                        let samples = try IntelligenceIndexer.decode(source, start: start).samples
                        guard samples.count >= 71_976 else { return nil }
                        let wave = IntelligenceAudio.normalizedWaveform(samples)
                        for i in 0..<72_000 { pointer[i] = i < wave.count ? wave[i] : 0 }
                        guard let result = try model.prediction(from: features).featureValue(for: "embedding")?.multiArrayValue,
                              result.count == 1536 else { return nil }
                        let values = (0..<1536).map { result[$0].floatValue }
                        return MetalIntelligence.unit(MetalIntelligence.unit(Array(values.prefix(768)))
                            + MetalIntelligence.unit(Array(values.suffix(768))))
                    }
                }
                let floats = vectors.filter { $0.count == 1536 }.flatMap { $0 }
                if !floats.isEmpty {
                    let data = floats.withUnsafeBytes { Data($0) }
                    try data.write(to: output.appendingPathComponent(url.lastPathComponent + ".f32"))
                }
            } catch {
                print("Skipped unreadable excerpt: \(error.localizedDescription)")
            }
            if index % 100 == 0 { print("Encoded \(index) of \(paths.count)") }
        }
    }
}
