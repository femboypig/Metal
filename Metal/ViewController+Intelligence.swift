import UIKit
import AVFoundation
import BackgroundTasks

extension ViewController {
    func ensureIntelligenceLibrarySubmitted() {
        guard !tracks.isEmpty, intelligenceIndexer.snapshot().submittedFiles == 0 else { return }
        refreshIntelligenceIndex()
    }

    func refreshIntelligenceIndex(files: [URL]? = nil) {
        intelligenceLibraryError = nil
        intelligenceIndexGeneration += 1
        let generation = intelligenceIndexGeneration
        intelligenceAnalyses.removeAll()
        intelligenceDetails.removeAll()
        intelligenceDetailOrder.removeAll()
        var root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root.appendPathComponent("MetalIntelligence", isDirectory: true)
        let library = files ?? tracks.map(\.url)
        let byID = Dictionary(library.map { ($0.lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let engaged = (listeningTelemetry.sessions ?? []).reversed().lazy
            .filter { MetalIntelligence.reward($0) != 0 }.map(\.filename).prefix(120)
        let ordered = favoriteTracks.sorted() + Array(engaged)
        let urls = (ordered + library.map(\.lastPathComponent)).compactMap { id in
            seen.insert(id).inserted ? byID[id] : nil
        }
        intelligenceIndexer.update(urls: urls, root: root) { [weak self] id, analysis in
            guard let self, self.intelligenceIndexGeneration == generation else { return }
            self.intelligenceAnalyses[id] = analysis
            self.lastMixExtensionAttempt = nil
            if self.intelligenceReplayIDs.contains(id) { self.loadIntelligenceDetails(id) }
        }
        let replayIDs = intelligenceReplayIDs
        for event in (listeningTelemetry.sessions ?? []).suffix(150) where replayIDs.contains(event.filename) {
            for range in (event.replayedRanges ?? []).suffix(3) {
                intelligenceIndexer.prioritizeReplay(id: event.filename, range: range)
            }
        }
        intelligenceLyricRestore?.cancel()
        intelligenceLyricProfiles.removeAll()
        intelligenceLyricRestore = Task { [weak self] in
            let restored = await LyricSemanticsIndex.shared.cached(urls)
            guard !Task.isCancelled, let self, self.intelligenceIndexGeneration == generation else { return }
            self.intelligenceLyricProfiles = restored.merging(self.intelligenceLyricProfiles) { _, current in current }
        }
        updateIntelligenceActivity()
    }

    func indexIntelligenceLyrics(track: Track, document: LyricsDocument? = nil) {
        let id = track.url.lastPathComponent
        if document == nil && intelligenceLyricProfiles[id] != nil { return }
        let active = viewIfLoaded?.window?.windowScene.map { $0.activationState == .foregroundActive }
            ?? (UIApplication.shared.applicationState == .active)
        guard active, !ProcessInfo.processInfo.isLowPowerModeEnabled,
              ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else { return }
        intelligenceLyricTask?.cancel()
        intelligenceLyricTask = Task { [weak self] in
            let base: LyricsDocument?
            if let document { base = document }
            else {
                // Resolve only existing lyrics. The network lookup remains an
                // explicit part of Metal's Lyrics feature, never personalization.
                let library = LyricsService.shared
                let identity = await library.identifier(url: track.url)
                guard !identity.isEmpty, !Task.isCancelled else { return }
                base = await library.store.resolved(identity)
            }
            guard let base, !base.instrumental, !Task.isCancelled else { return }
            let lines = base.lines.filter { $0.background != true }.map {
                LyricSemanticLine(text: $0.text, start: base.synchronized ? $0.time.map { $0 + base.offset } : nil)
            }
            do {
                let result = try await LyricSemanticsIndex.shared.analyze(lines, track: track.url)
                guard !Task.isCancelled, let self, let result,
                      self.tracks.contains(where: { $0.url == track.url }) else { return }
                self.intelligenceLyricProfiles[id] = result.compact
                self.intelligenceLyricError = nil
                self.lastMixExtensionAttempt = nil
            } catch {
                self?.intelligenceLyricError = error.localizedDescription
            }
        }
    }

    func intelligenceLearningCatalog() -> [String: IntelligenceAnalysis] {
        var catalog = intelligenceAnalyses.merging(intelligenceDetails) { _, details in details }
        for (id, text) in intelligenceLyricProfiles where catalog[id] != nil {
            catalog[id]?.lyricEmbedding = text.embedding
        }
        return catalog
    }

    @objc func trackIntelligenceInterruption(_ notification: Notification) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.trackIntelligenceInterruption(notification) }
            return
        }
        guard let value = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              AVAudioSession.InterruptionType(rawValue: value) == .began,
              let player = audioPlayer, telemetrySessionFilename != nil else { return }
        finishListeningTelemetry(completed: false, skipped: false,
            progress: player.duration > 0 ? player.currentTime / player.duration : 0, reason: .interruption)
    }

    func updateIntelligenceActivity(sceneActive: Bool? = nil) {
        let viewScene = viewIfLoaded?.window?.windowScene
        let active = sceneActive ?? viewScene.map { $0.activationState == .foregroundActive }
            ?? (UIApplication.shared.applicationState == .active)
        if active, intelligenceLibraryError != nil { loadLocalTracks() }
        intelligenceIndexer.setEnabled(active)
    }

    func loadCurrentIntelligenceProfile(_ completion: @escaping (MetalIntelligence.Profile) -> Void) {
        let date = Date()
        let calendar = Calendar.current
        let events = listeningTelemetry.sessions ?? []
        let analyses = intelligenceLearningCatalog()
        let favorites = favoriteTracks
        let previous = currentPlaybackTrack()?.url.lastPathComponent
        let changes = listeningTelemetry.favoriteChanges ?? []
        DispatchQueue.global(qos: .utility).async {
            let profile = MetalIntelligence.fit(events: events, analyses: analyses,
                favorites: favorites, previous: previous, now: date.timeIntervalSince1970,
                hour: calendar.component(.hour, from: date), weekday: calendar.component(.weekday, from: date),
                favoriteChanges: changes)
            DispatchQueue.main.async { completion(profile) }
        }
    }

    var intelligenceReplayIDs: Set<String> {
        Set((listeningTelemetry.sessions ?? []).reversed()
            .lazy.filter { !($0.replayedRanges ?? []).isEmpty }.prefix(12).map(\.filename))
    }

    func loadIntelligenceDetails(_ id: String) {
        let generation = intelligenceIndexGeneration
        intelligenceIndexer.loadDetails(id: id) { [weak self] result in
            guard let self, self.intelligenceIndexGeneration == generation, let result else { return }
            self.intelligenceDetails[id] = result
            self.intelligenceDetailOrder.removeAll { $0 == id }
            self.intelligenceDetailOrder.append(id)
            if self.intelligenceDetailOrder.count > 20 {
                let replay = self.intelligenceReplayIDs
                let index = self.intelligenceDetailOrder.firstIndex { !replay.contains($0) } ?? 0
                self.intelligenceDetails.removeValue(forKey: self.intelligenceDetailOrder.remove(at: index))
            }
        }
    }

    func pulseRankingWork(from candidates: [DailyMixCandidate], previousTrackID: String?,
        recentTrackIDs: [String], reservedTrackIDs: Set<String>, previousUpcoming: [String],
        seed: UInt64) -> () -> (IntelligenceRankingContext, [String]) {
        let work = intelligenceRankingWork(from: candidates, previousTrackID: previousTrackID,
            recentTrackIDs: recentTrackIDs, reservedTrackIDs: reservedTrackIDs, previousUpcoming: previousUpcoming, seed: seed)
        return {
            let context = work()
            return (context, context.rank(.expanded).map(\.trackID))
        }
    }

    func intelligenceComparisonWork() -> () -> IntelligenceRankingContext {
        let previous = intelligenceRanking
        let current = currentPlaybackTrack()?.url.lastPathComponent
        return intelligenceRankingWork(from: dailyMixCandidates(), previousTrackID: previous?.previous ?? current,
            recentTrackIDs: previous?.recent ?? [], reservedTrackIDs: previous?.reserved ?? Set(current.map { [$0] } ?? []),
            previousUpcoming: previous?.upcoming ?? [], seed: previous?.seed ?? 1)
    }

    private func intelligenceRankingWork(from candidates: [DailyMixCandidate], previousTrackID: String?,
        recentTrackIDs: [String], reservedTrackIDs: Set<String>, previousUpcoming: [String],
        seed: UInt64) -> () -> IntelligenceRankingContext {
        let date = Date()
        let calendar = Calendar.current
        let history = listeningTelemetry.sessions ?? []
        let analyses = intelligenceLearningCatalog()
        let favorites = favoriteTracks
        let changes = listeningTelemetry.favoriteChanges ?? []
        let vibe = pulseVibe
        return {
            let profile = MetalIntelligence.fit(events: history, analyses: analyses,
                favorites: favorites, previous: previousTrackID, now: date.timeIntervalSince1970,
                hour: calendar.component(.hour, from: date), weekday: calendar.component(.weekday, from: date),
                favoriteChanges: changes)
            return IntelligenceRankingContext(candidates: candidates, profile: profile,
                analyses: analyses, vibe: vibe, now: date.timeIntervalSince1970, previous: previousTrackID,
                recent: recentTrackIDs, reserved: reservedTrackIDs, upcoming: previousUpcoming, seed: seed, events: history,
                favoriteChanges: changes)
        }
    }

    func publishPulseRanking(_ context: IntelligenceRankingContext, selected: [String]) {
        intelligenceRanking = context
        if !context.profile.fragments.isEmpty {
            for id in selected.prefix(6) where intelligenceDetails[id] == nil { loadIntelligenceDetails(id) }
        }
    }

    func intelligentPulseTracks(from candidates: [DailyMixCandidate], previousTrackID: String?,
        recentTrackIDs: [String], reservedTrackIDs: Set<String>, previousUpcoming: [String],
        seed: UInt64) -> [String] {
        let (context, selected) = pulseRankingWork(from: candidates, previousTrackID: previousTrackID,
            recentTrackIDs: recentTrackIDs, reservedTrackIDs: reservedTrackIDs,
            previousUpcoming: previousUpcoming, seed: seed)()
        publishPulseRanking(context, selected: selected)
        return selected
    }

    func confirmIntelligenceReset() {
        let alert = UIAlertController(title: "Reset Music Personalization?",
            message: "This clears your listening history and saved music and lyric analysis. Your music, lyrics, and Favorites stay on this device.",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Reset", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.intelligenceIndexGeneration += 1
            self.intelligenceAnalyses.removeAll()
            self.intelligenceLyricRestore?.cancel()
            self.intelligenceLyricTask?.cancel()
            self.intelligenceLyricProfiles.removeAll()
            if #available(iOS 26.0, *), IntelligenceBackgroundAnalysis.shared.requested {
                IntelligenceBackgroundAnalysis.shared.cancel()
            }
            self.intelligenceIndexer.reset()
            self.listeningTelemetry = ListeningTelemetryDocument()
            self.telemetrySessionFilename = nil
            self.intelligenceReplayTarget = nil
            self.intelligenceSeeks.removeAll()
            self.intelligenceReplayedRanges.removeAll()
            self.pendingManualSelection = nil
            self.mixSessionRecentIDs.removeAll()
            self.lastMixExtensionAttempt = nil
            self.intelligenceRanking = nil
            self.pulseContinuationRequest = nil
            self.intelligenceDetails.removeAll()
            self.intelligenceDetailOrder.removeAll()
            self.saveListeningTelemetry()
            if let track = self.currentPlaybackTrack(), self.audioPlayer?.isPlaying == true {
                self.startListeningTelemetry(for: track, resumed: true)
            }
            self.intelligenceLyricTask?.cancel()
            Task { [weak self] in
                do { try await LyricSemanticsIndex.shared.reset() }
                catch { self?.intelligenceLyricError = error.localizedDescription }
                self?.refreshIntelligenceIndex()
            }
        })
        present(alert, animated: true)
    }
}

@available(iOS 26.0, *)
@MainActor
final class IntelligenceBackgroundAnalysis {
    static let shared = IntelligenceBackgroundAnalysis()
    private weak var owner: ViewController?
    private var identifier: String?
    private var task: BGContinuedProcessingTask?
    private var timer: Timer?
    private var pendingAt: Date?
    private var units = 0

    private(set) var status = "Continue indexing when the system allows background work"
    var requested: Bool { identifier != nil }

    func submit(owner: ViewController) {
        guard !requested, UIApplication.shared.applicationState == .active,
              let bundle = Bundle.main.bundleIdentifier else { return }
        let prefix = bundle + ".analysis."
        let configured = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String]
        guard configured?.contains(prefix + "*") == true else {
            status = "Background identifiers do not match this signed installation"
            return
        }
        let snapshot = owner.intelligenceIndexer.snapshot()
        guard snapshot.libraryRegistered, !owner.tracks.isEmpty, snapshot.workerState != "Completed" else {
            status = "There is no analysis to continue"
            return
        }
        owner.ensureIntelligenceLibrarySubmitted()
        self.owner = owner
        let id = prefix + UUID().uuidString
        let scheduler = BGTaskScheduler.shared
        let registered = scheduler.register(forTaskWithIdentifier: id, using: nil) { task in
            guard let task = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            DispatchQueue.main.async { Self.shared.start(task, id: id) }
        }
        guard registered else {
            status = "iOS could not register background analysis"
            return
        }
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: "Finish Library Analysis",
            subtitle: "Preparing the local audio index")
        request.strategy = .fail
        do {
            try scheduler.submit(request)
            identifier = id
            pendingAt = Date()
            units = 0
            status = "Waiting for iOS to start analysis"
            timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
                DispatchQueue.main.async { Self.shared.update() }
            }
        } catch {
            status = error.localizedDescription
        }
    }

    private func start(_ task: BGContinuedProcessingTask, id: String) {
        guard identifier == id, let owner else {
            task.setTaskCompleted(success: false)
            return
        }
        self.task = task
        let worker = owner.intelligenceIndexer
        task.expirationHandler = { [weak worker] in
            worker?.setBackgroundAnalysisEnabled(false)
            DispatchQueue.main.async {
                guard Self.shared.identifier == id else { return }
                Self.shared.finish(success: false, "Background analysis ended. Saved checkpoints will resume in Metal.")
            }
        }
        worker.setBackgroundAnalysisEnabled(true)
        status = "Background analysis active"
        update()
    }

    private func update() {
        guard requested, let owner else {
            if requested { finish(success: false, "The library is unavailable") }
            return
        }
        guard let task else {
            if pendingAt.map({ Date().timeIntervalSince($0) > 30 }) == true {
                finish(success: false, "iOS did not start background analysis")
            }
            return
        }
        let snapshot = owner.intelligenceIndexer.snapshot()
        if snapshot.workerState == "Completed" {
            finish(success: true, "Library analysis complete")
            return
        }
        if snapshot.workerState == "Failed" {
            finish(success: false, snapshot.workerReason ?? "Some analysis stages could not complete")
            return
        }
        let remaining = (snapshot.queuedQuick ?? 0) + snapshot.queuedSurvey + snapshot.queuedDetail
        units = max(units, max(1, remaining))
        task.progress.totalUnitCount = Int64(units)
        task.progress.completedUnitCount = Int64(max(0, units - remaining))
        let nextStatus = snapshot.pauseReason ?? "\(snapshot.queuedDetail) tracks with detail remaining"
        if status != nextStatus {
            status = nextStatus
            task.updateTitle("Finish Library Analysis", subtitle: status)
        }
    }

    func cancel() {
        finish(success: false, "Background analysis canceled. Checkpoints saved.")
    }

    private func finish(success: Bool, _ message: String) {
        let id = identifier
        let finishing = task
        identifier = nil
        task = nil
        pendingAt = nil
        timer?.invalidate()
        timer = nil
        owner?.intelligenceIndexer.setBackgroundAnalysisEnabled(false)
        if let finishing {
            finishing.expirationHandler = nil
            if success { finishing.progress.completedUnitCount = finishing.progress.totalUnitCount }
            finishing.setTaskCompleted(success: success)
        } else if let id {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id)
        }
        status = message
    }
}
