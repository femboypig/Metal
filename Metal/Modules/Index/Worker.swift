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

/// Single worker, short PCM windows, no audio session or playback engine changes.
package final class Worker {
    package static let shared = Worker()
    struct AudioWindow {
        let samples: [Float]
        let stereoSideEnergy: Float?
    }

    enum IndexFailure: LocalizedError {
        case noProgress(String)
        case checkpointTooLarge
        var errorDescription: String? {
            switch self {
            case .noProgress(let stage): return "Checkpoint did not advance: " + stage
            case .checkpointTooLarge: return "Checkpoint reached the safe size limit. Previous audio analysis was preserved."
            }
        }
    }
    static let maximumCheckpointBytes = 32_000_000

    struct Job {
        let url: URL
        let size: Int
        let modified: Date
        var id: String { url.lastPathComponent }
    }

    struct FailureCheckpoint: Codable {
        let trackID: String
        let size: Int
        let modified: Date
        let revision: String
        let stage: String
        let attempts: Int
        let lastError: String
        let lastAttempt: Date
        let lastSuccessfulCheckpoint: Date?
    }

    var retryRecords: [String: FailureCheckpoint] = [:]
    var retryAt: Date?
    static var failureRevision: String {
        [String(describing: Analysis.revision), String(describing: MusicDSP.rhythmRevision),
         String(describing: TranscribedMusic.revision), String(describing: VocalAnalysis.revision),
         String(describing: FragmentRetrieval.revision), Tags.manifest?.revision ?? "",
         Tags.manifest?.supplementalRevision ?? "", MusicSourceModel.manifest?.revision ?? "",
         "pcm-32ch-v1", "packed-checkpoint-v1"].joined(separator: "|")
    }

    let queue = DispatchQueue(label: "metal.intelligence.index", qos: .utility)
    let logger = Logger(subsystem: "Metal", category: "Intelligence")
    var jobs: [Job] = []
    static let detailStages = ["Dense MERT", "Loudness / true peak", "Basic Pitch", "YAMNet", "Open-Unmix",
        "Music tags", "Supplemental tags", "Fragment retrieval"]
    static let libraryStages: Set<String> = ["Music tags", "Supplemental tags", "Fragment retrieval"]
    static let enrichedStages: Set<String> = libraryStages.union(["Dense MERT", "YAMNet"])

    struct Pending {
        let quick: Bool
        let survey: Bool
        let detail: Set<String>
    }
    var pending: [String: Pending] = [:]
    var stalledBatches: [String: Int] = [:]
    var detailOrder: [String] = []
    var enrichedTracks = Set<String>()
    var fullDetailTracks = Set<String>()
    var byID: [String: Job] = [:]
    var replayWindows: [String: [Double]] = [:]
    var richCache: [String: Analysis] = [:]
    var richOrder: [String] = []
    var models = Tags()
    let mertCalls = Runtime("MERT")
    let tagCalls = Runtime("Music Tags")
    let pitchCalls = Runtime("Basic Pitch")
    let sourceCalls = Runtime("YAMNet")
    let vocalCalls = Runtime("Open-Unmix")
    let prefersCPU: Bool
    var priorityIDs: [String] = []
    var playbackID: String?
    var preferPriority = true
    var neuralUnavailable = false
    var diagnostics = IntelligenceIndexStats()
    let snapshotLock = NSLock()
    var published = IntelligenceIndexStats()
    var submittedRevision = 0
    var workerRevision = 0
    var scheduled: DispatchWorkItem?
    var scheduledAt = 0.0
    var enabled = false
    let permissionLock = NSLock()
    var foregroundPermission = false
    var backgroundPermission = false
    var memoryResumeAt = 0.0
    var thermalObserver: NSObjectProtocol?
    var powerObserver: NSObjectProtocol?
    let environment: () -> (ProcessInfo.ThermalState, Bool)

    static var prefersCPUOnThisDevice: Bool {
        #if os(iOS) && !targetEnvironment(simulator)
        return ProcessInfo.processInfo.physicalMemory <= 4_500_000_000
        #else
        return false
        #endif
    }

    init(prefersCPU: Bool = Worker.prefersCPUOnThisDevice,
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

    func setForegroundPermission(_ allowed: Bool) {
        permissionLock.lock()
        foregroundPermission = allowed
        permissionLock.unlock()
    }
    var model: MLModel?
    var pitchModel: MLModel?
    let pitchURL = Bundle.main.url(forResource: "BasicPitch", withExtension: "mlmodelc")
    var pitchUnavailable = false
    let soundSources = Bundle.main.url(forResource: "YAMNet", withExtension: "mlmodelc").map { MusicSourceModel(url: $0) }
    var sourceUnavailable = false
    let vocalSeparator = Bundle.main.url(forResource: "OpenUnmixVocals", withExtension: "mlmodelc")
        .map { VocalSeparator(compiled: $0) }
    var vocalUnavailable = false
    var root: URL?
    var report: ((String, Analysis) -> Void)?

    package func update(urls: [URL], root: URL, report: ((String, Analysis) -> Void)? = nil) {
        snapshotLock.lock()
        submittedRevision += 1
        let revision = submittedRevision
        published.queueReady = false
        published.submittedFiles = urls.count
        published.phase = "Library submitted"
        published.snapshotAt = Date()
        snapshotLock.unlock()
        queue.async {
            self.workerRevision = revision
            self.hydrating = true
            self.root = root
            if let report { self.report = report }
            self.pending.removeAll()
            self.retryRecords.removeAll()
            self.retryAt = nil
            self.stalledBatches.removeAll()
            self.detailOrder.removeAll()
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
            self.detailOrder = self.jobs.map(\.id)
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

    func countDiskRecords(in root: URL) {
        let records = (try? FileManager.default.contentsOfDirectory(at: root,
            includingPropertiesForKeys: [.fileSizeKey]))?.filter { $0.pathExtension == "mert" } ?? []
        diagnostics.cacheEntries = records.count
        diagnostics.indexBytes = records.reduce(0) {
            $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    var hydrating = false

    func hydrateCache(from offset: Int, revision: Int) {
        guard workerRevision == revision, offset == 0 || hydrating else { return }
        hydrating = true
        diagnostics.phase = "Restoring index \(offset)/\(jobs.count)"
        publishDiagnostics()
        let end = min(jobs.count, offset + 8)
        for job in jobs[offset..<end] {
            autoreleasepool {
                let cached = read(job)
                restoreRetry(for: job)
                updatePending(job.id, from: cached)
                if let cached {
                    if let file = cacheURL(for: job.id),
                       let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                       diagnostics.lastCheckpointAt.map({ $0 < date }) ?? true {
                        diagnostics.lastCheckpointAt = date
                        diagnostics.lastCheckpointTrack = job.id
                        diagnostics.lastCheckpointStage = cached.checkpointStage ?? "Restored from disk"
                    }
                    publish(cached, id: job.id)
                }
            }
        }
        if end < jobs.count {
            queue.async { self.hydrateCache(from: end, revision: revision) }
        } else {
            hydrating = false
            if let id = diagnostics.lastCheckpointTrack, pending[id]?.detail.isEmpty == false {
                detailOrder.removeAll { $0 == id }
                detailOrder.insert(id, at: 0)
            }
            diagnostics.phase = "Library ready"
            publishDiagnostics()
            schedule(sooner: true)
        }
    }

    package func setEnabled(_ enabled: Bool) {
        setForegroundPermission(enabled)
        synchronizePermission()
    }

    package func setBackgroundAnalysisEnabled(_ allowed: Bool) {
        permissionLock.lock()
        backgroundPermission = allowed
        permissionLock.unlock()
        synchronizePermission()
    }

    func synchronizePermission() {
        queue.async {
            self.enabled = self.hasExecutionPermission
            if !self.enabled {
                self.cancelScheduled()
                self.releaseModels()
                self.richCache.removeAll()
                self.richOrder.removeAll()
            }
            self.publishDiagnostics()
            self.schedule(sooner: true)
        }
    }

    var hasExecutionPermission: Bool {
        permissionLock.lock()
        defer { permissionLock.unlock() }
        return foregroundPermission || backgroundPermission
    }

    var hasOnlyBackgroundPermission: Bool {
        permissionLock.lock()
        defer { permissionLock.unlock() }
        return backgroundPermission && !foregroundPermission
    }

    package func reset() {
        setForegroundPermission(false)
        queue.async {
            self.enabled = false
            self.cancelScheduled()
            self.hydrating = false
            self.releaseModels()
            self.pending.removeAll()
            self.retryRecords.removeAll()
            self.retryAt = nil
            self.stalledBatches.removeAll()
            self.detailOrder.removeAll()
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

    func prepareDirectory() {
        guard var root else { return }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            diagnostics.storageError = nil
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? root.setResourceValues(values)
        } catch { diagnostics.storageError = error.localizedDescription }
    }

    static func job(for url: URL) throws -> Job {
        // This fresh URL avoids reusing the resource values cached by the
        // library scan before an import/replacement completed.
        let local = URL(fileURLWithPath: url.path)
        let values = try local.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0,
              let modified = values.contentModificationDate else { throw CocoaError(.fileReadCorruptFile) }
        return Job(url: local, size: size, modified: modified)
    }

    func cancelScheduled() {
        scheduled?.cancel()
        scheduled = nil
    }

    func schedule(delay: Double = 0, sooner: Bool = false) {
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

    package func conditionsChanged() {
        queue.async {
            self.publishDiagnostics()
            self.schedule(sooner: self.pauseReason != nil || self.waitingForConditions)
        }
    }

    package func memoryWarning() {
        queue.async {
            self.memoryResumeAt = ProcessInfo.processInfo.systemUptime + 45
            self.releaseModels()
            self.richCache.removeAll()
            self.richOrder.removeAll()
            self.publishDiagnostics()
            self.schedule(sooner: true)
        }
    }

    var waitingForConditions = false

    var canAnalyze: Bool {
        let (thermal, lowPower) = environment()
        return hasExecutionPermission && !lowPower && thermal.rawValue < ProcessInfo.ThermalState.critical.rawValue
            && ProcessInfo.processInfo.systemUptime >= memoryResumeAt
    }

    package func prioritizeReplay(id: String, range: ListeningRange) {
        queue.async {
            guard self.byID[id] != nil else { return }
            let midpoint = (range.start + range.end) / 2
            var windows = self.replayWindows[id] ?? []
            let start = max(0, midpoint - 1.5)
            guard !windows.contains(where: { abs($0 - start) < 0.08 }) else { return }
            windows.append(start)
            self.replayWindows[id] = Array(windows.suffix(6))
            self.publishDiagnostics()
            self.schedule()
        }
    }

    package func setDetailTargets(enriched: Set<String>, full: Set<String>) {
        queue.async {
            guard self.enrichedTracks != enriched || self.fullDetailTracks != full else { return }
            self.enrichedTracks = enriched
            self.fullDetailTracks = full
            self.publishDiagnostics()
            self.schedule()
        }
    }

    func scheduledDetails(_ details: Set<String>, for id: String) -> Set<String> {
        if fullDetailTracks.contains(id) || priorityIDs.contains(id) { return details }
        return details.intersection(enrichedTracks.contains(id) ? Self.enrichedStages : Self.libraryStages)
    }

    package func setPlaybackTrack(_ id: String?) {
        queue.async {
            self.playbackID = id
            self.publishDiagnostics()
            // Let an existing cooldown finish when changing songs rapidly.
            self.schedule()
        }
    }

    package func prioritizeTrack(id: String, trace: Bool = false) {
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

    func log(_ id: String, _ stage: String, _ detail: String) {
        guard diagnostics.tracedTrack == id else { return }
        diagnostics.trace.append(.init(time: Date(), stage: stage, detail: detail))
        if diagnostics.trace.count > 80 { diagnostics.trace.remove(at: 1) }
    }

    package func loadDetails(id: String, completion: @escaping (Analysis?) -> Void) {
        queue.async {
            let result = self.byID[id].flatMap { self.read($0) }
            DispatchQueue.main.async { completion(result) }
        }
    }


    package func snapshot() -> IntelligenceIndexStats {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return published
    }

    func publishDiagnostics() {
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
                || Tags.manifest == nil {
                result.tagStatus = "Missing compiled model or manifest"
            }
            if self.pitchURL == nil { result.pitchStatus = "Missing compiled model" }
            result.vocalLoaded = !vocalCalls.isStalled && self.vocalSeparator?.isLoaded == true
            if self.vocalSeparator == nil { result.vocalStatus = "Missing compiled model" }
            result.soundSourceLoaded = !sourceCalls.isStalled && self.soundSources?.loaded == true
            if self.soundSources == nil || MusicSourceModel.manifest == nil {
                result.soundSourceStatus = "Missing compiled model or manifest"
            }
            result.richCacheEntries = self.richCache.count
            let entries = pending.values
            let required = Dictionary(uniqueKeysWithValues: pending.map { id, work in
                (id, scheduledDetails(work.detail, for: id))
            })
            let blocked = unavailableDetails()
            result.queuedQuick = neuralUnavailable ? 0 : entries.filter(\.quick).count
            result.queuedSurvey = entries.filter(\.survey).count
            result.queuedDetail = required.values.filter { !$0.subtracting(blocked).isEmpty }.count
            var allStages: [String: Int] = ["Quick MERT": result.queuedQuick ?? 0, "DSP survey": result.queuedSurvey]
            var deferredStages: [String: Int] = [:]
            for (id, work) in pending {
                let active = required[id] ?? []
                for step in active { allStages[step, default: 0] += 1 }
                for step in work.detail.subtracting(active) { deferredStages[step, default: 0] += 1 }
            }
            result.deferredStages = deferredStages
            result.queueReady = !hydrating && result.libraryRegistered
            result.pendingTrackIDs = Set(pending.compactMap { id, work in
                let detail = required[id] ?? []
                return (work.quick && !neuralUnavailable) || work.survey || !detail.subtracting(blocked).isEmpty ? id : nil
            }).union(priorityIDs).union(neuralUnavailable ? [] : Array(replayWindows.keys))
            result.pendingInitialTrackIDs = Set(pending.compactMap { id, work in
                (work.quick && !neuralUnavailable) || work.survey ? id : nil
            })
            let stages = ["Quick MERT", "DSP survey"] + Self.detailStages
            result.pendingStages = Dictionary(uniqueKeysWithValues: stages.map { ($0, allStages[$0, default: 0]) })
            var completed: [String: Int] = [:]
            var completedTracks = 0
            for (id, work) in pending {
                guard let coverage = result.coverage[id] else { continue }
                if coverage.segments > 0 { completed["Quick MERT", default: 0] += 1 }
                if !work.survey { completed["DSP survey", default: 0] += 1 }
                for name in Self.detailStages where !blocked.contains(name) && !work.detail.contains(name) {
                    completed[name, default: 0] += 1
                }
                if !work.quick && !work.survey && required[id]?.isEmpty == true { completedTracks += 1 }
            }
            result.completedStages = completed
            result.completedTracks = completedTracks
            result.blockedStages = blocked.sorted()
            let detailTrack = result.activeTrack ?? nextDetailJob?.id
            result.detailProgress = detailTrack.flatMap { id in
                let outstanding = (required[id] ?? []).subtracting(blocked)
                guard let name = Self.detailStages.first(where: { outstanding.contains($0) }) else { return nil }
                return IntelligenceStageProgress(name: name, fraction: result.coverage[id]?.fraction(for: name))
            }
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
            if hydrating || !result.libraryRegistered {
                result.workerState = "Waiting"
            } else if diagnostics.storageError != nil {
                result.workerState = "Failed"
            } else if result.pauseReason != nil {
                result.workerState = "Paused"
            } else if result.inFlightStage != nil {
                result.workerState = "Running"
            } else if result.queuedQuick == 0 && result.queuedSurvey == 0 && result.queuedDetail == 0 {
                let failures = !result.skipped.isEmpty || (neuralUnavailable && entries.contains(where: \.quick))
                    || allStages.contains { blocked.contains($0.key) && $0.value > 0 }
                result.workerState = failures ? "Failed" : "Completed"
                if failures { result.workerReason = "Some tracks or models could not complete. See Errors and model status." }
            } else {
                result.workerState = "Waiting"
                result.workerReason = "Next checkpoint scheduled"
            }
            result.workerReason = result.pauseReason ?? result.workerReason
            snapshotLock.lock()
            if workerRevision == submittedRevision { published = result }
            snapshotLock.unlock()
    }

    var pauseReason: String? {
        if !diagnostics.libraryRegistered { return "Library has not been registered" }
        if let error = diagnostics.storageError { return "Index storage: " + error }
        if !enabled { return "App inactive" }
        if ProcessInfo.processInfo.systemUptime < memoryResumeAt { return "Memory warning cooldown" }
        if let retryAt, retryAt > Date() { return "Waiting to retry a recoverable file access error" }
        let (thermal, lowPower) = environment()
        if lowPower { return "Low Power Mode" }
        if thermal.rawValue >= ProcessInfo.ThermalState.critical.rawValue { return "Thermal limit (Critical)" }
        return nil
    }

    func releaseModels() {
        model = nil
        models.release()
        pitchModel = nil
        if !sourceCalls.isStalled { soundSources?.release() }
        if !vocalCalls.isStalled { vocalSeparator?.release() }
    }

    func remember(_ result: Analysis, id: String) {
        richOrder.removeAll { $0 == id }
        richOrder.append(id)
        richCache[id] = result
        while richOrder.count > 2, let first = richOrder.first {
            richOrder.removeFirst()
            richCache.removeValue(forKey: first)
        }
    }

    func probesCurrent(_ result: Analysis) -> Bool {
        guard let revision = Tags.manifest?.revision, diagnostics.tagError == nil else { return true }
        return result.probeRevision == revision && result.segments.allSatisfy { $0.tags != nil }
    }

    func fragmentsCurrent(_ result: Analysis) -> Bool {
        result.segments.isEmpty || result.fragmentRevision == FragmentRetrieval.revision || FragmentRetrieval.matrix == nil
    }

    func unavailableDetails() -> Set<String> {
        var unavailable = Set<String>()
        if neuralUnavailable {
            unavailable.formUnion(["Quick MERT", "Dense MERT"])
        }
        if FragmentRetrieval.matrix == nil { unavailable.insert("Fragment retrieval") }
        if diagnostics.tagError != nil || Tags.manifest == nil { unavailable.insert("Music tags") }
        if Tags.supplemental == nil { unavailable.insert("Supplemental tags") }
        if pitchUnavailable || pitchURL == nil { unavailable.insert("Basic Pitch") }
        if sourceUnavailable || soundSources == nil || MusicSourceModel.manifest == nil { unavailable.insert("YAMNet") }
        if sourceUnavailable || vocalUnavailable || vocalSeparator == nil || soundSources == nil
            || MusicSourceModel.manifest?.labels.contains(where: { $0.name == "voice" }) != true {
            unavailable.insert("Open-Unmix")
        }
        return unavailable
    }

    func availableDetails(_ details: Set<String>) -> Set<String> { details.subtracting(unavailableDetails()) }

    func updatePending(_ id: String, from result: Analysis?) {
        guard diagnostics.skipped[id] == nil else { pending.removeValue(forKey: id); return }
        let duration = result?.duration ?? 0
        let survey = result?.survey
        var stages = Set<String>()
        if result == nil || (result?.detailCursor ?? 0) < duration { stages.insert("Dense MERT") }
        if survey?.loudnessComplete != true || layoutNeedsCheck(survey) ||
            peakNeedsCheck(survey) { stages.insert("Loudness / true peak") }
        if result == nil || (survey?.transcription?.revision != TranscribedMusic.revision ||
            Double(survey?.transcription?.checkpoint ?? 0) / MusicNoteDecoder.sampleRate < duration - 0.0001) {
            stages.insert("Basic Pitch")
        }
        if result == nil || survey?.soundSources?.revision != MusicSourceModel.manifest?.revision ||
            (survey?.soundSources?.cursor ?? 0) < duration - 0.0001 { stages.insert("YAMNet") }
        if result == nil || survey?.soundSources?.revision != MusicSourceModel.manifest?.revision ||
            survey?.vocal?.revision != VocalAnalysis.revision ||
            (survey?.vocal?.cursor ?? 0) < duration - 0.0001 { stages.insert("Open-Unmix") }
        if result == nil || result.map({ !probesCurrent($0) }) == true { stages.insert("Music tags") }
        if result == nil || result.map({ !fragmentsCurrent($0) }) == true { stages.insert("Fragment retrieval") }
        if let result, !result.segments.isEmpty, Tags.supplemental != nil,
           result.supplementalProbeRevision != Tags.manifest?.supplementalRevision {
            stages.insert("Supplemental tags")
        }
        let rawSurvey = result.map { candidate in
            let dspDone = candidate.survey?.dspComplete ?? ((candidate.survey?.coveredUntil ?? 0) >= duration - 0.02)
            return !dspDone || candidate.survey?.rhythmRevision != MusicDSP.rhythmRevision

        } ?? true
        pending[id] = Pending(quick: result.map { $0.embedding.isEmpty && ($0.quickScanAttempts ?? 0) < 3 } ?? true,
                              survey: rawSurvey, detail: stages)
    }

    func progress(_ result: Analysis?) -> [Double] {
        guard let result else { return [] }
        let survey = result.survey
        return [
            result.detailCursor ?? 0, Double(result.segments.count), Double(result.quickScanAttempts ?? 0),
            survey?.coveredUntil ?? 0, Double(survey?.loudness?.frames ?? 0), Double(survey?.truePeak?.frames ?? 0),
            Double(survey?.transcription?.checkpoint ?? 0), survey?.soundSources?.cursor ?? 0, survey?.vocal?.cursor ?? 0,
            Double(result.segments.filter { $0.tags != nil }.count), Double(result.descriptorCount)
        ]
    }

    func layoutNeedsCheck(_ survey: MusicSurvey?) -> Bool {
        survey?.loudnessLayoutChecked != true ||
            (survey?.loudness == nil && survey?.loudnessLayoutRevision != IntegratedLoudness.layoutRevision)
    }

    func peakNeedsCheck(_ survey: MusicSurvey?) -> Bool {
        survey?.truePeakComplete != true ||
            (survey?.truePeak == nil && survey?.truePeakRateRevision != TruePeakMeter.rateRevision)
    }

    func continueAfterBatch(seconds: Double = 0) {
        let thermal = environment().0
        if thermal == .serious {
            schedule(delay: max(3, min(45, seconds * (playbackID == nil ? 9 : 17))))
            return
        }
        let fair = thermal == .fair
        let costMultiplier: Double = playbackID == nil ? (fair ? 3 : 1) : (fair ? 6 : 3)
        schedule(delay: max(fair ? 0.6 : 0.18, min(20, seconds * costMultiplier)))
    }

    var nextDetailJob: Job? {
        detailOrder.lazy.first { id in
            self.pending[id].map { !self.availableDetails(self.scheduledDetails($0.detail, for: id)).isEmpty } ?? false
        }.flatMap { byID[$0] }
    }

    func runOne() {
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

        let playing = playbackID.flatMap { pending[$0]?.quick == true ? byID[$0] : nil }
        if preferPriority, !neuralUnavailable, let playing {
            preferPriority = false
            runQuick(playing)
            return
        }
        let preferredID = preferPriority ? priorityIDs.first : nil
        if preferredID == nil, !neuralUnavailable, let job = jobs.first(where: { pending[$0.id]?.quick == true }) {
            preferPriority = true
            runQuick(job)
            return
        }
        let surveyJob = jobs.first { pending[$0.id]?.survey == true }
        let detailJob = nextDetailJob
        let replayID = preferPriority && !neuralUnavailable ? replayWindows.keys.sorted().first : nil
        let replay = replayID.flatMap { byID[$0] }
        let priority = preferredID.flatMap { byID[$0] }
        let special = replay ?? priority
        guard let job = special ?? surveyJob ?? detailJob else {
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
        if diagnostics.storageError != nil { schedule(delay: 30); return }
        if diagnostics.skipped[job.id] != nil {
            pending.removeValue(forKey: job.id)
            replayWindows.removeValue(forKey: job.id)
            priorityIDs.removeAll { $0 == job.id }
            schedule()
            return
        }
        guard canAnalyze else { schedule(); return }
        if priority != nil, let cached, let todo = pending[job.id], !todo.survey, availableDetails(todo.detail).isEmpty {
            log(job.id, "Complete", "Existing checkpoint already contains all available stages")
            priorityIDs.removeAll { $0 == job.id }
            publish(cached, id: job.id)
            schedule()
            return
        }
        let surveying = replay == nil && (pending[job.id]?.survey == true ||
            pending[job.id]?.detail.contains("Music tags") == true && diagnostics.tagError == nil)
        let requestedStages = scheduledDetails(pending[job.id]?.detail ?? [], for: job.id)
        diagnostics.phase = surveying ? "DSP Survey" : "Detailed analysis"
        diagnostics.activeCheckpoint = checkpointDescription(cached)
        stage(job.id, "Open audio and decode")
        log(job.id, "Checkpoint", cached == nil ? "Starting with an empty cache" : "Resuming saved windows")
        let queuedReplays = replay == nil ? [] : replayWindows[job.id] ?? []
        let requestedReplays = Array(queuedReplays.prefix(environment().0 == .serious ? 1 : queuedReplays.count))
        let start = ProcessInfo.processInfo.systemUptime
        do {
            let result = try autoreleasepool {
                try analyze(job, previous: cached, surveying: surveying, replay: requestedReplays, stages: requestedStages)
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
            updatePending(job.id, from: result)
            if let todo = pending[job.id] {
                if priority != nil, !todo.survey, availableDetails(todo.detail).isEmpty {
                    priorityIDs.removeAll { $0 == job.id }
                    log(job.id, "Complete", "Current stages finished; see model status for fallbacks")
                }
                let remaining = availableDetails(scheduledDetails(todo.detail, for: job.id))
                if replay == nil && canAnalyze && (todo.survey || !remaining.isEmpty)
                    && progress(cached) == progress(result) {
                    stalledBatches[job.id, default: 0] += 1
                    if stalledBatches[job.id, default: 0] >= 2 {
                        let blocked = todo.survey ? "DSP survey" : remaining.sorted().joined(separator: ", ")
                        throw IndexFailure.noProgress(blocked)
                    }
                } else { stalledBatches.removeValue(forKey: job.id) }
            }
            // Keep the detail checkpoint hot until the track is complete.
            // Urgent playback/replay work still runs between batches.
            clearRetry(for: job)
            publish(result, id: job.id)
        } catch {
            if record(error, job: job) {
                pending.removeValue(forKey: job.id)
                replayWindows.removeValue(forKey: job.id)
                priorityIDs.removeAll { $0 == job.id }
            }
        }
        continueAfterBatch(seconds: ProcessInfo.processInfo.systemUptime - start)
        endStage()
    }

    @discardableResult
    func record(_ error: Error, job: Job) -> Bool {
        let message = error.localizedDescription
        let stage: String
        if let failure = error as? IndexFailure, case .noProgress(let blocked) = failure { stage = blocked }
        else { stage = diagnostics.inFlightStage ?? diagnostics.phase }
        logger.error("Audio indexing failed: \(message, privacy: .private)")
        diagnostics.errors.append(IntelligenceIndexError(trackID: job.id, error: "\(stage) · \(message)"))
        diagnostics.errorCount += 1
        diagnostics.errors = Array(diagnostics.errors.suffix(50))
        let code = (error as? CocoaError)?.code
        if code == .fileReadNoPermission || code == .fileWriteNoPermission || code == .fileWriteOutOfSpace {
            // Protection and capacity may change outside Metal. Keep the
            // queue and checkpoint intact and let a later execution retry.
            retryAt = Date().addingTimeInterval(60)
            log(job.id, "Paused", message)
            return false
        }
        let previous = retryRecords[job.id]
        let failedCheckpoint = error is IndexFailure
        let terminal = stage == "Open audio and decode" || failedCheckpoint
        let attempts = terminal ? 3 : (previous?.stage == stage ? previous?.attempts ?? 0 : 0) + 1
        let record = FailureCheckpoint(trackID: job.id, size: job.size, modified: job.modified,
            revision: Self.failureRevision, stage: stage, attempts: attempts, lastError: message, lastAttempt: Date(),
            lastSuccessfulCheckpoint: cacheURL(for: job.id).flatMap {
                try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            })
        retryRecords[job.id] = record
        if let url = retryURL(job), let data = try? PropertyListEncoder().encode(record) {
            var options: Data.WritingOptions = .atomic
            #if os(iOS)
            options.insert(.completeFileProtectionUntilFirstUserAuthentication)
            #endif
            do { try data.write(to: url, options: options) }
            catch { log(job.id, "Retry checkpoint", error.localizedDescription) }
        }
        if attempts >= 3 {
            diagnostics.skipped[job.id] = "\(stage) · \(message)"
            pending.removeValue(forKey: job.id)
            log(job.id, "Skipped", message)
            return true
        }
        log(job.id, "Retry \(attempts)/3", message)
        return false
    }

    func runQuick(_ job: Job) {
        guard canAnalyze else { schedule(); return }
        let start = ProcessInfo.processInfo.systemUptime
        diagnostics.phase = "Quick MERT"
        diagnostics.activeCheckpoint = "Preparing a short MERT window"
        stage(job.id, "Open audio and decode")
        do {
            let existing = read(job)
            if diagnostics.storageError != nil { endStage(); schedule(delay: 30); return }
            guard diagnostics.skipped[job.id] == nil else {
                pending.removeValue(forKey: job.id)
                endStage()
                schedule()
                return
            }
            let result = try autoreleasepool { try analyze(job, previous: existing, surveying: false, replay: [], quick: true) }
            stage(job.id, "Save audio checkpoint")
            try persist(result, for: job)
            diagnostics.record(id: job.id, duration: ProcessInfo.processInfo.systemUptime - start, result: result)
            updatePending(job.id, from: result)
            clearRetry(for: job)
            log(job.id, "Saved", "Quick scan · \(result.segments.count) MERT windows")
            publish(result, id: job.id)
        } catch { record(error, job: job) }
        continueAfterBatch(seconds: ProcessInfo.processInfo.systemUptime - start)
        endStage()
    }

    func stage(_ track: String, _ name: String) {
        guard diagnostics.activeTrack != track || diagnostics.inFlightStage != name else { return }
        diagnostics.activeTrack = track
        diagnostics.inFlightStage = name
        diagnostics.stageStartedAt = Date()
        snapshotLock.lock()
        if workerRevision == submittedRevision {
            published.activeTrack = track
            published.inFlightStage = name
            published.stageStartedAt = diagnostics.stageStartedAt
            published.snapshotAt = diagnostics.stageStartedAt
            published.workerState = "Running"
        }
        snapshotLock.unlock()
    }

    func endStage() {
        diagnostics.activeTrack = nil
        diagnostics.inFlightStage = nil
        diagnostics.stageStartedAt = nil
    }

    func publish(_ result: Analysis, id: String) {
        diagnostics.coverage[id] = IntelligenceCoverage(result)
        let callback = report
        let summary = result.globalOnly
        DispatchQueue.main.async { callback?(id, summary) }
    }

    func analyze(_ job: Job, previous: Analysis?, surveying: Bool, replay: [Double],
                         quick: Bool = false, stages: Set<String> = []) throws -> Analysis {
        // Preserve the underlying file-access error before AVFAudio wraps it.
        try FileHandle(forReadingFrom: job.url).close()
        let file = try AVAudioFile(forReading: job.url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let rate = file.processingFormat.sampleRate
        guard rate.isFinite, rate >= 8000, rate <= 384_000, file.length > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let duration = Double(file.length) / rate
        log(job.id, "PCM opened", "\(Int(rate)) Hz · \(file.processingFormat.channelCount) channels · \(String(format: "%.2f", duration)) s")
        var survey = previous?.survey ?? MusicSurvey()
        if let manifest = MusicSourceModel.manifest, let previousRevision = survey.soundSources?.revision,
           previousRevision != manifest.revision {
            survey.soundSources = nil
            // A new label needs new source activations. Vocal estimates may
            // stay when the existing voice index and threshold are unchanged.
            if !manifest.preservesVocalAnalysis(from: previousRevision) { survey.vocal = nil }
        }
        var segments = previous?.segments ?? []
        var cursor = previous?.detailCursor ?? 0
        var quickAttempts = previous?.quickScanAttempts ?? 0
        let before = cursor
        let revision = Tags.manifest?.revision
        let reduced = environment().0 == .serious
        var usedStage = false
        if surveying, previous?.probeRevision != revision {
            for i in segments.indices { segments[i].tags = nil }
        }
        if surveying, survey.dspComplete != true {
            stage(job.id, "DSP windows")
            var checkpoint = (survey.slices.last?.start ?? -3) + 3
            for time in stride(from: checkpoint, to: duration, by: 3).prefix(reduced ? 1 : 4) {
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
            if checkpoint >= duration, !survey.slices.isEmpty {
                survey.dspComplete = true
                MusicDSP.complete(&survey)
            }
            log(job.id, "DSP", "Scanned through \(Int(min(checkpoint, duration))) s")
        }
        if surveying, survey.dspComplete == true, survey.rhythmRevision != MusicDSP.rhythmRevision {
            MusicDSP.complete(&survey, neural: segments)
        }
        let scanLevels = stages.contains("Loudness / true peak") && !quick && replay.isEmpty
        if scanLevels, survey.loudnessComplete != true || peakNeedsCheck(survey) ||
            layoutNeedsCheck(survey), !reduced || !usedStage {
            stage(job.id, "Loudness and true peak")
            try advanceLoudness(file, survey: &survey)
            usedStage = true
            log(job.id, "Loudness", "\(survey.loudness?.frames ?? 0) PCM frames")
        }
        let starts = replay.map { min(max(0, duration - 3), max(0, $0)) }
        if quick {
            if canAnalyze && quickAttempts < 3 {
                stage(job.id, "Quick MERT")
                let time = max(0, duration - 3) * [0.45, 0.18, 0.72][quickAttempts]
                quickAttempts += 1
                if let segment = try measureSegment(file, at: time, duration: duration, existing: segments) { segments.append(segment) }
            }
        } else if !surveying && starts.isEmpty && stages.contains("Dense MERT") {
            if !neuralUnavailable && cursor < duration { stage(job.id, "Dense MERT") }
            // 0.5 s overlap avoids losing context exactly on a window edge.
            for _ in 0..<(reduced ? 1 : 2) where !neuralUnavailable && cursor < duration && canAnalyze {
                usedStage = true
                let time = cursor
                if let segment = try measureSegment(file, at: time, duration: duration, existing: segments) { segments.append(segment) }
                cursor += 2.5
            }
        } else if !reduced || !usedStage {
            if revision != nil && (survey.dspComplete ?? (survey.coveredUntil >= duration - 0.02)) {
                for index in segments.indices.filter({ segments[$0].tags == nil }).prefix(reduced ? 1 : 12) where canAnalyze {
                    stage(job.id, "Music tags")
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
        let supplementalRevision = Tags.manifest?.supplementalRevision
        if let model = Tags.supplemental, let probes = Tags.manifest?.supplementalProbes,
           previous?.supplementalProbeRevision != supplementalRevision || previous?.segments.count != segments.count
            || previous?.probeRevision != revision {
            stage(job.id, "Supplemental tags")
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
        if specialize, stages.contains("Basic Pitch"), !pitchUnavailable, let pitchURL, !reduced || !usedStage,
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
        if specialize, stages.contains("YAMNet"), !sourceUnavailable, let soundSources, let manifest = MusicSourceModel.manifest,
           !reduced || !usedStage, (survey.soundSources?.revision != manifest.revision ||
            (survey.soundSources?.cursor ?? 0) < duration - 0.0001) {
            stage(job.id, "YAMNet inference")
            advanceSources(file, duration: duration, survey: &survey, classifier: soundSources, manifest: manifest)
            usedStage = true
            log(job.id, "YAMNet", "\(survey.soundSources?.frames.count ?? 0) windows · \(diagnostics.soundSourceStatus ?? "Queued")")
        }
        let manifest = MusicSourceModel.manifest
        let detected = manifest.flatMap { survey.soundSources?.descriptors($0) } ?? []
        if specialize, stages.contains("Open-Unmix"), !sourceUnavailable, !vocalUnavailable, !reduced || !usedStage,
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
            let tags = MusicSourceTimeline.merge(Tags.average(inside), observed)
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
                stage(job.id, "Fragment retrieval")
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
        return Analysis(revision: Analysis.revision, size: job.size, modified: job.modified,
            embedding: aggregate(segments) ?? [], segments: segments, survey: survey,
            detailCursor: cursor, duration: duration, probeRevision: revision, supplementalProbeRevision: supplementalRevision,
            tags: MusicSourceTimeline.merge(Tags.average(segments), detected),
            fragmentRevision: fragmentRevision, fragmentAnchors: anchors, quickScanAttempts: quickAttempts,
            checkpointStage: diagnostics.inFlightStage ?? diagnostics.phase)
    }
}
