import AVFoundation
import Foundation

@main
enum IntelligencePipelineChecks {
    private final class Conditions {
        private let lock = NSLock()
        private var thermal = ProcessInfo.ThermalState.critical
        func set(_ value: ProcessInfo.ThermalState) {
            lock.lock(); thermal = value; lock.unlock()
        }
        func current() -> (ProcessInfo.ThermalState, Bool) {
            lock.lock(); defer { lock.unlock() }
            return (thermal, false)
        }
    }

    static func wait(_ message: String, until ready: () -> Bool) {
        let deadline = Date().addingTimeInterval(60)
        while !ready(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.025))
        }
        guard ready() else { fatalError(message) }
    }

    static func main() throws {
        precondition(Policy.canAnalyze(permission: true, thermal: .serious, lowPower: false, memoryCooldown: false))
        precondition(!Policy.canAnalyze(permission: true, thermal: .critical, lowPower: false, memoryCooldown: false))
        precondition(!Policy.canAnalyze(permission: true, thermal: .nominal, lowPower: false, memoryCooldown: true))
        precondition(Policy.delay(after: 1, thermal: .serious, playing: true) >
            Policy.delay(after: 1, thermal: .serious, playing: false))

        let queue = Queue()
        let early = Queue.Job(url: URL(fileURLWithPath: "/early.wav"), size: 1, modified: .distantPast)
        let playing = Queue.Job(url: URL(fileURLWithPath: "/playing.wav"), size: 1, modified: .distantPast)
        queue.jobs = [early, playing]
        queue.byID = [early.id: early, playing.id: playing]
        queue.pending[early.id] = Queue.Pending(quick: false, survey: true, detail: [])
        queue.pending[playing.id] = Queue.Pending(quick: true, survey: true, detail: ["Dense MERT"])
        guard case let .quick(first) = queue.next(playing: playing.id, canEncode: true, canRunDetail: { _, _ in true }),
              first.id == playing.id else { fatalError("Current track should get the first quick pass") }
        queue.pending[playing.id] = Queue.Pending(quick: false, survey: false, detail: ["Dense MERT"])
        queue.detailOrder = [playing.id]
        guard case let .detail(second, false, false) = queue.next(playing: playing.id, canEncode: true, canRunDetail: { _, _ in true }),
              second.id == early.id else { fatalError("Pending survey should retain priority over dense analysis") }
        queue.pending.removeValue(forKey: early.id)
        guard case let .detail(third, false, false) = queue.next(playing: playing.id, canEncode: true, canRunDetail: { _, _ in true }),
              third.id == playing.id else { fatalError("Resume pending dense analysis after survey") }
        var unhydrated = IntelligenceIndexStats()
        unhydrated.submittedFiles = 400
        precondition(!LibraryIndexBackgroundWork.shouldRequest(unhydrated, retryOpeningLibrary: false, leavingForeground: false))
        precondition(LibraryIndexBackgroundWork.shouldRequest(unhydrated, retryOpeningLibrary: false, leavingForeground: true))
        unhydrated.queueReady = true
        precondition(!LibraryIndexBackgroundWork.shouldRequest(unhydrated, retryOpeningLibrary: false, leavingForeground: true))
        precondition(LibraryIndexBackgroundWork.shouldRequest(unhydrated, retryOpeningLibrary: true, leavingForeground: false))
        let nowRequest = Date()
        precondition(LibraryIndexBackgroundWork.earliestStart(now: nowRequest, notBefore: .distantPast,
            activeGrant: true) == nowRequest.addingTimeInterval(900))
        precondition(LibraryIndexBackgroundWork.earliestStart(now: nowRequest, notBefore: nowRequest.addingTimeInterval(300),
            activeGrant: false) == nowRequest.addingTimeInterval(300))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_MPEG_7_1_C)!
        let surround = AVAudioFormat(standardFormatWithSampleRate: 48_000, channelLayout: layout)
        precondition(Worker.surroundGains(surround) == [1, 1, 1, 0, 1.41, 1.41, 1, 1])
        let aac61 = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_AAC_6_1)!
        let aac61Format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channelLayout: aac61)
        precondition(Worker.surroundGains(aac61Format) == [1, 1, 1, 1.41, 1.41, 1, 0])
        let aac50 = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_AAC_5_0)!
        let aac50Format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channelLayout: aac50)
        precondition(Worker.surroundGains(aac50Format) == [1, 1, 1, 1.41, 1.41])
        let sourceManifest = MusicSourceModel.manifest!
        precondition(sourceManifest.labels.last?.name == "strings")
        precondition(sourceManifest.preservesVocalAnalysis(from: "yamnet-audioset-13c3308-fp16-v2"))
        precondition(!sourceManifest.preservesVocalAnalysis(from: "incompatible"))
        let atmos = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_Atmos_7_1_4)!
        let atmosFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channelLayout: atmos)
        precondition(Worker.surroundGains(atmosFormat) == [1, 1, 1, 0, 1.41, 1.41, 1, 1, 1, 1, 1, 1])
        let positioned = [
            AudioChannelDescription(mChannelLabel: kAudioChannelLabel_LFEScreen, mChannelFlags: [], mCoordinates: (0, 0, 0)),
            AudioChannelDescription(mChannelLabel: kAudioChannelLabel_UseCoordinates,
                                    mChannelFlags: .sphericalCoordinates, mCoordinates: (60, 0, 1)),
            AudioChannelDescription(mChannelLabel: kAudioChannelLabel_UseCoordinates,
                                    mChannelFlags: .rectangularCoordinates, mCoordinates: (-1, 0, 1)),
            AudioChannelDescription(mChannelLabel: kAudioChannelLabel_UseCoordinates,
                                    mChannelFlags: .sphericalCoordinates, mCoordinates: (-120, 0, 1))
        ]
        let positionOffset = MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions)!
        let positionBytes = UnsafeMutableRawPointer.allocate(
            byteCount: positionOffset + positioned.count * MemoryLayout<AudioChannelDescription>.stride,
            alignment: MemoryLayout<AudioChannelLayout>.alignment)
        defer { positionBytes.deallocate() }
        var header = AudioChannelLayout()
        header.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions
        header.mNumberChannelDescriptions = UInt32(positioned.count)
        withUnsafeBytes(of: &header) { positionBytes.copyMemory(from: $0.baseAddress!, byteCount: positionOffset) }
        positioned.withUnsafeBytes {
            positionBytes.advanced(by: positionOffset).copyMemory(from: $0.baseAddress!, byteCount: $0.count)
        }
        let customLayout = AVAudioChannelLayout(layout: positionBytes.assumingMemoryBound(to: AudioChannelLayout.self))
        let customFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channelLayout: customLayout)
        precondition(Worker.surroundGains(customFormat) == [0, 1.41, 1, 1.41])
        precondition(IntegratedLoudness.speakerGain(azimuth: 121, elevation: 0) == 1)
        precondition(IntegratedLoudness.speakerGain(azimuth: 90, elevation: 30) == 1)
        precondition(IntegratedLoudness.speakerGain(azimuth: 181, elevation: 0) == nil)
        let audio = root.appendingPathComponent("импорт — music.wav")
        let library = root.appendingPathComponent("All")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: false)
        let cache = root.appendingPathComponent("index")
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 230_400)!
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<Int(buffer.frameLength) {
            let t = Double(i) / format.sampleRate
            buffer.floatChannelData![0][i] = Float(0.32 * sin(2 * .pi * 220 * t) + 0.12 * sin(2 * .pi * 660 * t))
        }
        do {
            let file = try AVAudioFile(forWriting: audio, settings: format.settings)
            try file.write(from: buffer)
        }

        try LocalAudioFiles.copy(audio, into: library)
        let imported = try LocalAudioFiles.urls(in: library)
        precondition(imported.count == 1 && imported[0].lastPathComponent == audio.lastPathComponent)
        let collisionLibrary = root.appendingPathComponent("Collision")
        try FileManager.default.createDirectory(at: collisionLibrary, withIntermediateDirectories: false)
        let original = collisionLibrary.appendingPathComponent(audio.lastPathComponent)
        try Data("keep this file".utf8).write(to: original)
        let copy = try LocalAudioFiles.copy(audio, into: collisionLibrary)
        precondition(copy != original && copy.pathExtension == "wav")
        precondition(try! Data(contentsOf: original) == Data("keep this file".utf8))
        let conditions = Conditions()
        var initial: Worker? = Worker(prefersCPU: true, environment: conditions.current)
        let id = audio.lastPathComponent
        var records: [String: Analysis] = [:]
        initial!.update(urls: imported, root: cache) { records[$0] = $1 }
        initial!.setPlaybackTrack(id)
        initial!.setEnabled(true)
        initial!.prioritizeTrack(id: id, trace: true)
        precondition(initial!.snapshot().submittedFiles == 1)
        wait("No live snapshot while thermally limited") {
            let snapshot = initial!.snapshot()
            return snapshot.eligible == 1 && snapshot.trace.isEmpty == false
                && snapshot.pauseReason == "Thermal limit (Critical)"
        }
        let hot = initial!.snapshot()
        precondition(hot.libraryRegistered && hot.total == 1 && hot.eligible == 1)
        precondition(hot.mertInferenceSeconds.isEmpty && hot.snapshotAt != nil && hot.playbackTrack == id)
        conditions.set(.serious)
        initial!.conditionsChanged()
        wait("No real embeddings or classifier values were published") {
            records[id]?.embedding.count == 1536 && !(records[id]?.tags ?? []).isEmpty
        }
        precondition(records[id]?.tags?.contains(where: { $0.id == "genre---house" }) == true)
        let supplementalIDs = Set(["instrument---drummachine", Mood.sad.descriptorID, "mood/theme---aggressive",
                                   "genre---indie", "genre---atmospheric", "mood/theme---nostalgic", "mood/theme---tense"])
        precondition(supplementalIDs.isSubset(of: Set((records[id]?.tags ?? []).map(\.id))))
        precondition(records[id]?.tags?.first { $0.id == "mood/theme---nostalgic" }?.source == "Emotify / MERT")
        wait("No saved inference snapshot while indexing in Serious") {
            initial!.snapshot().coverage[id]?.segments == 1
        }
        let reduced = initial!.snapshot()
        precondition(reduced.analysisPace?.contains("Serious") == true &&
            reduced.pauseReason == nil && reduced.mertInferenceSeconds.count == 1)
        precondition(reduced.mertComputeUnits == "cpuOnly" && !reduced.mertUsesCPUFallback
            && reduced.mertLoadSeconds.count == 1 && reduced.mertFailureStage == nil)
        conditions.set(.critical)
        initial!.conditionsChanged()
        wait("No thermal checkpoint") { initial!.snapshot().pauseReason == "Thermal limit (Critical)" }
        let paused = initial!.snapshot()
        precondition(paused.cacheEntries == 1 && paused.indexBytes > 0 && paused.coverage[id]?.segments == 1)
        let savedWindow = records[id]?.fragmentAnchors?.first?.signature
        initial!.setEnabled(false)
        wait("First worker did not pause before restart") { initial?.snapshot().pauseReason == "App inactive" }
        initial = nil

        let cacheFile = try FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "mert" }!
        let cached = try PropertyListDecoder().decode(Analysis.self, from: Data(contentsOf: cacheFile))
        var oldSegments = cached.segments
        for index in oldSegments.indices {
            oldSegments[index].tags?.removeAll { supplementalIDs.contains($0.id) }
        }
        let oldTags = Analysis(revision: cached.revision, size: cached.size, modified: cached.modified,
            embedding: cached.embedding, segments: oldSegments, survey: cached.survey, detailCursor: cached.detailCursor,
            duration: cached.duration, probeRevision: cached.probeRevision, supplementalProbeRevision: "mtg-jamendo-mert-supplemental-v3",
            tags: cached.tags?.filter { !supplementalIDs.contains($0.id) },
            fragmentRevision: cached.fragmentRevision, fragmentAnchors: cached.fragmentAnchors)
        try PropertyListEncoder().encode(oldTags).write(to: cacheFile, options: .atomic)

        records.removeAll()
        let indexer = Worker(prefersCPU: true, environment: conditions.current)
        indexer.update(urls: imported, root: cache) { records[$0] = $1 }
        wait("Relaunch did not restore the partial checkpoint") {
            indexer.snapshot().queueReady == true && records[id]?.embedding.count == 1536
        }
        let restoredPartial = indexer.snapshot()
        precondition(restoredPartial.hasSchedulableWork && restoredPartial.pendingTrackIDs == [id])
        precondition(restoredPartial.pendingInitialTrackIDs == [id])
        precondition(restoredPartial.queuedQuick == 0 && restoredPartial.queuedSurvey == 1
            && restoredPartial.mertInferenceSeconds.isEmpty && restoredPartial.lastCheckpointAt != nil)
        precondition(records[id]?.fragmentAnchors?.first?.signature == savedWindow)
        // The worker is inactive. Simulate a system-granted continued task
        // before any scene activates, then revoke only that permission.
        indexer.setBackgroundAnalysisEnabled(true)
        conditions.set(.nominal)
        indexer.conditionsChanged()
        wait("Library pass did not finish through the restored checkpoint") {
            indexer.snapshot().workerState == "Completed"
        }
        let base = indexer.snapshot()
        precondition(base.completedDSP == 1 && base.completedTracks == 1 && !base.hasSchedulableWork)
        precondition(base.deferredStages?["Dense MERT"] == 1 && base.deferredStages?["YAMNet"] == 1)
        precondition(records[id]?.survey?.transcription == nil && records[id]?.survey?.truePeakComplete != true)
        precondition(base.mertInferenceSeconds.isEmpty && base.lastBackgroundCheckpointAt != nil)
        precondition(supplementalIDs.isSubset(of: Set((records[id]?.tags ?? []).map(\.id))))

        indexer.setDetailTargets(enriched: [id], full: [])
        wait("Selected track did not finish Dense MERT and YAMNet") {
            indexer.snapshot().completedStages?["YAMNet"] == 1 && indexer.snapshot().workerState == "Completed"
        }
        let enriched = indexer.snapshot()
        precondition(enriched.completedStages?["Dense MERT"] == 1 && enriched.deferredStages?["Open-Unmix"] == 1)
        precondition(records[id]?.survey?.transcription == nil)
        let expandedWindows = enriched.mertInferenceSeconds.count
        let sourceWindows = enriched.soundSourceInferenceSeconds?.count
        indexer.setDetailTargets(enriched: [id], full: [id])
        let noteDeadline = Date().addingTimeInterval(45)
        while (records[id]?.survey?.transcription?.checkpoint ?? 0) < 100_000 &&
              Date() < noteDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        if (records[id]?.survey?.transcription?.checkpoint ?? 0) < 100_000 {
            let snapshot = indexer.snapshot()
            let summary = records[id]
            var clues = ["pitch status: \(snapshot.pitchStatus ?? "none")",
                "errors: \(snapshot.errors.map(\.error))",
                "pause: \(snapshot.pauseReason ?? "none")",
                "note checkpoint: \(summary?.survey?.transcription?.checkpoint ?? 0)",
                "MERT cursor: \(summary?.detailCursor ?? 0)",
                "LUFS done: \(summary?.survey?.loudnessComplete ?? false)",
                "analysis batches: \(snapshot.analysisSeconds.count)"]
            indexer.loadDetails(id: id) { detail in
                clues.append("DSP checkpoint: \(detail?.survey?.coveredUntil ?? 0)")
            }
            wait("Missing failed-index detail") { clues.count == 8 }
            fatalError("Note analysis did not complete: \(clues.joined(separator: " | "))")
        }
        wait("No persisted YAMNet voice and instrument scores") {
            let yamnet = records[id]?.tags?.filter { $0.source.contains("YAMNet") }.map(\.id) ?? []
            return yamnet.contains("instrument---voice") && yamnet.contains("instrument---brass")
        }
        wait("The reopened worker did not finish every available stage") {
            indexer.snapshot().workerState == "Completed" && indexer.snapshot().queuedDetail == 0
        }
        precondition(records[id]?.survey?.vocal?.cursor ?? 0 >= 4.79)
        precondition(records[id]?.survey?.truePeakComplete == true)
        precondition(records[id]?.acousticDescriptors.contains { $0.id == TruePeakMeter.descriptorID } == true)
        precondition(records[id]?.detailCursor ?? 0 >= 4.79)
        let completedIndex = indexer.snapshot()
        precondition(completedIndex.mertInferenceSeconds.count == expandedWindows
            && completedIndex.soundSourceInferenceSeconds?.count == sourceWindows)
        precondition(completedIndex.lastCheckpointTrack == id && !completedIndex.hasSchedulableWork)
        precondition(completedIndex.lastBackgroundCheckpointAt == completedIndex.lastCheckpointAt)
        precondition(completedIndex.visibleProgress?.fraction == 1)
        precondition(completedIndex.completedTracks == 1)
        for stage in ["Quick MERT", "DSP survey", "Dense MERT", "Music tags", "Loudness / true peak",
                      "Basic Pitch", "YAMNet", "Open-Unmix", "Supplemental tags", "Fragment retrieval"] {
            precondition(completedIndex.completedStages?[stage] == 1 &&
                completedIndex.pendingStages?[stage] == 0, "Incorrect stage accounting for \(stage)")
        }
        guard let anchors = records[id]?.fragmentAnchors, let anchor = anchors.first else {
            fatalError("No compact fragment search anchors in the index")
        }
        precondition(anchors.count <= FragmentRetrieval.maximumAnchors
            && anchor.signature.count == FragmentRetrieval.dimensions
            && abs(FragmentRetrieval.cosine(anchor.signature, anchor.signature) - 1) < 1e-6)
        var details: Analysis?
        indexer.loadDetails(id: id) { details = $0 }
        wait("No persisted segment details") { !(details?.segments ?? []).isEmpty }
        precondition(details?.survey?.soundSources?.frames.isEmpty == false)

        let oldEncoder = Analysis(revision: "mert-old", size: details!.size, modified: details!.modified,
            embedding: details!.embedding, segments: details!.segments, survey: details!.survey,
            detailCursor: details!.detailCursor, duration: details!.duration, probeRevision: details!.probeRevision,
            tags: details!.tags, fragmentRevision: details!.fragmentRevision, fragmentAnchors: details!.fragmentAnchors)
        let updatedEncoder = oldEncoder.forCurrentEncoder
        precondition(updatedEncoder.embedding.isEmpty && updatedEncoder.segments.isEmpty &&
            updatedEncoder.detailCursor == 0 && updatedEncoder.fragmentAnchors == nil && updatedEncoder.probeRevision == nil)
        precondition(updatedEncoder.survey?.coveredUntil == oldEncoder.survey?.coveredUntil &&
            updatedEncoder.survey?.transcription?.checkpoint == oldEncoder.survey?.transcription?.checkpoint &&
            updatedEncoder.survey?.soundSources?.cursor == oldEncoder.survey?.soundSources?.cursor &&
            updatedEncoder.survey?.vocal?.cursor == oldEncoder.survey?.vocal?.cursor &&
            updatedEncoder.survey?.truePeakComplete == oldEncoder.survey?.truePeakComplete)

        let now = Date().timeIntervalSince1970
        let history = (0..<18).map { i -> ListeningSessionEvent in
            let skipped = i % 2 == 0
            return ListeningSessionEvent(filename: id, timestamp: now - Double(18 - i), hour: 10,
                weekday: 1, listenedSeconds: skipped ? 0.5 : 4.5, progress: skipped ? 0.1 : 0.94,
                skipped: skipped, source: .pulseVibe, reason: skipped ? .next : .completed, duration: 4.8,
                manuallySelected: !skipped)
        }
        var savedHistory = ListeningTelemetryDocument()
        savedHistory.sessions = history
        let historyFile = root.appendingPathComponent("telemetry.json")
        try JSONEncoder().encode(savedHistory).write(to: historyFile, options: .atomic)
        let recoveredHistory = try JSONDecoder().decode(ListeningTelemetryDocument.self, from: Data(contentsOf: historyFile))
        let profile = Taste.fit(events: recoveredHistory.sessions ?? [], analyses: records, favorites: [],
            previous: nil, now: now, hour: 10, weekday: 1)
        precondition(profile.completionHead.trainingCounts["positive", default: 0] > 0)
        precondition(profile.skipHead.trainingCounts["positive", default: 0] > 0)
        precondition(!profile.longTerm.isEmpty && !profile.negative.isEmpty)
        let evidence = Taste.evidence(for: records[id], id: id, profile: profile)
        precondition(evidence.preference > 0 && evidence.avoidance > 0 && !evidence.features.isEmpty)
        for vibe in Mode.allCases {
            let candidate = Candidate(id: id, artist: "Voice", duration: 4.8, taste: 0.7,
                isUnheard: vibe == .discover, lastPlayedAt: now - 86400,
                vibe: Features(bpm: 110, energy: 0.5, brightness: 0.5, dynamics: 0.5),
                isFavorite: vibe == .favorites, isRediscovery: vibe == .rediscover)
            let context = Ranking(candidates: [candidate], profile: profile, analyses: records,
                vibe: vibe, now: now, previous: nil, recent: [], reserved: [], upcoming: [], seed: 1)
            let comparison = context.comparison()
            precondition(comparison.mertCandidates == 1 && comparison.featureCandidates == 1)
            precondition(comparison.mert.first?.contributions["MERT long-term"] ?? 0 > 0)
            precondition(comparison.expanded.first?.contributions.keys.contains(where: { $0.hasPrefix("DSP/tag ") }) == true)
            let empty = Ranking(candidates: [candidate], profile: profile, analyses: [:],
                vibe: vibe, now: now, previous: nil, recent: [], reserved: [], upcoming: [], seed: 1).comparison()
            precondition(empty.mertCandidates == 0 && empty.legacy.map(\.score) == empty.expanded.map(\.score))
        }
        indexer.setBackgroundAnalysisEnabled(false)
        wait("Worker did not pause") { indexer.snapshot().pauseReason == "App inactive" }
        let status = indexer.snapshot()
        precondition(status.total == 1 && status.eligible == 1)
        precondition(status.mertStatus == "Inference completed" && status.tagStatus == "Inference completed")

        // A fresh inactive worker must hydrate disk state without reopening either model.
        let reopened = Worker()
        var restored: Analysis?
        reopened.update(urls: imported, root: cache) { _, result in restored = result }
        wait("A fresh worker failed to publish disk state before activation") { restored != nil }
        precondition(restored?.embedding.count == 1536)
        precondition(restored?.fragmentAnchors?.first?.signature == anchors.first?.signature)
        wait("No reopened index status") { reopened.snapshot().coverage[id]?.segments ?? 0 > 0 }
        let reopenedStatus = reopened.snapshot()
        precondition(reopenedStatus.mertInferenceSeconds.isEmpty)
        precondition(restored?.survey?.transcription?.checkpoint == records[id]?.survey?.transcription?.checkpoint)
        precondition(reopenedStatus.indexBytes > 0)

        let corrupt = library.appendingPathComponent("invalid.wav")
        try Data("not an audio file".utf8).write(to: corrupt)
        reopened.update(urls: imported + [corrupt], root: cache) { _, _ in }
        reopened.setBackgroundAnalysisEnabled(true)
        wait("Damaged track did not leave the runnable queue") {
            reopened.snapshot().skipped[corrupt.lastPathComponent] != nil && !reopened.snapshot().hasSchedulableWork
        }
        let failedCheckpoint = reopened.snapshot()
        precondition(failedCheckpoint.errorCount == 1 && failedCheckpoint.completedTracks == 1)
        reopened.setBackgroundAnalysisEnabled(false)
        let retry = Worker()
        retry.update(urls: imported + [corrupt], root: cache) { _, _ in }
        wait("Damaged track retry checkpoint did not survive restart") {
            retry.snapshot().queueReady == true && retry.snapshot().skipped[corrupt.lastPathComponent] != nil
        }
        precondition(retry.snapshot().errorCount == 0 && !retry.snapshot().hasSchedulableWork)
        try FileManager.default.removeItem(at: corrupt)
        reopened.update(urls: imported, root: cache) { _, _ in }
        wait("Removing a bad audio file did not leave existing stages intact") {
            reopened.snapshot().queueReady == true && reopened.snapshot().completedTracks == 1
        }
        reopened.reset()
        wait("No reset index status") { reopened.snapshot().coverage.isEmpty && reopened.snapshot().cacheEntries == 0 }
        precondition(reopened.snapshot().total == 1)
        var rebuilt: Analysis?
        reopened.update(urls: imported, root: cache) { _, result in rebuilt = result }
        reopened.setEnabled(true)
        wait("Reset worker failed to re-register and publish") { rebuilt?.embedding.count == 1536 }
        reopened.setEnabled(false)
        wait("Worker did not stop") { reopened.snapshot().pauseReason == "App inactive" }
        let deadline = Runtime()
        let blocked = DispatchSemaphore(value: 0)
        do {
            defer { blocked.signal() }
            do {
                _ = try deadline.run(timeout: 0.02) { blocked.wait(); return 1 }
                fatalError("A blocked inference should time out")
            } catch Runtime.Failure.timeout {}
            do {
                _ = try deadline.run { return 7 }
                fatalError("A quarantined worker should not receive more jobs")
            } catch Runtime.Failure.stalled {}
            struct DiagnosticExport: Encodable { let index: IntelligenceIndexStats }
            let json = try JSONEncoder().encode(DiagnosticExport(index: reopened.snapshot()))
            precondition(!json.isEmpty && reopened.snapshot().submittedFiles == 1)
        }
        print("Intelligence pipeline: actual partial restart, CPU MERT, DSP, loudness, true peak, Basic Pitch, YAMNet, Open-Unmix scan, background permission, history and four ranked vibes passed")
    }
}
