#if SWIFT_PACKAGE
import Audio
#endif
#if canImport(Core)
import Core
#endif
import AVFoundation
import CoreML
import CryptoKit
import os

extension Worker {
    func aggregate(_ segments: [Segment]) -> [Float]? {
        guard !segments.isEmpty else { return nil }
        var sum = Array(repeating: Float(0), count: 1536)
        for segment in segments where segment.embedding.count == sum.count {
            for i in sum.indices { sum[i] += segment.embedding[i] }
        }
        return Vectors.unit(sum)
    }

    func measureSegment(_ file: AVAudioFile, at time: Double, duration: Double,
        existing: [Segment]) throws -> Segment? {
        guard !neuralUnavailable, !existing.contains(where: { abs($0.start - time) < 0.08 }) else { return nil }
        return try autoreleasepool {
            let window = try Self.decode(file, start: time)
            let samples = window.samples
            guard samples.count >= 12_000 else { return nil }
            let rms = sqrt(samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count))
            guard rms > 0.0001 else { return nil }
            let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
            let crossing = zip(samples, samples.dropFirst()).reduce(0) { $0 + (($1.0 < 0) != ($1.1 < 0) ? 1 : 0) }
            let waveform = IntelligenceAudio.normalizedWaveform(samples)
                + Array(repeating: 0, count: IntelligenceAudio.sampleCount - samples.count)
            let embedding: [Float]
            do {
                embedding = try encode(waveform)
            } catch {
                neuralUnavailable = true
                diagnostics.mertFailureStage = diagnostics.inFlightStage
                diagnostics.mertStatus = "Inference unavailable; DSP active: " + error.localizedDescription
                log(diagnostics.activeTrack ?? "", "MERT failed", diagnostics.mertStatus)
                return nil
            }
            diagnostics.mertStatus = "Inference completed"
            return Segment(start: time, end: min(duration, time + Double(samples.count) / 24_000),
                embedding: embedding, rmsDBFS: 20 * log10(rms), peakDBFS: 20 * log10(peak),
                zeroCrossingRate: Float(crossing) / Float(samples.count - 1), crestFactorDB: 20 * log10(peak / rms),
                stereoSideEnergy: window.stereoSideEnergy, tags: tag(embedding))
        }
    }

    func tag(_ embedding: [Float]) -> [MusicDescriptor]? {
        guard diagnostics.tagError == nil else { return nil }
        if let track = diagnostics.activeTrack { stage(track, "MERT tag prediction") }
        let started = ProcessInfo.processInfo.systemUptime
        do {
            let classifier = models
            let result = try tagCalls.run { try classifier.predict(embedding) }
            if result != nil {
                diagnostics.tagStatus = "Inference completed"
                diagnostics.addInference(ProcessInfo.processInfo.systemUptime - started, isTag: true)
            }
            return result
        } catch {
            models = Tags()
            diagnostics.tagError = error.localizedDescription
            diagnostics.tagStatus = "Inference failed"
            return nil
        }
    }

    func encode(_ waveform: [Float]) throws -> [Float] {
        guard #available(iOS 16, *) else { throw CocoaError(.fileReadUnknown) }
        guard let url = Bundle.main.url(forResource: "MERT95M", withExtension: "mlmodelc") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let useCPU = prefersCPU || diagnostics.mertUsesCPUFallback
        do {
            return try runMERT(waveform, at: url, useCPU: useCPU)
        } catch {
            guard !useCPU, !(error is Runtime.Failure) else { throw error }
            model = nil
            diagnostics.mertUsesCPUFallback = true
            diagnostics.mertFallbackReason = error.localizedDescription
            return try runMERT(waveform, at: url, useCPU: true)
        }
    }

    @available(iOS 16, *)
    func runMERT(_ waveform: [Float], at url: URL, useCPU: Bool) throws -> [Float] {
        let label = useCPU ? "CPU" : "CPU + Neural Engine"
        let track = diagnostics.activeTrack ?? ""
        if model == nil {
            stage(track, "MERT load · " + label)
            let started = ProcessInfo.processInfo.systemUptime
            model = try mertCalls.run(timeout: 45) {
                let config = MLModelConfiguration()
                config.computeUnits = useCPU ? .cpuOnly : .cpuAndNeuralEngine
                return try MLModel(contentsOf: url, configuration: config)
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            diagnostics.mertLoadSeconds.append(elapsed)
            if diagnostics.mertLoadSeconds.count > 30 { diagnostics.mertLoadSeconds.removeFirst() }
            log(track, "MERT loaded", "\(label) · \(String(format: "%.2f", elapsed)) s")
        }
        guard let model else { throw CocoaError(.fileReadUnknown) }
        stage(track, "MERT prediction · " + label)
        let started = ProcessInfo.processInfo.systemUptime
        let result = try mertCalls.run(timeout: 20) { try Self.predictEmbedding(waveform, using: model) }
        diagnostics.addInference(ProcessInfo.processInfo.systemUptime - started, isTag: false)
        return result
    }

    static func predictEmbedding(_ waveform: [Float], using model: MLModel) throws -> [Float] {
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
