import AVFoundation
import CoreML
import CryptoKit
import os

enum LocalAudioFiles {
    static let extensions = ["mp3", "m4a", "wav", "aac", "flac", "ogg", "wma", "aiff", "alac"]

    static func urls(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { extensions.contains($0.pathExtension.lowercased()) }
    }

    static func copy(_ source: URL, into directory: URL) throws {
        let files = FileManager.default
        let destination = directory.appendingPathComponent(source.lastPathComponent)
        guard source.standardizedFileURL != destination.standardizedFileURL else { return }
        let staging = directory.appendingPathComponent(".import-" + UUID().uuidString)
        defer { try? files.removeItem(at: staging) }
        try files.copyItem(at: source, to: staging)
        try files.setAttributes([.modificationDate: Date()], ofItemAtPath: staging.path)
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: staging, options: .usingNewMetadataOnly)
        } else {
            try files.moveItem(at: staging, to: destination)
        }
    }
}

/// An unresponsive Core ML call can outlive its deadline. Keep that call
/// isolated and do not enqueue replacement jobs behind it.
final class IntelligenceModelCall {
    enum Failure: LocalizedError {
        case timeout, stalled
        var errorDescription: String? {
            switch self {
            case .timeout: return "Core ML did not return before the analysis deadline"
            case .stalled: return "Core ML worker was unresponsive"
            }
        }
    }

    private final class Response<Value>: @unchecked Sendable {
        let finished = DispatchSemaphore(value: 0)
        var result: Result<Value, Error>?
    }

    private let queue = DispatchQueue(label: "metal.intelligence.coreml", qos: .utility)
    private var stalled = false

    func run<Value>(timeout: Double = 25, _ operation: @escaping () throws -> Value) throws -> Value {
        guard !stalled else { throw Failure.stalled }
        let response = Response<Value>()
        queue.async {
            response.result = Result { try autoreleasepool(invoking: operation) }
            response.finished.signal()
        }
        guard response.finished.wait(timeout: .now() + timeout) == .success, let result = response.result else {
            stalled = true
            throw Failure.timeout
        }
        return try result.get()
    }
}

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
    private var firstJob = 0
    private var deepJob = 0
    private var byID: [String: Job] = [:]
    private var replayWindows: [String: [Double]] = [:]
    private var richCache: [String: IntelligenceAnalysis] = [:]
    private var richOrder: [String] = []
    private var models = MusicTagModel()
    private let mertCalls = IntelligenceModelCall()
    private let tagCalls = IntelligenceModelCall()
    private let prefersCPU: Bool
    private var priorityIDs: [String] = []
    private var playbackID: String?
    private var preferPriority = true
    private var neuralUnavailable = false
    private var diagnostics = IntelligenceIndexStats()
    private let snapshotLock = NSLock()
    private var published = IntelligenceIndexStats()
    private var submittedRevision = 0
    private var workerRevision = 0
    private var scheduled: DispatchWorkItem?
    private var scheduledAt = 0.0
    private var enabled = false
    private let permissionLock = NSLock()
    private var foregroundPermission = false
    private var memoryResumeAt = 0.0
    private var thermalObserver: NSObjectProtocol?
    private var powerObserver: NSObjectProtocol?
    private let environment: () -> (ProcessInfo.ThermalState, Bool)

    static var prefersCPUOnThisDevice: Bool {
        #if os(iOS) && !targetEnvironment(simulator)
        return ProcessInfo.processInfo.physicalMemory <= 4_500_000_000
        #else
        return false
        #endif
    }

    init(prefersCPU: Bool = IntelligenceIndexer.prefersCPUOnThisDevice,
         environment: @escaping () -> (ProcessInfo.ThermalState, Bool) = {
        (ProcessInfo.processInfo.thermalState, ProcessInfo.processInfo.isLowPowerModeEnabled)
    }) {
        self.prefersCPU = prefersCPU
        self.environment = environment
        let notifications = NotificationCenter.default
        thermalObserver = notifications.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil, queue: nil) { [weak self] _ in self?.conditionsChanged() }
        powerObserver = notifications.addObserver(forName: .NSProcessInfoPowerStateDidChange,
            object: nil, queue: nil) { [weak self] _ in self?.conditionsChanged() }
    }

    deinit {
        if let thermalObserver { NotificationCenter.default.removeObserver(thermalObserver) }
        if let powerObserver { NotificationCenter.default.removeObserver(powerObserver) }
    }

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
        snapshotLock.lock()
        submittedRevision += 1
        let revision = submittedRevision
        published.submittedFiles = urls.count
        published.phase = "Library submitted"
        published.snapshotAt = Date()
        snapshotLock.unlock()
        queue.async {
            self.workerRevision = revision
            self.root = root
            self.report = report
            self.nextJob = 0
            self.firstJob = 0
            self.deepJob = 0
            self.richCache.removeAll()
            self.richOrder.removeAll()
            let fallback = self.diagnostics.mertFallbackReason
            self.diagnostics = IntelligenceIndexStats()
            self.diagnostics.mertFallbackReason = fallback
            self.diagnostics.mertUsesCPUFallback = fallback != nil
            self.diagnostics.total = urls.count
            self.diagnostics.submittedFiles = urls.count
            self.diagnostics.libraryRegistered = true
            self.diagnostics.phase = "Checking local files"
            self.publishDiagnostics()
            self.neuralUnavailable = false
            self.pitchUnavailable = false
            self.sourceUnavailable = false
            self.vocalUnavailable = false
            var seen = Set<String>()
            self.jobs = urls.compactMap { url in
                guard seen.insert(url.lastPathComponent).inserted else { return nil }
                do { return try Self.job(for: url) }
                catch {
                    self.diagnostics.skipped[url.lastPathComponent] = error.localizedDescription
                    return nil
                }
            }
            self.byID = Dictionary(self.jobs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            self.replayWindows = self.replayWindows.filter { self.byID[$0.key] != nil }
            self.priorityIDs = self.priorityIDs.filter { self.byID[$0] != nil }
            self.diagnostics.eligible = self.jobs.count
            self.diagnostics.phase = "Opening audio index"
            self.publishDiagnostics()
            self.prepareDirectory()
            self.countDiskRecords(in: root)
            self.hydrateCache(from: 0, revision: revision)
        }
    }

    private func countDiskRecords(in root: URL) {
        let records = (try? FileManager.default.contentsOfDirectory(at: root,
            includingPropertiesForKeys: [.fileSizeKey]))?.filter { $0.pathExtension == "mert" } ?? []
        diagnostics.cacheEntries = records.count
        diagnostics.indexBytes = records.reduce(0) {
            $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    private var hydrating = false

    private func hydrateCache(from offset: Int, revision: Int) {
        guard workerRevision == revision else { return }
        hydrating = true
        diagnostics.phase = "Restoring index \(offset)/\(jobs.count)"
        publishDiagnostics()
        let end = min(jobs.count, offset + 8)
        for job in jobs[offset..<end] {
            autoreleasepool {
                if let cached = read(job) { publish(cached, id: job.id) }
            }
        }
        if end < jobs.count {
            queue.async { self.hydrateCache(from: end, revision: revision) }
        } else {
            hydrating = false
            diagnostics.phase = "Library ready"
            publishDiagnostics()
            schedule(sooner: true)
        }
    }

    func setEnabled(_ enabled: Bool) {
        setForegroundPermission(enabled)
        queue.async {
            self.enabled = enabled
            if !enabled {
                self.cancelScheduled()
                self.releaseModels()
                self.richCache.removeAll()
                self.richOrder.removeAll()
            }
            self.publishDiagnostics()
            self.schedule(sooner: true)
        }
    }

    func reset() {
        setForegroundPermission(false)
        queue.async {
            self.enabled = false
            self.cancelScheduled()
            self.hydrating = false
            self.releaseModels()
            self.nextJob = 0
            self.firstJob = 0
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
            let registered = self.diagnostics.libraryRegistered
            self.diagnostics = IntelligenceIndexStats()
            self.diagnostics.total = total
            self.diagnostics.submittedFiles = total
            self.diagnostics.libraryRegistered = registered
            self.diagnostics.eligible = self.jobs.count
            self.diagnostics.skipped = skipped
            if let root = self.root { try? FileManager.default.removeItem(at: root) }
            self.prepareDirectory()
            self.publishDiagnostics()
        }
    }

    private func prepareDirectory() {
        guard var root else { return }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            diagnostics.storageError = nil
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? root.setResourceValues(values)
        } catch { diagnostics.storageError = error.localizedDescription }
    }

    private static func job(for url: URL) throws -> Job {
        // This fresh URL avoids reusing the resource values cached by the
        // library scan before an import/replacement completed.
        let local = URL(fileURLWithPath: url.path)
        let values = try local.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0,
              let modified = values.contentModificationDate else { throw CocoaError(.fileReadCorruptFile) }
        return Job(url: local, size: size, modified: modified)
    }

    private func cacheURL(for id: String) -> URL? {
        let key = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return root?.appendingPathComponent(key).appendingPathExtension("mert")
    }

    private func cancelScheduled() {
        scheduled?.cancel()
        scheduled = nil
    }

    private func schedule(delay: Double = 0, sooner: Bool = false) {
        guard enabled else { return }
        let deadline = ProcessInfo.processInfo.systemUptime + delay
        if scheduled != nil {
            guard sooner, deadline < scheduledAt else { return }
            cancelScheduled()
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.scheduled = nil
            self.runOne()
        }
        scheduled = work
        scheduledAt = deadline
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func conditionsChanged() {
        queue.async {
            self.publishDiagnostics()
            self.schedule(sooner: self.pauseReason != nil || self.waitingForConditions)
        }
    }

    func memoryWarning() {
        queue.async {
            self.memoryResumeAt = ProcessInfo.processInfo.systemUptime + 45
            self.releaseModels()
            self.richCache.removeAll()
            self.richOrder.removeAll()
            self.publishDiagnostics()
            self.schedule(sooner: true)
        }
    }

    private var waitingForConditions = false

    private var canAnalyze: Bool {
        permissionLock.lock()
        let foreground = foregroundPermission
        permissionLock.unlock()
        let (thermal, lowPower) = environment()
        return foreground && !lowPower && thermal.rawValue < ProcessInfo.ThermalState.critical.rawValue
            && ProcessInfo.processInfo.systemUptime >= memoryResumeAt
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

    func setPlaybackTrack(_ id: String?) {
        queue.async {
            self.playbackID = id
            self.publishDiagnostics()
            // Let an existing cooldown finish when changing songs rapidly.
            self.schedule()
        }
    }

    func prioritizeTrack(id: String, trace: Bool = false) {
        queue.async {
            if trace {
                self.diagnostics.tracedTrack = id
                self.diagnostics.trace = []
                self.log(id, "Requested", "Track Inspector")
            }
            guard self.byID[id] != nil else {
                self.log(id, "Unavailable", self.diagnostics.skipped[id] ?? "Track is missing from the registered library")
                return
            }
            self.priorityIDs.removeAll { $0 == id }
            self.priorityIDs.insert(id, at: 0)
            if let reason = self.pauseReason { self.log(id, "Waiting", reason) }
            self.publishDiagnostics()
            self.schedule()
        }
    }

    private func log(_ id: String, _ stage: String, _ detail: String) {
        guard diagnostics.tracedTrack == id else { return }
        diagnostics.trace.append(.init(time: Date(), stage: stage, detail: detail))
        if diagnostics.trace.count > 80 { diagnostics.trace.remove(at: 1) }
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

    func snapshot() -> IntelligenceIndexStats {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return published
    }

    private func publishDiagnostics() {
            var result = diagnostics
            result.snapshotAt = Date()
            result.mertComputeUnits = mertComputeLabel
            result.mertLoaded = self.model != nil
            result.tagsLoaded = self.models.isLoaded
            result.pitchLoaded = self.pitchModel != nil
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
            result.richCacheEntries = self.richCache.count
            result.queuedSurvey = max(0, self.jobs.count - self.nextJob)
            result.queuedDetail = max(0, self.jobs.count - self.deepJob)
            result.priorityTracks = self.priorityIDs
            result.playbackTrack = self.playbackID
            result.pauseReason = self.pauseReason
            if let pause = result.pauseReason { result.phase = pause }
            else {
                switch self.environment().0 {
                case .serious: result.analysisPace = "Reduced (Serious) · one stage per checkpoint"
                case .fair: result.analysisPace = "Reduced (Fair)"
                default: result.analysisPace = "Normal"
                }
            }
            snapshotLock.lock()
            if workerRevision == submittedRevision { published = result }
            snapshotLock.unlock()
    }

    private var pauseReason: String? {
        if !diagnostics.libraryRegistered { return "Library has not been registered" }
        if let error = diagnostics.storageError { return "Index storage: " + error }
        if !enabled { return "App inactive" }
        if ProcessInfo.processInfo.systemUptime < memoryResumeAt { return "Memory warning cooldown" }
        let (thermal, lowPower) = environment()
        if lowPower { return "Low Power Mode" }
        if thermal.rawValue >= ProcessInfo.ThermalState.critical.rawValue { return "Thermal limit (Critical)" }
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
        while richOrder.count > 2, let first = richOrder.first {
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
        let live = try Self.job(for: job.url)
        guard live.size == job.size, live.modified == job.modified,
              let output = cacheURL(for: job.id) else { throw CocoaError(.fileReadCorruptFile) }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        var options: Data.WritingOptions = .atomic
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        let previousSize = try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize
        let data = try encoder.encode(result)
        try data.write(to: output, options: options)
        diagnostics.cacheEntries += previousSize == nil ? 1 : 0
        diagnostics.indexBytes += data.count - (previousSize ?? 0)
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
        let supplementalComplete = result.segments.isEmpty || MusicTagModel.supplemental == nil
            || result.supplementalProbeRevision == MusicTagModel.manifest?.supplementalRevision
        return mertComplete && pitchComplete && sourcesComplete && vocalComplete && supplementalComplete
            && result.survey?.truePeakComplete == true && result.survey?.loudnessLayoutChecked == true
    }

    private func quickCurrent(_ result: IntelligenceAnalysis?) -> Bool {
        neuralUnavailable || result.map { !$0.embedding.isEmpty || ($0.quickScanAttempts ?? 0) >= 3 } == true
    }

    private func continueAfterBatch(seconds: Double = 0) {
        let thermal = environment().0
        if thermal == .serious {
            schedule(delay: max(3, min(45, seconds * (playbackID == nil ? 9 : 17))))
            return
        }
        let fair = thermal == .fair
        let costMultiplier: Double = playbackID == nil ? (fair ? 3 : 1) : (fair ? 6 : 3)
        schedule(delay: max(fair ? 0.6 : 0.18, min(20, seconds * costMultiplier)))
    }

    private func runOne() {
        guard enabled, diagnostics.libraryRegistered, !hydrating else { return }
        defer { publishDiagnostics() }
        if diagnostics.storageError != nil { prepareDirectory() }
        if let reason = pauseReason {
            if !waitingForConditions, let id = diagnostics.tracedTrack { log(id, "Paused", reason) }
            waitingForConditions = true
            releaseModels()
            richCache.removeAll()
            richOrder.removeAll()
            schedule(delay: 8)
            return
        }
        if waitingForConditions, let id = diagnostics.tracedTrack { log(id, "Resumed", "Analysis conditions allow work") }
        waitingForConditions = false

        let playing = playbackID.flatMap { id in
            diagnostics.skipped[id] == nil && (diagnostics.coverage[id]?.segments ?? 0) == 0 ? byID[id] : nil
        }
        let pendingPlaying = playing.flatMap { quickCurrent(read($0)) ? nil : $0 }
        if preferPriority, let pendingPlaying {
            preferPriority = false
            runQuick(pendingPlaying)
            return
        }
        let preferredID = preferPriority ? priorityIDs.first : nil
        if preferredID == nil, !neuralUnavailable, firstJob < jobs.count {
            let job = jobs[firstJob]
            if diagnostics.skipped[job.id] != nil || quickCurrent(read(job)) {
                firstJob += 1
                schedule(delay: 0.004)
            } else {
                preferPriority = true
                runQuick(job)
            }
            return
        }

        let isSurvey = jobs.indices.contains(nextJob)
        let replayID = preferPriority && !neuralUnavailable ? replayWindows.keys.sorted().first : nil
        let replay = replayID.flatMap { byID[$0] }
        let priority = preferredID.flatMap { byID[$0] }
        let special = replay ?? priority
        let regular = isSurvey ? jobs[nextJob] : (jobs.indices.contains(deepJob) ? jobs[deepJob] : nil)
        guard let job = special ?? regular else {
            if !preferPriority {
                preferPriority = true
                schedule()
                return
            }
            diagnostics.phase = jobs.isEmpty ? "No eligible audio files" : "Queue complete"
            releaseModels()
            return
        }
        preferPriority = special == nil
        let cached = read(job)
        if special == nil, diagnostics.skipped[job.id] != nil {
            if isSurvey { nextJob += 1 } else { deepJob += 1 }
            schedule(delay: 0.004)
            return
        }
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
        guard canAnalyze else { schedule(); return }
        if priority != nil, let cached, surveyCurrent(cached), detailCurrent(cached) {
            log(job.id, "Complete", "Existing checkpoint already contains all current stages")
            priorityIDs.removeAll { $0 == job.id }
            publish(cached, id: job.id)
            schedule(delay: 0.004)
            return
        }
        let surveyNeeded = cached.map { !surveyCurrent($0) } ?? true
        // A replay batch owns its window even if the normal DSP survey has
        // not reached this track yet.
        let surveying = replay == nil && (special == nil ? isSurvey : surveyNeeded)
        diagnostics.phase = surveying ? "DSP survey" : "Detailed analysis"
        stage(job.id, "Open audio and decode")
        log(job.id, "Checkpoint", cached == nil ? "Starting with an empty cache" : "Resuming saved windows")
        let queuedReplays = replay == nil ? [] : replayWindows[job.id] ?? []
        let requestedReplays = Array(queuedReplays.prefix(environment().0 == .serious ? 1 : queuedReplays.count))
        let start = ProcessInfo.processInfo.systemUptime
        do {
            let result = try autoreleasepool {
                try analyze(job, previous: cached, surveying: surveying, replay: requestedReplays)
            }
            stage(job.id, "Save audio checkpoint")
            try persist(result, for: job)
            log(job.id, "Saved", "\(result.segments.count) MERT windows · \(result.descriptorCount) descriptors")
            diagnostics.record(id: job.id, duration: ProcessInfo.processInfo.systemUptime - start, result: result)
            diagnostics.skipped.removeValue(forKey: job.id)
            if replay != nil {
                // Retry after a thermal/foreground pause. Persisted windows
                // will be deduplicated when this request resumes.
                if canAnalyze && !neuralUnavailable {
                    let remaining = Array(queuedReplays.dropFirst(requestedReplays.count))
                    replayWindows[job.id] = remaining.isEmpty ? nil : remaining
                }
            }
            else if priority != nil {
                if surveyCurrent(result), detailCurrent(result) {
                    priorityIDs.removeAll { $0 == job.id }
                    log(job.id, "Complete", "Current stages finished; see model status for fallbacks")
                }
            }
            else if isSurvey, surveyCurrent(result) { nextJob += 1 }
            else if !isSurvey, detailCurrent(result) { deepJob += 1 }
            publish(result, id: job.id)
        } catch {
            record(error, job: job)
            if replay != nil { replayWindows.removeValue(forKey: job.id) }
            else if priority != nil { priorityIDs.removeAll { $0 == job.id } }
            else if isSurvey { nextJob += 1 }
            else { deepJob += 1 }
        }
        continueAfterBatch(seconds: ProcessInfo.processInfo.systemUptime - start)
        endStage()
    }

    private func record(_ error: Error, job: Job) {
        let message = String(describing: error)
        logger.error("Audio indexing failed: \(message, privacy: .private)")
        diagnostics.errors.append(IntelligenceIndexError(trackID: job.id, error: message))
        diagnostics.errorCount += 1
        diagnostics.errors = Array(diagnostics.errors.suffix(50))
        diagnostics.skipped[job.id] = message
        log(job.id, "Failed", message)
    }

    private func runQuick(_ job: Job) {
        guard canAnalyze else { schedule(); return }
        let start = ProcessInfo.processInfo.systemUptime
        diagnostics.phase = "First MERT window"
        stage(job.id, "Open audio and decode")
        do {
            let result = try autoreleasepool { try analyze(job, previous: read(job), surveying: false, replay: [], quick: true) }
            stage(job.id, "Save audio checkpoint")
            try persist(result, for: job)
            diagnostics.record(id: job.id, duration: ProcessInfo.processInfo.systemUptime - start, result: result)
            log(job.id, "Saved", "Quick scan · \(result.segments.count) MERT windows")
            publish(result, id: job.id)
        } catch { record(error, job: job) }
        continueAfterBatch(seconds: ProcessInfo.processInfo.systemUptime - start)
        endStage()
    }

    private func stage(_ track: String, _ name: String) {
        diagnostics.activeTrack = track
        diagnostics.inFlightStage = name
        diagnostics.stageStartedAt = Date()
        publishDiagnostics()
    }

    private func endStage() {
        diagnostics.activeTrack = nil
        diagnostics.inFlightStage = nil
        diagnostics.stageStartedAt = nil
    }

    private func publish(_ result: IntelligenceAnalysis, id: String) {
        diagnostics.coverage[id] = IntelligenceCoverage(result)
        let callback = report
        let summary = result.globalOnly
        DispatchQueue.main.async { callback?(id, summary) }
    }

    private func analyze(_ job: Job, previous: IntelligenceAnalysis?, surveying: Bool, replay: [Double],
                         quick: Bool = false) throws -> IntelligenceAnalysis {
        let file = try AVAudioFile(forReading: job.url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let rate = file.processingFormat.sampleRate
        guard rate.isFinite, rate >= 8000, rate <= 384_000, file.length > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let duration = Double(file.length) / rate
        log(job.id, "PCM opened", "\(Int(rate)) Hz · \(file.processingFormat.channelCount) channels · \(String(format: "%.2f", duration)) s")
        var survey = previous?.survey ?? MusicSurvey()
        var segments = previous?.segments ?? []
        var cursor = previous?.detailCursor ?? 0
        var quickAttempts = previous?.quickScanAttempts ?? 0
        let before = cursor
        let revision = MusicTagModel.manifest?.revision
        let reduced = environment().0 == .serious
        var usedStage = false
        if surveying, previous?.probeRevision != revision {
            for i in segments.indices { segments[i].tags = nil }
        }
        if surveying, survey.dspComplete != true {
            var checkpoint = (survey.slices.last?.start ?? -3) + 3
            for time in stride(from: checkpoint, to: duration - 0.005, by: 3).prefix(reduced ? 1 : 4) {
                guard canAnalyze else { break }
                usedStage = true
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
            log(job.id, "DSP", "Scanned through \(Int(min(checkpoint, duration))) s")
        }
        if surveying, survey.dspComplete == true, survey.rhythmRevision != MusicDSP.rhythmRevision {
            MusicDSP.complete(&survey, neural: segments)
        }
        let scanLevels = surveying || (!quick && replay.isEmpty && (neuralUnavailable || cursor >= duration))
        if scanLevels, survey.loudnessComplete != true || survey.truePeakComplete != true ||
            survey.loudnessLayoutChecked != true, !reduced || !usedStage {
            try advanceLoudness(file, survey: &survey)
            usedStage = true
            log(job.id, "Loudness", "\(survey.loudness?.frames ?? 0) PCM frames")
        }
        var starts = replay.map { min(max(0, duration - 3), max(0, $0)) }
        if quick {
            if canAnalyze && quickAttempts < 3 {
                let time = max(0, duration - 3) * [0.45, 0.18, 0.72][quickAttempts]
                quickAttempts += 1
                if let segment = try measureSegment(file, at: time, duration: duration, existing: segments) { segments.append(segment) }
            }
        } else if !surveying && starts.isEmpty {
            // 0.5 s overlap avoids losing context exactly on a window edge.
            for _ in 0..<(reduced ? 1 : 2) where !neuralUnavailable && cursor < duration && canAnalyze {
                usedStage = true
                let time = cursor
                if let segment = try measureSegment(file, at: time, duration: duration, existing: segments) { segments.append(segment) }
                cursor += 2.5
            }
        } else if !reduced || !usedStage {
            if segments.isEmpty {
                starts += Array(IntelligenceAudio.windows(duration: duration).enumerated().filter { $0.offset % 3 == 0 }.map(\.element))
            }
            if revision != nil && (survey.dspComplete ?? (survey.coveredUntil >= duration - 0.02)) {
                for index in segments.indices.filter({ segments[$0].tags == nil }).prefix(reduced ? 1 : 12) where canAnalyze {
                    segments[index].tags = tag(segments[index].embedding)
                    usedStage = true
                }
            }
            if !reduced || !usedStage {
                let pending = starts.filter { time in !segments.contains { abs($0.start - time) < 0.08 } }
                for time in pending.prefix(reduced ? 1 : pending.count) where canAnalyze {
                    if let segment = try measureSegment(file, at: time, duration: duration, existing: segments) { segments.append(segment) }
                }
            }
        }
        segments.sort { $0.start < $1.start }
        let supplementalRevision = MusicTagModel.manifest?.supplementalRevision
        if let model = MusicTagModel.supplemental, let probes = MusicTagModel.manifest?.supplementalProbes,
           previous?.supplementalProbeRevision != supplementalRevision || previous?.segments.count != segments.count
            || previous?.probeRevision != revision {
            let supplementalIDs = Set(probes.map(\.label))
            for index in segments.indices {
                let existing = (segments[index].tags ?? []).filter { !supplementalIDs.contains($0.id) }
                // Preserve nil as the base model's retry marker.
                guard segments[index].tags != nil else { continue }
                segments[index].tags = existing + model.classify(segments[index].embedding, using: probes)
            }
        }
        log(job.id, "MERT / tags", "\(segments.count) embeddings · \(segments.filter { !($0.tags ?? []).isEmpty }.count) tagged · \(diagnostics.mertStatus) / \(diagnostics.tagStatus)")
        if before < duration && cursor >= duration && (survey.dspComplete ?? (survey.coveredUntil >= duration - 0.02)) {
            MusicDSP.complete(&survey, neural: segments)
        }
        if survey.loudnessComplete == true, let lufs = survey.loudness?.integrated(),
           !survey.descriptors.contains(where: { $0.id == IntegratedLoudness.descriptorID }) {
            survey.descriptors.append(MusicDescriptor(id: IntegratedLoudness.descriptorID,
                value: lufs, source: IntegratedLoudness.source))
        }
        if survey.truePeakComplete == true, let peak = survey.truePeak?.integrated(),
           !survey.descriptors.contains(where: { $0.id == TruePeakMeter.descriptorID }) {
            survey.descriptors.append(MusicDescriptor(id: TruePeakMeter.descriptorID,
                value: peak, source: TruePeakMeter.source))
        }
        let specialize = !quick && !surveying && starts.isEmpty && (neuralUnavailable || cursor >= duration)
        if specialize, !pitchUnavailable, let pitchURL, !reduced || !usedStage,
           (survey.transcription?.revision != TranscribedMusic.revision ||
            Double(survey.transcription?.checkpoint ?? 0) / MusicNoteDecoder.sampleRate < duration - 0.0001) {
            stage(job.id, "Basic Pitch inference")
            advancePitch(file, duration: duration, survey: &survey, modelURL: pitchURL)
            usedStage = true
            log(job.id, "Basic Pitch", "\(survey.transcription?.checkpoint ?? 0) samples · \(diagnostics.pitchStatus ?? "Queued")")
        }
        if let transcription = survey.transcription {
            survey.descriptors.removeAll { $0.source == "Basic Pitch" }
            survey.descriptors += transcription.descriptors()
        }
        if specialize, !sourceUnavailable, let soundSources, let manifest = MusicSourceModel.manifest,
           !reduced || !usedStage, (survey.soundSources?.revision != manifest.revision ||
            (survey.soundSources?.cursor ?? 0) < duration - 0.0001) {
            stage(job.id, "YAMNet inference")
            advanceSources(file, duration: duration, survey: &survey, classifier: soundSources, manifest: manifest)
            usedStage = true
            log(job.id, "YAMNet", "\(survey.soundSources?.frames.count ?? 0) windows · \(diagnostics.soundSourceStatus ?? "Queued")")
        }
        let manifest = MusicSourceModel.manifest
        let detected = manifest.flatMap { survey.soundSources?.descriptors($0) } ?? []
        if specialize, !sourceUnavailable, !vocalUnavailable, !reduced || !usedStage,
           let vocalSeparator, let manifest,
           let timeline = survey.soundSources, timeline.cursor >= duration - 0.0001 {
            stage(job.id, "Open-Unmix inference")
            advanceVocal(file, duration: duration, survey: &survey, timeline: timeline,
                         manifest: manifest, separator: vocalSeparator)
            log(job.id, "Open-Unmix", "\(survey.vocal?.windows.count ?? 0) windows · \(diagnostics.vocalStatus ?? "Queued")")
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
            detailCursor: cursor, duration: duration, probeRevision: revision, supplementalProbeRevision: supplementalRevision,
            tags: MusicSourceTimeline.merge(MusicTagModel.average(segments), detected),
            fragmentRevision: fragmentRevision, fragmentAnchors: anchors, quickScanAttempts: quickAttempts)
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
        for _ in 0..<(environment().0 == .serious ? 1 : 3) where canAnalyze && state.cursor < duration - 0.0001 {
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
        let count = environment().0 == .serious ? 1 : (playbackID == nil ? 6 : 2)
        for _ in 0..<count where canAnalyze && state.cursor < duration - 0.0001 {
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
        let count = environment().0 == .serious ? 1 : (playbackID == nil ? 4 : 2)
        for _ in 0..<count where canAnalyze && state.checkpoint < sampleCount {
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
        let gains = Self.surroundGains(format)
        if survey.loudnessLayoutChecked != true {
            if gains != nil && survey.loudness == nil { survey.loudnessComplete = false }
            survey.loudnessLayoutChecked = true
        }
        var state = survey.loudness
        if survey.loudnessComplete != true, state == nil {
            state = IntegratedLoudness(rate: format.sampleRate, channels: channelCount, surroundGains: gains)
        }
        var peak = survey.truePeak
        if survey.truePeakComplete != true, peak == nil {
            peak = TruePeakMeter(rate: format.sampleRate, channels: channelCount)
        }
        let loudnessStart = survey.loudnessComplete == true ? file.length : state.map { Int64($0.frames) } ?? file.length
        let peakStart = survey.truePeakComplete == true ? file.length : peak.map { Int64($0.frames) } ?? file.length
        let capacity = AVAudioFrameCount(format.sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity),
              let values = buffer.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
        file.framePosition = min(loudnessStart, peakStart, file.length)
        for _ in 0..<(environment().0 == .serious ? 2 : 12) where canAnalyze && file.framePosition < file.length {
            let origin = file.framePosition
            let count = min(Int64(capacity), file.length - file.framePosition)
            try file.read(into: buffer, frameCount: AVAudioFrameCount(count))
            guard buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
            let end = Int(buffer.frameLength)
            let loudnessOffset = Int(max(0, loudnessStart - origin))
            if loudnessOffset < end {
                for position in loudnessOffset..<end {
                    if channelCount <= 2 {
                        state?.consume(values[0][position], channelCount == 2 ? values[1][position] : 0)
                    } else {
                        state?.consumeSurround { values[$0][position] }
                    }
                }
            }
            let peakOffset = Int(max(0, peakStart - origin))
            if peakOffset < end {
                for channel in 0..<channelCount {
                    peak?.consume(channel: channel,
                        samples: UnsafeBufferPointer(start: values[channel] + peakOffset, count: end - peakOffset))
                }
            }
        }
        survey.loudness = state
        survey.truePeak = peak
        survey.loudnessComplete = state == nil || max(loudnessStart, file.framePosition) >= file.length
        survey.truePeakComplete = peak == nil || max(peakStart, file.framePosition) >= file.length
    }

    private static func surroundGains(_ format: AVAudioFormat) -> [Double]? {
        guard let tag = format.channelLayout?.layoutTag, format.channelCount == 6 else { return nil }
        switch tag {
        // Core Audio's four PCM orders for MPEG 5.1. In BS.1770,
        // surrounds carry a 1.41 power weight and LFE is excluded.
        case kAudioChannelLayoutTag_MPEG_5_1_A: return [1, 1, 1, 0, 1.41, 1.41]
        case kAudioChannelLayoutTag_MPEG_5_1_B: return [1, 1, 1.41, 1.41, 1, 0]
        case kAudioChannelLayoutTag_MPEG_5_1_C: return [1, 1, 1, 1.41, 1.41, 0]
        case kAudioChannelLayoutTag_MPEG_5_1_D: return [1, 1, 1, 1.41, 1.41, 0]
        default: return nil
        }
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
            return IntelligenceSegment(start: time, end: min(duration, time + Double(samples.count) / 24_000),
                embedding: embedding, rmsDBFS: 20 * log10(rms), peakDBFS: 20 * log10(peak),
                zeroCrossingRate: Float(crossing) / Float(samples.count - 1), crestFactorDB: 20 * log10(peak / rms),
                stereoSideEnergy: window.stereoSideEnergy, tags: tag(embedding))
        }
    }

    private func tag(_ embedding: [Float]) -> [MusicDescriptor]? {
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
            models = MusicTagModel()
            diagnostics.tagError = error.localizedDescription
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

    private var mertComputeLabel: String {
        prefersCPU || diagnostics.mertUsesCPUFallback ? "cpuOnly" : "cpuAndNeuralEngine"
    }

    private func encode(_ waveform: [Float]) throws -> [Float] {
        guard #available(iOS 16, *) else { throw CocoaError(.fileReadUnknown) }
        guard let url = Bundle.main.url(forResource: "MERT95M", withExtension: "mlmodelc") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let useCPU = prefersCPU || diagnostics.mertUsesCPUFallback
        do {
            return try runMERT(waveform, at: url, useCPU: useCPU)
        } catch {
            guard !useCPU, !(error is IntelligenceModelCall.Failure) else { throw error }
            model = nil
            diagnostics.mertUsesCPUFallback = true
            diagnostics.mertFallbackReason = error.localizedDescription
            return try runMERT(waveform, at: url, useCPU: true)
        }
    }

    @available(iOS 16, *)
    private func runMERT(_ waveform: [Float], at url: URL, useCPU: Bool) throws -> [Float] {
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

    private static func predictEmbedding(_ waveform: [Float], using model: MLModel) throws -> [Float] {
        let tensor = try MLMultiArray(shape: [1, NSNumber(value: waveform.count)], dataType: .float32)
        let destination = tensor.dataPointer.bindMemory(to: Float.self, capacity: waveform.count)
        waveform.withUnsafeBufferPointer { input in
            if let start = input.baseAddress { destination.update(from: start, count: input.count) }
        }
        let features = try MLDictionaryFeatureProvider(dictionary: ["waveform": MLFeatureValue(multiArray: tensor)])
        guard let output = try model.prediction(from: features).featureValue(for: "embedding")?.multiArrayValue,
              output.count == 1536 else { throw CocoaError(.fileReadCorruptFile) }
        let values = (0..<output.count).map { output[$0].floatValue }
        let lower = MetalIntelligence.unit(Array(values.prefix(768)))
        let upper = MetalIntelligence.unit(Array(values.suffix(768)))
        guard lower.count == 768, upper.count == 768 else { throw CocoaError(.fileReadCorruptFile) }
        return MetalIntelligence.unit(lower + upper)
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
        uniqueKeysWithValues: ((manifest?.metrics ?? []) + (manifest?.supplementalProbes ?? [])).compactMap { entry in
            entry.validation["AUROC"].map {
                let reliability = entry.trainingTracks == nil ? $0 : min($0, entry.test?["AUROC"] ?? $0)
                return (entry.label, Float(max(0, 2 * reliability - 1)))
            }
        })
    static let supplemental: SupplementalMusicWeights? = {
        guard let url = Bundle.main.url(forResource: "MusicTags", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SupplementalMusicWeights.self, from: data)
    }()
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
