import Foundation
import CoreML
import AVFoundation

private func expect(_ condition: @autoclosure () -> Bool, _ message: String = "",
    file: StaticString = #file, line: UInt = #line) {
    guard condition() else {
        let diagnostic = "\(file):\(line): Check failed. \(message)\n"
        FileHandle.standardError.write(Data(diagnostic.utf8))
        exit(1)
    }
}

@main
enum MERTCoreMLChecks {
    struct Fixture: Decodable {
        let index: Int
        let embedding: [Float]
    }

    static func verifyResampling() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100 * 4)!
        buffer.frameLength = buffer.frameCapacity
        for index in 0..<Int(buffer.frameLength) {
            let s = Float(sin(2 * Double.pi * 750 * Double(index) / 44_100)) * 0.3
            buffer.floatChannelData![0][index] = s
            buffer.floatChannelData![1][index] = s
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let window = try IntelligenceIndexer.decode(file, start: 0.5)
        expect(window.samples.count == IntelligenceAudio.sampleCount)
        expect(window.stereoSideEnergy == 0)
        let spectrum = IntelligenceSpectrum.measure(window.samples)!
        expect(abs(spectrum.centroidHz - 750) < 10)
        print("44.1 kHz stereo PCM decoded to a 72,000-sample mono window")
    }

    static func verifyMultichannelDecoding() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_Atmos_7_1_4)!
        let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channelLayout: layout)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 72_000)!
        buffer.frameLength = buffer.frameCapacity
        let channels = buffer.floatChannelData!
        for channel in 0..<12 {
            for frame in 0..<Int(buffer.frameLength) {
                channels[channel][frame] = channel == 11 ? 0.6 : 0
            }
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings,
                                       commonFormat: .pcmFormatFloat32, interleaved: false)
            try file.write(from: buffer)
        }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        expect(file.processingFormat.channelCount == 12)
        let window = try IntelligenceIndexer.decode(file, start: 0)
        expect(window.samples.count == 72_000 && window.stereoSideEnergy == nil)
        expect(window.samples.allSatisfy { abs($0 - 0.05) < 0.00001 }, "Samples lost across multichannel chunks")
    }

    struct TagFixture: Decodable {
        let embedding: [Float]
        let scores: [Float]
        var emotion: [Float]?
        var supplementalScores: [String: Float]?
    }

    static func verifyTags(package: String, fixturePath: String, manifestPath: String) throws {
        let fixture = try JSONDecoder().decode(TagFixture.self,
            from: Data(contentsOf: URL(fileURLWithPath: fixturePath)))
        let manifestBytes = try Data(contentsOf: URL(fileURLWithPath: manifestPath))
        let manifest = try JSONDecoder().decode(MusicTagManifest.self, from: manifestBytes)
        expect(Set(manifest.customizationThresholds.keys) == Set(PulseMood.allCases.map(\.descriptorID)))
        expect(fixture.embedding.count == 1536)
        expect(MusicDSP.descriptorIDs.count + manifest.descriptorIDs.count > 100)
        expect(Set(manifest.labels).count == manifest.labels.count)
        expect(manifest.metrics.count == manifest.labels.count)
        expect(manifest.trackCounts["test", default: 0] >= 100)
        if let checks = fixture.supplementalScores {
            let rows = manifest.supplementalProbes ?? []
            let weights = try JSONDecoder().decode(SupplementalMusicWeights.self, from: manifestBytes)
            let observed = weights.classify(fixture.embedding, using: rows)
            expect(Set(observed.map(\.id)) == Set(checks.keys))
            expect(observed.allSatisfy { abs($0.value - (checks[$0.id] ?? -.infinity)) < 0.00001 })
            expect(rows.allSatisfy { ($0.test?["AUROC"] ?? 0) >= 0.65 })
        }
        let compiled = try MLModel.compileModel(at: URL(fileURLWithPath: package))
        defer { try? FileManager.default.removeItem(at: compiled) }
        let config = MLModelConfiguration()
        config.computeUnits = .cpuOnly
        let model = try MLModel(contentsOf: compiled, configuration: config)
        let clock = ProcessInfo.processInfo.systemUptime
        let result = try MusicTagModel.predict(model, vector: fixture.embedding)
        let actual = MusicTagModel.values(result, key: "scores")
        let ms = (ProcessInfo.processInfo.systemUptime - clock) * 1000
        expect(actual.count == fixture.scores.count && actual.count == manifest.labels.count)
        let error = zip(actual, fixture.scores).map { abs($0.0 - $0.1) }.max() ?? 1
        expect(error < 0.003, "Tag probes no longer match PyTorch")
        if let expected = fixture.emotion {
            let scores = MusicTagModel.values(result, key: "emotion")
            expect(scores.count == expected.count && scores.count == manifest.emotion?.metrics.count)
            expect(zip(scores, expected).allSatisfy { abs($0.0 - $0.1) < 0.003 })
        }
        print("MTG-Jamendo probe parity: \(actual.count) tags, max error \(error), first CPU prediction \(ms) ms")
    }

    static func main() throws {
        try verifyResampling()
        try verifyMultichannelDecoding()
        if CommandLine.arguments.count == 6 {
            try verifyTags(package: CommandLine.arguments[3], fixturePath: CommandLine.arguments[4],
                manifestPath: CommandLine.arguments[5])
        }
        let package = URL(fileURLWithPath: CommandLine.arguments[1])
        let fixtures = try JSONDecoder().decode([Fixture].self,
            from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
        let compiled = try MLModel.compileModel(at: package)
        defer { try? FileManager.default.removeItem(at: compiled) }
        let config = MLModelConfiguration()
        config.computeUnits = .cpuOnly
        let model = try MLModel(contentsOf: compiled, configuration: config)
        var referenceVectors: [[Float]] = []
        var actualVectors: [[Float]] = []
        for fixture in fixtures {
            let samples = (0..<IntelligenceAudio.sampleCount).map { sample -> Float in
                let t = Double(sample) / 24_000
                let index = fixture.index
                let base = sin(2 * .pi * Double(90 + index * 29) * t)
                let harmonic = 0.45 * sin(2 * .pi * Double(370 + index * 103) * t)
                let envelope = 0.7 + 0.3 * sin(2 * .pi * Double(2 + index) * t)
                let noise = (Double((sample * 48271 + index * 71) % 65521) / 65521 - 0.5) * 0.24
                return Float((base + harmonic) * envelope + noise)
            }
            let input = try MLMultiArray(shape: [1, NSNumber(value: samples.count)], dataType: .float32)
            let pointer = input.dataPointer.bindMemory(to: Float.self, capacity: samples.count)
            for (index, sample) in IntelligenceAudio.normalizedWaveform(samples).enumerated() { pointer[index] = sample }
            let features = try MLDictionaryFeatureProvider(dictionary: ["waveform": MLFeatureValue(multiArray: input)])
            let start = ProcessInfo.processInfo.systemUptime
            let output = try model.prediction(from: features).featureValue(for: "embedding")!.multiArrayValue!
            let repeated = try model.prediction(from: features).featureValue(for: "embedding")!.multiArrayValue!
            expect(output.count == 1536)
            let vector = (0..<output.count).map { output[$0].floatValue }
            let repeatVector = (0..<repeated.count).map { repeated[$0].floatValue }
            expect(zip(vector, repeatVector).allSatisfy { abs($0.0 - $0.1) < 0.0001 })
            for range in [0..<768, 768..<1536] {
                let expected = MetalIntelligence.unit(Array(fixture.embedding[range]))
                let actual = MetalIntelligence.unit(Array(vector[range]))
                let cosine = MetalIntelligence.dot(expected, actual)
                print("Fixture \(fixture.index), \(range): cosine \(cosine)")
                expect(cosine >= 0.98, "Compression must preserve the upstream embedding")
                referenceVectors.append(expected)
                actualVectors.append(actual)
            }
            print("Two CPU predictions: \(ProcessInfo.processInfo.systemUptime - start)s")
        }
        for i in actualVectors.indices {
            for j in actualVectors.indices where i % 2 == j % 2 {
                let error = abs(MetalIntelligence.dot(actualVectors[i], actualVectors[j])
                    - MetalIntelligence.dot(referenceVectors[i], referenceVectors[j]))
                expect(error < 0.05, "Compression changed pairwise similarity")
            }
        }
    }
}
