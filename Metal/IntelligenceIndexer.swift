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
    private var deepJob = 0
    private var byID: [String: Job] = [:]
    private var replayWindows: [String: [Double]] = [:]
    private var richCache: [String: IntelligenceAnalysis] = [:]
    private var richOrder: [String] = []
    private var models = MusicTagModel()
    private var priorityIDs: [String] = []
    private var neuralUnavailable = false
    private var diagnostics = IntelligenceIndexStats()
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
    private var pitchModel: MLModel?
    private let pitchURL = Bundle.main.url(forResource: "BasicPitch", withExtension: "mlmodelc")
    private var pitchUnavailable = false
    private let soundSources = Bundle.main.url(forResource: "YAMNet", withExtension: "mlmodelc").map { MusicSourceModel(url: $0) }
    private var sourceUnavailable = false
    private let vocalSeparator = Bundle.main.url(forResource: "OpenUnmixVocals", withExtension: "mlmodelc")
        .map { VocalSeparator(compiled: $0) }
    private var vocalUnavailable = false
    private var root: URL?
    private var report: ((String, IntelligenceAnalysis) -> Void)?

    func update(urls: [URL], root: URL, report: @escaping (String, IntelligenceAnalysis) -> Void) {
        queue.async {
            self.root = root
            self.report = report
            self.nextJob = 0
            self.deepJob = 0
            self.richCache.removeAll()
            self.richOrder.removeAll()
            let fallback = self.diagnostics.mertFallbackReason
            self.diagnostics = IntelligenceIndexStats()
            self.diagnostics.mertFallbackReason = fallback
            self.diagnostics.mertUsesCPUFallback = fallback != nil
            self.diagnostics.total = urls.count
            self.neuralUnavailable = false
            self.pitchUnavailable = false
            self.sourceUnavailable = false
            self.vocalUnavailable = false
            self.jobs = urls.compactMap { url in
                guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                      let size = values.fileSize, let modified = values.contentModificationDate else {
                    self.diagnostics.skipped[url.lastPathComponent] = "File size or modification date unavailable"
                    return nil
                }
                return Job(url: url, size: size, modified: modified)
            }
            self.byID = Dictionary(self.jobs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            self.replayWindows = self.replayWindows.filter { self.byID[$0.key] != nil }
            self.priorityIDs = self.priorityIDs.filter { self.byID[$0] != nil }
            self.diagnostics.eligible = self.jobs.count
            self.prepareDirectory()
            let live = Set(urls.compactMap { self.cacheURL(for: $0.lastPathComponent)?.lastPathComponent })
            if let files = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
                for file in files where file.pathExtension == "mert" && !live.contains(file.lastPathComponent) {
                    try? FileManager.default.removeItem(at: file)
                }
            }
            // Cache hydration has no inference and must work even during Low
            // Power Mode or before the scene activation event arrives.
            for job in self.jobs {
                autoreleasepool {
                    if let cached = self.read(job) { self.publish(cached, id: job.id) }
                }
            }
            self.schedule()
        }
    }

    func setEnabled(_ enabled: Bool) {
        setForegroundPermission(enabled)
        queue.async {
            self.enabled = enabled
            if !enabled {
                self.releaseModels()
                self.richCache.removeAll()
                self.richOrder.removeAll()
            }
            self.schedule()
        }
    }

    func reset() {
        setForegroundPermission(false)
        queue.async {
            self.enabled = false
            self.releaseModels()
            self.nextJob = 0
            self.deepJob = 0
            self.richCache.removeAll()
            self.richOrder.removeAll()
            self.replayWindows.removeAll()
            self.priorityIDs.removeAll()
            self.neuralUnavailable = false
            self.pitchUnavailable = false
            self.sourceUnavailable = false
            self.vocalUnavailable = false
            let total = self.diagnostics.total
            let skipped = self.diagnostics.skipped
            self.diagnostics = IntelligenceIndexStats()
            self.diagnostics.total = total
            self.diagnostics.eligible = self.jobs.count
            self.diagnostics.skipped = skipped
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
        guard enabled, !scheduled else { return }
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

    func prioritizeReplay(id: String, range: ListeningRange) {
        queue.async {
            guard self.byID[id] != nil else { return }
            let midpoint = (range.start + range.end) / 2
            var windows = self.replayWindows[id] ?? []
            let start = max(0, midpoint - 1.5)
            guard !windows.contains(where: { abs($0 - start) < 0.08 }) else { return }
            windows.append(start)
            self.replayWindows[id] = Array(windows.suffix(6))
            self.schedule()
        }
    }

    func prioritizeTrack(id: String) {
        queue.async {
            guard self.byID[id] != nil else { return }
            self.priorityIDs.removeAll { $0 == id }
            self.priorityIDs.insert(id, at: 0)
            self.schedule()
        }
    }

    func loadDetails(id: String, completion: @escaping (IntelligenceAnalysis?) -> Void) {
        queue.async {
            let result = self.byID[id].flatMap { self.read($0) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func inspect(ids: [String], embedding: [Float], completion: @escaping ([IntelligenceFragmentMatch]) -> Void) {
        queue.async {
            // Read only a shortlist, one record at a time. Nothing is sent off-device.
            let result = ids.prefix(16).flatMap { id -> [IntelligenceFragmentMatch] in
                self.byID[id].flatMap { self.read($0) }?.segments.map { segment in
                    IntelligenceFragmentMatch(trackID: id, start: segment.start, end: segment.end,
                        similarity: MetalIntelligence.dot(embedding, segment.embedding))
                } ?? []
            }
            DispatchQueue.main.async { completion(Array(result.sorted { $0.similarity > $1.similarity }.prefix(8))) }
        }
    }

    func snapshot(_ completion: @escaping (IntelligenceIndexStats) -> Void) {
        queue.async {
            var result = self.diagnostics
            result.mertLoaded = self.model != nil
            result.tagsLoaded = self.models.isLoaded
            if Bundle.main.url(forResource: "MERT95M", withExtension: "mlmodelc") == nil {
                result.mertStatus = "Missing compiled model"
            }
            if Bundle.main.url(forResource: "MusicTags", withExtension: "mlmodelc") == nil
                || MusicTagModel.manifest == nil {
                result.tagStatus = "Missing compiled model or manifest"
            }
            if self.pitchURL == nil { result.pitchStatus = "Missing compiled model" }
            result.vocalLoaded = self.vocalSeparator?.isLoaded
            if self.vocalSeparator == nil { result.vocalStatus = "Missing compiled model" }
            result.soundSourceLoaded = self.soundSources?.loaded
            if self.soundSources == nil || MusicSourceModel.manifest == nil {
                result.soundSourceStatus = "Missing compiled model or manifest"
            }
            result.cacheEntries = self.richCache.count
            result.pauseReason = self.pauseReason
            if let root = self.root, let files = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.fileSizeKey]) {
                result.indexBytes = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private var pauseReason: String? {
        if !enabled { return "App inactive or memory pressure" }
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return "Low Power Mode" }
        if ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue { return "Thermal limit" }
        return nil
    }

    private func releaseModels() {
        model = nil
        models.release()
        pitchModel = nil
        soundSources?.release()
        vocalSeparator?.release()
    }

    private func remember(_ result: IntelligenceAnalysis, id: String) {
        richOrder.removeAll { $0 == id }
        richOrder.append(id)
        richCache[id] = result
        while richOrder.count > 5, let first = richOrder.first {
            richOrder.removeFirst()
            richCache.removeValue(forKey: first)
        }
    }

    private func read(_ job: Job) -> IntelligenceAnalysis? {
        if let cached = richCache[job.id] { return cached }
        guard let url = cacheURL(for: job.id),
              let bytes = try? Data(contentsOf: url, options: .mappedIfSafe), bytes.count < 32_000_000,
              let result = try? PropertyListDecoder().decode(IntelligenceAnalysis.self, from: bytes),
              result.revision == IntelligenceAnalysis.revision, result.size == job.size, result.modified == job.modified,
              result.embedding.count == 1536 || result.embedding.isEmpty else { return nil }
        remember(result, id: job.id)
        return result
    }

    private func persist(_ result: IntelligenceAnalysis, for job: Job) throws {
        let values = try job.url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        guard values.fileSize == job.size, values.contentModificationDate == job.modified,
              let output = cacheURL(for: job.id) else { throw CocoaError(.fileReadCorruptFile) }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        var options: Data.WritingOptions = .atomic
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try encoder.encode(result).write(to: output, options: options)
        remember(result, id: job.id)
    }

    private func probesCurrent(_ result: IntelligenceAnalysis) -> Bool {
        guard let revision = MusicTagModel.manifest?.revision, diagnostics.tagError == nil else { return true }
        return result.probeRevision == revision && result.segments.allSatisfy { $0.tags != nil }
    }

    private func fragmentsCurrent(_ result: IntelligenceAnalysis) -> Bool {
        result.segments.isEmpty || result.fragmentRevision == FragmentRetrieval.revision || FragmentRetrieval.matrix == nil
    }

    private func surveyCurrent(_ result: IntelligenceAnalysis) -> Bool {
        guard let duration = result.duration else { return false }
        let completed = result.survey?.dspComplete ?? ((result.survey?.coveredUntil ?? 0) >= duration - 0.02)
        return completed && result.survey?.rhythmRevision == MusicDSP.rhythmRevision
            && result.survey?.loudnessComplete == true && probesCurrent(result) && fragmentsCurrent(result)
    }

    private func detailCurrent(_ result: IntelligenceAnalysis) -> Bool {
        let audioDuration = result.duration ?? 0
        let mertComplete = neuralUnavailable || (result.detailCursor ?? 0) >= audioDuration
        let pitch = result.survey?.transcription
        let pitchComplete = pitchUnavailable || pitchURL == nil || audioDuration <= 0.001
            || (pitch?.revision == TranscribedMusic.revision
                && Double(pitch?.checkpoint ?? 0) / MusicNoteDecoder.sampleRate >= audioDuration - 0.0001)
        let sourcesComplete: Bool
        if let manifest = MusicSourceModel.manifest, soundSources != nil, !sourceUnavailable {
            let sources = result.survey?.soundSources
            sourcesComplete = audioDuration <= 0.001 || (sources?.revision == manifest.revision
                && (sources?.cursor ?? 0) >= audioDuration - 0.0001)
        } else {
            sourcesComplete = true
        }
        let vocal = result.survey?.vocal
        let vocalComplete = vocalUnavailable || vocalSeparator == nil || soundSources == nil || sourceUnavailable
            || MusicSourceModel.manifest?.labels.contains(where: { $0.name == "voice" }) != true
            || (vocal?.revision == VocalAnalysis.revision && (vocal?.cursor ?? 0) >= audioDuration - 0.0001)
        return mertComplete && pitchComplete && sourcesComplete && vocalComplete
    }

    private func runOne() {
        guard enabled else { releaseModels(); return }
        let isSurvey = jobs.indices.contains(nextJob)
        let replayID = neuralUnavailable ? nil : replayWindows.keys.sorted().first
        let replay = replayID.flatMap { byID[$0] }
        let priority = priorityIDs.first.flatMap { byID[$0] }
        let special = replay ?? priority
        guard let job = special ?? (isSurvey ? jobs[nextJob] : jobs.indices.contains(deepJob) ? jobs[deepJob] : nil) else {
            releaseModels()
            return
        }
        let cached = read(job)
        if special == nil, isSurvey, let cached, surveyCurrent(cached) {
            nextJob += 1
            publish(cached, id: job.id)
            schedule(delay: 0.004)
            return
        }
        if special == nil, !isSurvey, cached.map(detailCurrent) ?? true {
            deepJob += 1
            schedule(delay: 0.004)
            return
        }
        guard canAnalyze else { releaseModels(); schedule(delay: 8); return }
        let surveyNeeded = cached.map { !surveyCurrent($0) } ?? true
        let surveying = special == nil ? isSurvey : surveyNeeded
        let start = ProcessInfo.processInfo.systemUptime
        do {
            let result = try autoreleasepool { try analyze(job, previous: cached,
                surveying: surveying, replay: replay == nil ? [] : replayWindows[job.id] ?? []) }
            try persist(result, for: job)
            diagnostics.record(id: job.id, duration: ProcessInfo.processInfo.systemUptime - start, result: result)
            if replay != nil {
                // Retry after a thermal/foreground pause. Persisted windows
                // will be deduplicated when this request resumes.
                if canAnalyze && !neuralUnavailable { replayWindows.removeValue(forKey: job.id) }
            }
            else if priority != nil {
                if surveyCurrent(result), detailCurrent(result) {
                    priorityIDs.removeAll { $0 == job.id }
                }
            }
            else if isSurvey, surveyCurrent(result) { nextJob += 1 }
            else if !isSurvey, detailCurrent(result) { deepJob += 1 }
            publish(result, id: job.id)
        } catch {
            let message = String(describing: error)
            logger.error("Audio indexing failed: \(message, privacy: .private)")
            diagnostics.errors.append(IntelligenceIndexError(trackID: job.id, error: message))
            diagnostics.errorCount += 1
            diagnostics.errors = Array(diagnostics.errors.suffix(50))
            diagnostics.skipped[job.id] = message
            if replay != nil { replayWindows.removeValue(forKey: job.id) }
            else if priority != nil { priorityIDs.removeAll { $0 == job.id } }
            else if isSurvey { nextJob += 1 }
            else { deepJob += 1 }
        }
        schedule(delay: isSurvey ? 0.08 : 0.28)
    }

    private func publish(_ result: IntelligenceAnalysis, id: String) {
        diagnostics.coverage[id] = IntelligenceCoverage(result)
        let callback = report
        let summary = result.globalOnly
        DispatchQueue.main.async { callback?(id, summary) }
    }

    private func analyze(_ job: Job, previous: IntelligenceAnalysis?, surveying: Bool, replay: [Double]) throws -> IntelligenceAnalysis {
        let file = try AVAudioFile(forReading: job.url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let rate = file.processingFormat.sampleRate
        guard rate.isFinite, rate >= 8000, rate <= 384_000, file.length > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let duration = Double(file.length) / rate
        var survey = previous?.survey ?? MusicSurvey()
        var segments = previous?.segments ?? []
        var cursor = previous?.detailCursor ?? 0
        let before = cursor
        let revision = MusicTagModel.manifest?.revision
        if surveying, previous?.probeRevision != revision {
            for i in segments.indices { segments[i].tags = nil }
        }
        if surveying, survey.dspComplete != true {
            var checkpoint = (survey.slices.last?.start ?? -3) + 3
            for time in stride(from: checkpoint, to: duration - 0.005, by: 3).prefix(12) {
                guard canAnalyze else { break }
                let window = try autoreleasepool { try Self.decode(file, start: time) }
                guard let slice = MusicDSP.slice(samples: window.samples, start: time, stereo: window.stereoSideEnergy) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                survey.slices.append(slice)
                checkpoint = time + 3
            }
            // A decoder can legitimately emit fewer samples near EOF (for
            // example converter priming or a partial codec packet). Completion
            // follows the processed window grid; coverage stays measured.
            if checkpoint >= duration - 0.005, !survey.slices.isEmpty {
                survey.dspComplete = true
                MusicDSP.complete(&survey)
            }
        }
        if surveying, survey.dspComplete == true, survey.rhythmRevision != MusicDSP.rhythmRevision {
            MusicDSP.complete(&survey, neural: segments)
        }
        if surveying, survey.loudnessComplete != true {
            try advanceLoudness(file, survey: &survey)
        }
        var starts = replay.map { min(max(0, duration - 3), max(0, $0)) }
        if !surveying && starts.isEmpty {
            // 0.5 s overlap avoids losing context exactly on a window edge.
            for _ in 0..<4 where !neuralUnavailable && cursor < duration && canAnalyze {
                let time = cursor
                if let segment = try measureSegment(file, at: time, duration: duration, existing: segments) { segments.append(segment) }
                cursor += 2.5
            }
        } else {
            if segments.isEmpty {
                starts += Array(IntelligenceAudio.windows(duration: duration).enumerated().filter { $0.offset % 3 == 0 }.map(\.element))
            }
            if revision != nil && (survey.dspComplete ?? (survey.coveredUntil >= duration - 0.02)) {
                for index in segments.indices.filter({ segments[$0].tags == nil }).prefix(12) where canAnalyze {
                    segments[index].tags = tag(segments[index].embedding)
                }
            }
            for time in starts where canAnalyze {
                if let segment = try measureSegment(file, at: time, duration: duration, existing: segments) { segments.append(segment) }
            }
        }
        segments.sort { $0.start < $1.start }
        if before < duration && cursor >= duration && (survey.dspComplete ?? (survey.coveredUntil >= duration - 0.02)) {
            MusicDSP.complete(&survey, neural: segments)
        }
        if survey.loudnessComplete == true, let lufs = survey.loudness?.integrated(),
           !survey.descriptors.contains(where: { $0.id == IntegratedLoudness.descriptorID }) {
            survey.descriptors.append(MusicDescriptor(id: IntegratedLoudness.descriptorID,
                value: lufs, source: IntegratedLoudness.source))
        }
        if !surveying && starts.isEmpty, !pitchUnavailable, let pitchURL {
            advancePitch(file, duration: duration, survey: &survey, modelURL: pitchURL)
        }
        if let transcription = survey.transcription {
            survey.descriptors.removeAll { $0.source == "Basic Pitch" }
            survey.descriptors += transcription.descriptors()
        }
        if !surveying && starts.isEmpty, !sourceUnavailable, let soundSources, let manifest = MusicSourceModel.manifest {
            advanceSources(file, duration: duration, survey: &survey, classifier: soundSources, manifest: manifest)
        }
        let manifest = MusicSourceModel.manifest
        let detected = manifest.flatMap { survey.soundSources?.descriptors($0) } ?? []
        if !surveying, starts.isEmpty, !sourceUnavailable, !vocalUnavailable,
           let vocalSeparator, let manifest,
           let timeline = survey.soundSources, timeline.cursor >= duration - 0.0001 {
            advanceVocal(file, duration: duration, survey: &survey, timeline: timeline,
                         manifest: manifest, separator: vocalSeparator)
        }
        if let vocal = survey.vocal {
            survey.descriptors.removeAll { VocalAnalysis.ids.contains($0.id) }
            survey.descriptors += vocal.descriptors()
        }
        for index in survey.sections.indices {
            let section = survey.sections[index]
            let inside = segments.filter { $0.start < section.end && $0.end > section.start }
            survey.sections[index].embedding = aggregate(inside)
            let observed = manifest.flatMap {
                survey.soundSources?.descriptors($0, from: section.start, through: section.end)
            } ?? []
            let tags = MusicSourceTimeline.merge(MusicTagModel.average(inside), observed)
            let notes = survey.transcription?.descriptors(from: section.start, through: section.end) ?? []
            let voice = survey.vocal?.descriptors(from: section.start, through: section.end) ?? []
            survey.sections[index] = MusicSection(start: section.start, end: section.end,
                boundaryStrength: section.boundaryStrength, repeatedSection: section.repeatedSection,
                descriptors: section.descriptors.filter { $0.source == "DSP" } + tags + notes + voice,
                embedding: survey.sections[index].embedding, boundarySource: section.boundarySource)
        }
        var anchors = previous?.fragmentAnchors
        var fragmentRevision = previous?.fragmentRevision
        if !segments.isEmpty, let projection = FragmentRetrieval.matrix {
            let changed = fragmentRevision != FragmentRetrieval.revision || segments.count != (previous?.segments.count ?? 0)
            if changed {
                if fragmentRevision != FragmentRetrieval.revision {
                    for i in segments.indices { segments[i].fragmentSignature = nil }
                }
                for i in segments.indices where segments[i].fragmentSignature == nil {
                    segments[i].fragmentSignature = FragmentRetrieval.signature(segments[i].embedding, matrix: projection)
                }
                anchors = FragmentRetrieval.anchors(segments.compactMap { segment in
                    segment.fragmentSignature.map { FragmentAnchor(start: segment.start, end: segment.end, signature: $0) }
                })
                fragmentRevision = FragmentRetrieval.revision
            }
        }
        return IntelligenceAnalysis(revision: IntelligenceAnalysis.revision, size: job.size, modified: job.modified,
            embedding: aggregate(segments) ?? [], segments: segments, survey: survey,
            detailCursor: cursor, duration: duration, probeRevision: revision,
            tags: MusicSourceTimeline.merge(MusicTagModel.average(segments), detected),
            fragmentRevision: fragmentRevision, fragmentAnchors: anchors)
    }

    private func advanceVocal(_ file: AVAudioFile, duration: Double, survey: inout MusicSurvey,
                              timeline: MusicSourceTimeline, manifest: MusicSourceManifest, separator: VocalSeparator) {
        guard #available(iOS 16, *),
              let label = manifest.labels.firstIndex(where: { $0.name == "voice" }) else {
            vocalUnavailable = true
            diagnostics.vocalStatus = "A compatible on-device vocal classifier is unavailable"
            return
        }
        var state = survey.vocal.flatMap { $0.revision == VocalAnalysis.revision ? $0 : nil } ?? VocalAnalysis()
        guard (1...2).contains(file.processingFormat.channelCount) else {
            state.cursor = duration
            survey.vocal = state
            diagnostics.vocalStatus = "Vocal separation accepts mono and stereo PCM"
            return
        }
        let analysisLength = Double(VocalSeparator.samples) / VocalSeparator.sampleRate
        let threshold = manifest.labels[label].threshold
        for _ in 0..<3 where canAnalyze && state.cursor < duration - 0.0001 {
            let lower = state.cursor
            let upper = min(duration, lower + 12)
            state.cursor = upper
            let candidates = timeline.frames.filter { frame in
                frame.start >= lower && frame.start < upper && frame.activations.indices.contains(label)
            }
            guard let selected = candidates.max(by: { $0.activations[label] < $1.activations[label] }),
                  selected.activations[label] >= threshold else { continue }
            let center = (selected.start + selected.end) / 2
            let start = min(max(0, duration - analysisLength), max(0, center - analysisLength / 2))
            guard !state.windows.contains(where: { abs(($0.start - Double(VocalSeparator.fftSize / 2) / VocalSeparator.sampleRate) - start) < 0.1 })
            else { continue }
            let pcm: [[Float]]
            do {
                pcm = try VocalSeparator.decodeStereo(file, start: start)
            } catch {
                diagnostics.vocalStatus = "PCM unavailable for vocal separation: " + error.localizedDescription
                continue
            }
            do {
                let began = ProcessInfo.processInfo.systemUptime
                if let value = try autoreleasepool(invoking: { try separator.estimate(pcm, start: start) }) {
                    state.windows.append(value)
                }
                var windowTimes = diagnostics.vocalWindowSeconds ?? []
                windowTimes.append(ProcessInfo.processInfo.systemUptime - began)
                if windowTimes.count > 512 { windowTimes.removeFirst(128) }
                diagnostics.vocalWindowSeconds = windowTimes
                if let value = separator.lastPredictionSeconds {
                    var modelTimes = diagnostics.vocalInferenceSeconds ?? []
                    modelTimes.append(value)
                    if modelTimes.count > 512 { modelTimes.removeFirst(128) }
                    diagnostics.vocalInferenceSeconds = modelTimes
                }
                diagnostics.vocalStatus = "Inference completed"
                break
            } catch {
                vocalUnavailable = true
                diagnostics.vocalStatus = "Inference failed: " + error.localizedDescription
                break
            }
        }
        if state.cursor >= duration, state.windows.isEmpty, !vocalUnavailable {
            diagnostics.vocalStatus = "No qualifying vocal window"
        }
        survey.vocal = state
    }

    private func advanceSources(_ file: AVAudioFile, duration: Double, survey: inout MusicSurvey,
                                classifier: MusicSourceModel, manifest: MusicSourceManifest) {
        guard #available(iOS 16, *) else {
            sourceUnavailable = true
            diagnostics.soundSourceStatus = "Requires iOS 16"
            return
        }
        var state = survey.soundSources.flatMap { $0.revision == manifest.revision ? $0 : nil }
            ?? MusicSourceTimeline(revision: manifest.revision)
        for _ in 0..<12 where canAnalyze && state.cursor < duration - 0.0001 {
            let from = state.cursor
            let to = min(duration, from + MusicSourceModel.seconds)
            let wave: [Float]
            do {
                wave = try Self.decode(file, start: from, sampleRate: MusicSourceModel.sampleRate,
                    sampleCount: MusicSourceModel.samples).samples
            } catch {
                diagnostics.soundSourceStatus = "PCM window unavailable: " + error.localizedDescription
                state.cursor = to
                continue
            }
            do {
                try autoreleasepool {
                    guard wave.count >= 4_000 else { return }
                    let started = ProcessInfo.processInfo.systemUptime
                    let activations = try classifier.predict(wave, labels: manifest.labels)
                    let elapsed = ProcessInfo.processInfo.systemUptime - started
                    state.frames.append(.init(start: from, end: min(to, from + Double(wave.count) / MusicSourceModel.sampleRate),
                                               activations: activations))
                    var measurements = diagnostics.soundSourceInferenceSeconds ?? []
                    measurements.append(elapsed)
                    if measurements.count > 512 { measurements.removeFirst(128) }
                    diagnostics.soundSourceInferenceSeconds = measurements
                    diagnostics.soundSourceStatus = "Inference completed"
                }
            } catch {
                sourceUnavailable = true
                diagnostics.soundSourceStatus = "Inference failed: " + error.localizedDescription
                break
            }
            state.cursor = to
        }
        survey.soundSources = state
    }

    private func advancePitch(_ file: AVAudioFile, duration: Double, survey: inout MusicSurvey, modelURL: URL) {
        var state = survey.transcription.flatMap { $0.revision == TranscribedMusic.revision ? $0 : nil } ?? TranscribedMusic()
        let sampleCount = Int((duration * MusicNoteDecoder.sampleRate).rounded(.down))
        for _ in 0..<8 where canAnalyze && state.checkpoint < sampleCount {
            do {
                try autoreleasepool {
                    if pitchModel == nil {
                        let config = MLModelConfiguration()
                        config.computeUnits = .cpuOnly
                        pitchModel = try MLModel(contentsOf: modelURL, configuration: config)
                    }
                    guard let pitchModel else { throw CocoaError(.fileNoSuchFile) }
                    let origin = state.checkpoint - MusicNoteDecoder.context
                    let decoded = try Self.decode(file, start: Double(max(0, origin)) / MusicNoteDecoder.sampleRate,
                        sampleRate: MusicNoteDecoder.sampleRate, sampleCount: MusicNoteDecoder.samplesPerWindow - max(0, -origin))
                    var samples = Array(repeating: Float(0), count: max(0, -origin)) + decoded.samples
                    samples += Array(repeating: 0, count: MusicNoteDecoder.samplesPerWindow - samples.count)
                    let start = ProcessInfo.processInfo.systemUptime
                    let (notes, attacks) = try Self.pitchActivations(samples, using: pitchModel)
                    let elapsed = ProcessInfo.processInfo.systemUptime - start
                    var times = diagnostics.pitchInferenceSeconds ?? []
                    times.append(elapsed)
                    if times.count > 512 { times.removeFirst(128) }
                    diagnostics.pitchInferenceSeconds = times
                    diagnostics.pitchStatus = "Inference completed"
                    let end = min(sampleCount, state.checkpoint + MusicNoteDecoder.windowAdvance)
                    state.append(MusicNoteDecoder.decode(activations: notes, onsets: attacks,
                        start: state.checkpoint, end: end), through: end)
                }
            } catch {
                pitchUnavailable = true
                diagnostics.pitchStatus = "Inference failed: " + error.localizedDescription
                break
            }
        }
        survey.transcription = state
    }

    static func pitchActivations(_ samples: [Float], using model: MLModel) throws -> ([Float], [Float]) {
        guard samples.count == MusicNoteDecoder.samplesPerWindow else { throw CocoaError(.fileReadCorruptFile) }
        let tensor = try MLMultiArray(shape: [1, NSNumber(value: samples.count), 1], dataType: .float32)
        let destination = tensor.dataPointer.bindMemory(to: Float.self, capacity: samples.count)
        samples.withUnsafeBufferPointer { source in
            if let pointer = source.baseAddress { destination.update(from: pointer, count: source.count) }
        }
        let input = try MLDictionaryFeatureProvider(dictionary: ["input_2": MLFeatureValue(multiArray: tensor)])
        let outputs = try model.prediction(from: input)
        func matrix(_ name: String) throws -> [Float] {
            guard let value = outputs.featureValue(for: name)?.multiArrayValue,
                  value.shape.map({ $0.intValue }) == [1, MusicNoteDecoder.frameCount, MusicNoteDecoder.pitches] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return (0..<value.count).map { value[$0].floatValue }
        }
        return try (matrix("Identity_1"), matrix("Identity_2"))
    }

    private func advanceLoudness(_ file: AVAudioFile, survey: inout MusicSurvey) throws {
        let format = file.processingFormat
        let channelCount = Int(format.channelCount)
        guard var state = survey.loudness ?? IntegratedLoudness(rate: format.sampleRate, channels: channelCount) else {
            survey.loudnessComplete = true
            return
        }
        let capacity = AVAudioFrameCount(format.sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity),
              let values = buffer.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
        file.framePosition = AVAudioFramePosition(state.frames)
        for _ in 0..<36 where canAnalyze && file.framePosition < file.length {
            let count = min(Int64(capacity), file.length - file.framePosition)
            try file.read(into: buffer, frameCount: AVAudioFrameCount(count))
            guard buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
            for position in 0..<Int(buffer.frameLength) {
                state.consume(values[0][position], channelCount == 2 ? values[1][position] : 0)
            }
        }
        survey.loudness = state
        survey.loudnessComplete = file.framePosition >= file.length
    }

    private func aggregate(_ segments: [IntelligenceSegment]) -> [Float]? {
        guard !segments.isEmpty else { return nil }
        var sum = Array(repeating: Float(0), count: 1536)
        for segment in segments where segment.embedding.count == sum.count {
            for i in sum.indices { sum[i] += segment.embedding[i] }
        }
        return MetalIntelligence.unit(sum)
    }

    private func measureSegment(_ file: AVAudioFile, at time: Double, duration: Double,
        existing: [IntelligenceSegment]) throws -> IntelligenceSegment? {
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
            let started = ProcessInfo.processInfo.systemUptime
            let embedding: [Float]
            do {
                embedding = try encode(waveform)
            } catch {
                neuralUnavailable = true
                diagnostics.mertStatus = "Inference unavailable; DSP active: " + String(describing: error)
                return nil
            }
            diagnostics.mertStatus = "Inference completed"
            diagnostics.addInference(ProcessInfo.processInfo.systemUptime - started, isTag: false)
            return IntelligenceSegment(start: time, end: min(duration, time + Double(samples.count) / 24_000),
                embedding: embedding, rmsDBFS: 20 * log10(rms), peakDBFS: 20 * log10(peak),
                zeroCrossingRate: Float(crossing) / Float(samples.count - 1), crestFactorDB: 20 * log10(peak / rms),
                stereoSideEnergy: window.stereoSideEnergy, tags: tag(embedding))
        }
    }

    private func tag(_ embedding: [Float]) -> [MusicDescriptor]? {
        let started = ProcessInfo.processInfo.systemUptime
        do {
            let result = try models.predict(embedding)
            if result != nil {
                diagnostics.tagStatus = "Inference completed"
                diagnostics.addInference(ProcessInfo.processInfo.systemUptime - started, isTag: true)
            }
            return result
        } catch {
            diagnostics.tagError = String(describing: error)
            diagnostics.tagStatus = "Inference failed"
            return nil
        }
    }

    static func decode(_ file: AVAudioFile, start: Double,
                       sampleRate: Double = IntelligenceAudio.sampleRate,
                       sampleCount: Int = IntelligenceAudio.sampleCount) throws -> AudioWindow {
        let rate = file.processingFormat.sampleRate
        let channelCount = Int(file.processingFormat.channelCount)
        guard channelCount > 0, channelCount <= 8 else { throw CocoaError(.fileReadCorruptFile) }
        let offset = (start * rate).rounded(.down)
        file.framePosition = offset < Double(file.length) ? AVAudioFramePosition(offset) : file.length
        let frameCount = min(file.length - file.framePosition, Int64(ceil(rate * Double(sampleCount) / sampleRate)))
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
        if rate == sampleRate {
            let count = min(Int(input.frameLength), sampleCount)
            return AudioWindow(samples: Array(UnsafeBufferPointer(start: destination, count: count)),
                stereoSideEnergy: stereoSideEnergy)
        }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let converter = AVAudioConverter(from: mono, to: format),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleCount)) else {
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
        guard let url = Bundle.main.url(forResource: "MERT95M", withExtension: "mlmodelc") else {
            throw CocoaError(.fileNoSuchFile)
        }
        func load(_ devices: MLComputeUnits) throws -> MLModel {
            let config = MLModelConfiguration()
            config.computeUnits = devices
            return try MLModel(contentsOf: url, configuration: config)
        }
        let tensor = try MLMultiArray(shape: [1, NSNumber(value: waveform.count)], dataType: .float32)
        let destination = tensor.dataPointer.bindMemory(to: Float.self, capacity: waveform.count)
        waveform.withUnsafeBufferPointer { input in
            if let start = input.baseAddress { destination.update(from: start, count: input.count) }
        }
        let features = try MLDictionaryFeatureProvider(dictionary: ["waveform": MLFeatureValue(multiArray: tensor)])
        func predict(_ model: MLModel) throws -> [Float] {
            guard let output = try model.prediction(from: features).featureValue(for: "embedding")?.multiArrayValue,
                  output.count == 1536 else { throw CocoaError(.fileReadCorruptFile) }
            let values = (0..<output.count).map { output[$0].floatValue }
            let lower = MetalIntelligence.unit(Array(values.prefix(768)))
            let upper = MetalIntelligence.unit(Array(values.suffix(768)))
            guard lower.count == 768, upper.count == 768 else { throw CocoaError(.fileReadCorruptFile) }
            return MetalIntelligence.unit(lower + upper)
        }
        let tryCPU = diagnostics.mertUsesCPUFallback
        do {
            let current = try model ?? load(tryCPU ? .cpuOnly : .cpuAndNeuralEngine)
            model = current
            return try predict(current)
        } catch {
            guard !tryCPU else { throw error }
            model = nil
            diagnostics.mertUsesCPUFallback = true
            diagnostics.mertFallbackReason = String(describing: error)
            let cpu = try load(.cpuOnly)
            model = cpu
            return try predict(cpu)
        }
    }
}

/// Compact logistic probes trained on MTG-Jamendo labels. Input is the exact
/// normalized MERT vector already used by the recommender.
final class MusicTagModel {
    static let manifest: MusicTagManifest? = {
        guard let url = Bundle.main.url(forResource: "MusicTags", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(MusicTagManifest.self, from: data)
    }()
    private static let validationReliability: [String: Float] = Dictionary(
        uniqueKeysWithValues: (manifest?.metrics ?? []).compactMap { entry in
            entry.validation["AUROC"].map { (entry.label, Float(max(0, 2 * $0 - 1))) }
        })
    private static let emotionSource = manifest?.emotion?.dataset.contains("/DEAM/") == true ? "DEAM / MERT" : "MERP / MERT"
    private static let emotionReliability: [String: Float] = Dictionary(uniqueKeysWithValues:
        (manifest?.emotion?.metrics ?? []).map { ($0.label, Float(max(0, $0.concordance) * 0.75)) })
    private var model: MLModel?
    var isLoaded: Bool { model != nil }

    func release() { model = nil }

    func predict(_ vector: [Float]) throws -> [MusicDescriptor]? {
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

    static func values(_ output: MLFeatureProvider, key: String) -> [Float] {
        guard let array = output.featureValue(for: key)?.multiArrayValue else { return [] }
        return (0..<array.count).map { array[$0].floatValue }
    }

    static func predict(_ model: MLModel, vector: [Float]) throws -> MLFeatureProvider {
        guard vector.count == 1536 else { throw CocoaError(.fileReadCorruptFile) }
        let embedding = try MLMultiArray(shape: [1, 1536], dataType: .float32)
        let to = embedding.dataPointer.bindMemory(to: Float.self, capacity: vector.count)
        vector.withUnsafeBufferPointer { buffer in
            if let start = buffer.baseAddress { to.update(from: start, count: buffer.count) }
        }
        let input = try MLDictionaryFeatureProvider(dictionary: ["embedding": MLFeatureValue(multiArray: embedding)])
        return try model.prediction(from: input)
    }

    static func average(_ segments: [IntelligenceSegment]) -> [MusicDescriptor] {
        var sums: [String: (sum: Float, count: Int)] = [:]
        for segment in segments {
            for tag in segment.tags ?? [] {
                let previous = sums[tag.id] ?? (0, 0)
                sums[tag.id] = (previous.sum + tag.value, previous.count + 1)
            }
        }
        let means = sums.sorted { $0.key < $1.key }.map {
            MusicDescriptor(id: $0.key, value: $0.value.sum / Float($0.value.count),
                source: Self.emotionReliability[$0.key] == nil ? "MTG-Jamendo / MERT" : Self.emotionSource,
                confidence: Self.validationReliability[$0.key] ?? Self.emotionReliability[$0.key])
        }
        return means + MusicMoodDynamics.summarize(segments, labels: manifest?.temporalEmotionLabels ?? [])
    }
}
