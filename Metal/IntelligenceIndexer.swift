import AVFoundation
import CoreML
import CryptoKit
import os

/// Single worker, short PCM windows, no audio session or playback engine changes.
final class IntelligenceIndexer {
    struct AudioWindow {
        let samples: [Float]
        let stereoSideEnergy: Float?
    }

    private struct Job {
        let url: URL
        let size: Int
        let modified: Date
        var id: String { url.lastPathComponent }
    }

    private let queue = DispatchQueue(label: "metal.intelligence.index", qos: .utility)
    private let logger = Logger(subsystem: "Metal", category: "Intelligence")
    private var jobs: [Job] = []
    private var nextJob = 0
    private var scheduled = false
    private var enabled = false
    private let permissionLock = NSLock()
    private var foregroundPermission = false

    private func setForegroundPermission(_ allowed: Bool) {
        permissionLock.lock()
        foregroundPermission = allowed
        permissionLock.unlock()
    }
    private var model: MLModel?
    private var root: URL?
    private var report: ((String, IntelligenceAnalysis) -> Void)?

    func update(urls: [URL], root: URL, report: @escaping (String, IntelligenceAnalysis) -> Void) {
        queue.async {
            self.root = root
            self.report = report
            self.nextJob = 0
            self.jobs = urls.compactMap { url in
                guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                      let size = values.fileSize, let modified = values.contentModificationDate else { return nil }
                return Job(url: url, size: size, modified: modified)
            }
            self.prepareDirectory()
            let live = Set(self.jobs.compactMap { self.cacheURL(for: $0.id)?.lastPathComponent })
            if let files = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
                for file in files where file.pathExtension == "mert" && !live.contains(file.lastPathComponent) {
                    try? FileManager.default.removeItem(at: file)
                }
            }
            self.schedule()
        }
    }

    func setEnabled(_ enabled: Bool) {
        setForegroundPermission(enabled)
        queue.async {
            self.enabled = enabled
            if !enabled { self.model = nil }
            self.schedule()
        }
    }

    func reset() {
        setForegroundPermission(false)
        queue.async {
            self.enabled = false
            self.model = nil
            self.nextJob = 0
            if let root = self.root { try? FileManager.default.removeItem(at: root) }
            self.prepareDirectory()
        }
    }

    private func prepareDirectory() {
        guard var root else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)
    }

    private func cacheURL(for id: String) -> URL? {
        let key = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return root?.appendingPathComponent(key).appendingPathExtension("mert")
    }

    private func schedule(delay: Double = 0) {
        guard enabled, !scheduled, #available(iOS 16, *),
              Bundle.main.url(forResource: "MERT95M", withExtension: "mlmodelc") != nil else { return }
        scheduled = true
        queue.asyncAfter(deadline: .now() + delay) {
            self.scheduled = false
            self.runOne()
        }
    }

    private var canAnalyze: Bool {
        permissionLock.lock()
        let foreground = foregroundPermission
        permissionLock.unlock()
        let info = ProcessInfo.processInfo
        return foreground && !info.isLowPowerModeEnabled && info.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
    }

    private func runOne() {
        guard enabled, jobs.indices.contains(nextJob) else {
            model = nil
            return
        }
        let job = jobs[nextJob]
        guard let output = cacheURL(for: job.id) else { return }
        var computed = false
        let analysis: IntelligenceAnalysis
        if let bytes = try? Data(contentsOf: output, options: .mappedIfSafe), bytes.count < 256_000,
           let cached = try? PropertyListDecoder().decode(IntelligenceAnalysis.self, from: bytes),
           cached.revision == IntelligenceAnalysis.revision, cached.size == job.size, cached.modified == job.modified,
           (cached.embedding.count == 1536 || (cached.embedding.isEmpty && cached.segments.isEmpty)) {
            analysis = cached
        } else {
            guard canAnalyze else {
                model = nil
                schedule(delay: 12)
                return
            }
            let start = ProcessInfo.processInfo.systemUptime
            do {
                guard let result = try autoreleasepool(invoking: { try analyze(job) }) else {
                    schedule(delay: 12)
                    return
                }
                let values = try job.url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                guard values.fileSize == job.size, values.contentModificationDate == job.modified else {
                    nextJob += 1
                    schedule()
                    return
                }
                let encoder = PropertyListEncoder()
                encoder.outputFormat = .binary
                var options: Data.WritingOptions = .atomic
                #if os(iOS)
                options.insert(.completeFileProtectionUntilFirstUserAuthentication)
                #endif
                try encoder.encode(result).write(to: output, options: options)
                analysis = result
                computed = true
                let seconds = ProcessInfo.processInfo.systemUptime - start
                logger.debug("Indexed \(result.segments.count) segments in \(seconds, format: .fixed(precision: 2)) seconds")
            } catch {
                logger.error("Audio indexing failed: \(String(describing: error), privacy: .private)")
                nextJob += 1
                schedule(delay: 0.5)
                return
            }
        }
        nextJob += 1
        let callback = report
        DispatchQueue.main.async { callback?(job.id, analysis) }
        schedule(delay: computed ? 0.25 : 0.005)
    }

    private func analyze(_ job: Job) throws -> IntelligenceAnalysis? {
        let file = try AVAudioFile(forReading: job.url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let rate = file.processingFormat.sampleRate
        guard rate.isFinite, rate >= 8000, rate <= 384_000 else { throw CocoaError(.fileReadCorruptFile) }
        let duration = Double(file.length) / rate
        var segments: [IntelligenceSegment] = []
        for start in IntelligenceAudio.windows(duration: duration) {
            guard canAnalyze else { return nil }
            let segment = try autoreleasepool { () -> IntelligenceSegment? in
                let window = try Self.decode(file, start: start)
                let samples = window.samples
                guard samples.count >= 12_000 else { return nil }
                let squares = samples.reduce(Float(0)) { $0 + $1 * $1 }
                let rms = sqrt(squares / Float(samples.count))
                guard rms > 0.0001 else { return nil }
                let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
                let crossings = zip(samples, samples.dropFirst()).reduce(0) {
                    $0 + (($1.0 < 0) != ($1.1 < 0) ? 1 : 0)
                }
                let waveform = IntelligenceAudio.normalizedWaveform(samples)
                    + Array(repeating: 0, count: IntelligenceAudio.sampleCount - samples.count)
                let embedding = try encode(waveform)
                let rmsDB = 20 * log10(rms)
                let peakDB = 20 * log10(peak)
                return IntelligenceSegment(start: start, end: min(duration, start + Double(samples.count) / 24_000),
                    embedding: embedding, rmsDBFS: rmsDB, peakDBFS: peakDB,
                    zeroCrossingRate: Float(crossings) / Float(samples.count - 1), crestFactorDB: peakDB - rmsDB,
                    spectrum: IntelligenceSpectrum.measure(samples), stereoSideEnergy: window.stereoSideEnergy)
            }
            if let segment { segments.append(segment) }
        }
        var mean = Array(repeating: Float(0), count: 1536)
        for segment in segments {
            for i in mean.indices { mean[i] += segment.embedding[i] }
        }
        return IntelligenceAnalysis(revision: IntelligenceAnalysis.revision, size: job.size, modified: job.modified,
            embedding: segments.isEmpty ? [] : MetalIntelligence.unit(mean), segments: segments)
    }

    static func decode(_ file: AVAudioFile, start: Double) throws -> AudioWindow {
        let rate = file.processingFormat.sampleRate
        let channelCount = Int(file.processingFormat.channelCount)
        guard channelCount > 0, channelCount <= 8 else { throw CocoaError(.fileReadCorruptFile) }
        let offset = (start * rate).rounded(.down)
        file.framePosition = offset < Double(file.length) ? AVAudioFramePosition(offset) : file.length
        let frameCount = min(file.length - file.framePosition, Int64(ceil(rate * 3)))
        guard frameCount > 0,
              let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frameCount)),
              let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let input = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(frameCount)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try file.read(into: source)
        guard let channels = source.floatChannelData, let destination = input.floatChannelData?[0] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        input.frameLength = source.frameLength
        var sidePower = 0.0
        var stereoPower = 0.0
        func sanitized(_ sample: Float) -> Float { sample.isFinite ? min(8, max(-8, sample)) : 0 }
        for frame in 0..<Int(source.frameLength) {
            var sum: Float = 0
            for channel in 0..<channelCount {
                sum += sanitized(channels[channel][frame])
            }
            if channelCount == 2 {
                let left = Double(sanitized(channels[0][frame]))
                let right = Double(sanitized(channels[1][frame]))
                sidePower += (left - right) * (left - right)
                stereoPower += 2 * (left * left + right * right)
            }
            destination[frame] = sum / Float(channelCount)
        }
        let stereoSideEnergy = stereoPower > 1e-9 ? Float(sidePower / stereoPower) : nil
        if let stereoSideEnergy, stereoSideEnergy > 0.99 {
            // A near anti-phase mix can vanish during downmix. Preserve
            // the original signal from one channel in this rare case.
            for frame in 0..<Int(input.frameLength) {
                destination[frame] = sanitized(channels[0][frame])
            }
        }
        if rate == IntelligenceAudio.sampleRate {
            let count = min(Int(input.frameLength), IntelligenceAudio.sampleCount)
            return AudioWindow(samples: Array(UnsafeBufferPointer(start: destination, count: count)),
                stereoSideEnergy: stereoSideEnergy)
        }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: IntelligenceAudio.sampleRate, channels: 1),
              let converter = AVAudioConverter(from: mono, to: format),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(IntelligenceAudio.sampleCount)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var read = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            state.pointee = read ? .endOfStream : .haveData
            if read { return nil }
            read = true
            return input
        }
        if let error { throw error }
        guard status != .error, let samples = output.floatChannelData?[0] else { throw CocoaError(.fileReadCorruptFile) }
        return AudioWindow(samples: Array(UnsafeBufferPointer(start: samples, count: Int(output.frameLength))),
            stereoSideEnergy: stereoSideEnergy)
    }

    private func encode(_ waveform: [Float]) throws -> [Float] {
        guard #available(iOS 16, *) else { throw CocoaError(.fileReadUnknown) }
        if model == nil {
            guard let url = Bundle.main.url(forResource: "MERT95M", withExtension: "mlmodelc") else {
                throw CocoaError(.fileNoSuchFile)
            }
            let config = MLModelConfiguration()
            config.computeUnits = .cpuAndNeuralEngine
            model = try MLModel(contentsOf: url, configuration: config)
        }
        let tensor = try MLMultiArray(shape: [1, NSNumber(value: waveform.count)], dataType: .float32)
        let target = tensor.dataPointer.bindMemory(to: Float.self, capacity: waveform.count)
        waveform.withUnsafeBufferPointer { input in
            if let start = input.baseAddress { target.update(from: start, count: input.count) }
        }
        let features = try MLDictionaryFeatureProvider(dictionary: ["waveform": MLFeatureValue(multiArray: tensor)])
        guard let output = try model?.prediction(from: features).featureValue(for: "embedding")?.multiArrayValue,
              output.count == 1536 else { throw CocoaError(.fileReadCorruptFile) }
        let values = (0..<output.count).map { output[$0].floatValue }
        let lower = MetalIntelligence.unit(Array(values.prefix(768)))
        let upper = MetalIntelligence.unit(Array(values.suffix(768)))
        guard lower.count == 768, upper.count == 768 else { throw CocoaError(.fileReadCorruptFile) }
        return MetalIntelligence.unit(lower + upper)
    }
}
