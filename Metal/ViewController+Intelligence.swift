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
        let library = files ?? tracks.map(\.url)
        let byID = Dictionary(library.map { ($0.lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let engaged = (listeningTelemetry.sessions ?? []).reversed().lazy
            .filter { MetalIntelligence.reward($0) != 0 }.map(\.filename).prefix(120)
        let ordered = favoriteTracks.sorted() + Array(engaged)
        let urls = (ordered + library.map(\.lastPathComponent)).compactMap { id in
            seen.insert(id).inserted ? byID[id] : nil
        }
        intelligenceIndexer.update(urls: urls, root: IntelligenceBackgroundAnalysis.indexDirectory) { [weak self] id, analysis in
            guard let self, self.intelligenceIndexGeneration == generation else { return }
            self.intelligenceAnalyses[id] = analysis
            self.lastMixExtensionAttempt = nil
            self.scheduleWidgetRecommendationsPublish(delay: 3)
            if self.intelligenceReplayIDs.contains(id) { self.loadIntelligenceDetails(id) }
        }
        updateIntelligenceDetailTargets(library: Set(byID.keys))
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

    func updateIntelligenceDetailTargets(library: Set<String>? = nil) {
        let targets = IntelligenceDetailTargets.select(
            library: library ?? Set(tracks.map { $0.url.lastPathComponent }), favorites: favoriteTracks,
            events: listeningTelemetry.sessions ?? [])
        let defaults = UserDefaults.standard
        let previous = defaults.data(forKey: IntelligenceDetailTargets.storageKey)
            .flatMap { try? JSONDecoder().decode(IntelligenceDetailTargets.self, from: $0) }
        if targets != previous, let data = try? JSONEncoder().encode(targets) {
            defaults.set(data, forKey: IntelligenceDetailTargets.storageKey)
        }
        intelligenceIndexer.setDetailTargets(enriched: targets.enriched, full: targets.full)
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
        IntelligenceBackgroundAnalysis.shared.setForeground(active)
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

    var intelligenceMood: PulseMood? {
        UserDefaults.standard.string(forKey: PulseMood.preferenceKey).flatMap(PulseMood.init(rawValue:))
    }

    private var moodThresholds: [String: Double] {
        let manifest = MusicTagModel.manifest
        let rows = (manifest?.metrics ?? []) + (manifest?.supplementalProbes ?? [])
        let moodIDs = Set(PulseMood.allCases.map(\.descriptorID))
        return Dictionary(rows.compactMap { row -> (String, Double)? in
            guard moodIDs.contains(row.label), let threshold = row.validationThreshold,
                  (0..<1).contains(threshold), threshold > 0 else { return nil }
            return (row.label, threshold)
        }, uniquingKeysWith: { first, _ in first })
    }

    @discardableResult
    func setIntelligenceMood(_ mood: PulseMood?) -> Bool {
        if let mood, moodThresholds[mood.descriptorID] == nil,
           !tracks.contains(where: { $0.explicitMoodLabels.contains(mood.descriptorID) }) { return false }
        guard intelligenceMood != mood else { return true }
        UserDefaults.standard.set(mood?.rawValue, forKey: PulseMood.preferenceKey)
        pulseContinuationRequest = nil
        lastMixExtensionAttempt = nil
        if playbackSource == .pulseVibe {
            currentPlaybackContext = pulsePlaybackContext
            playerHeaderLabel?.text = currentPlaybackContext
            replaceMixUpcoming(keepQueueIfEmpty: true)
        }
        lastWidgetSelection = nil
        scheduleWidgetRecommendationsPublish()
        return true
    }

    var pulsePlaybackContext: String {
        "YOUR VIBE · " + pulseVibe.title.uppercased()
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
        return intelligenceRankingWork(from: vibeCandidates(), previousTrackID: previous?.previous ?? current,
            recentTrackIDs: previous?.recent ?? [], reservedTrackIDs: previous?.reserved ?? Set(current.map { [$0] } ?? []),
            previousUpcoming: previous?.upcoming ?? [], seed: previous?.seed ?? 1)
    }

    func intelligenceRankingWork(from candidates: [DailyMixCandidate], previousTrackID: String?,
        recentTrackIDs: [String], reservedTrackIDs: Set<String>, previousUpcoming: [String],
        seed: UInt64, mode: PulseVibe? = nil, date: Date = Date()) -> () -> IntelligenceRankingContext {
        let calendar = Calendar.current
        let history = listeningTelemetry.sessions ?? []
        let analyses = intelligenceLearningCatalog()
        let favorites = favoriteTracks
        let changes = listeningTelemetry.favoriteChanges ?? []
        let vibe = mode ?? pulseVibe
        let mood = intelligenceMood
        let thresholds = moodThresholds
        return {
            let profile = MetalIntelligence.fit(events: history, analyses: analyses,
                favorites: favorites, previous: previousTrackID, now: date.timeIntervalSince1970,
                hour: calendar.component(.hour, from: date), weekday: calendar.component(.weekday, from: date),
                favoriteChanges: changes)
            return IntelligenceRankingContext(candidates: candidates, profile: profile,
                analyses: analyses, vibe: vibe, now: date.timeIntervalSince1970, previous: previousTrackID,
                recent: recentTrackIDs, reserved: reservedTrackIDs, upcoming: previousUpcoming, seed: seed, events: history,
                favoriteChanges: changes, mood: mood, moodThresholds: thresholds)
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
            IntelligenceBackgroundAnalysis.shared.cancel()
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

@MainActor
final class IntelligenceBackgroundAnalysis {
    static let shared = IntelligenceBackgroundAnalysis()
    static let title = "Indexing Library"
    static var indexDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MetalIntelligence", isDirectory: true)
    }

    struct Session: Codable {
        let identifier: String
        let date: Date
        let state: String
        let reason: String
        let track: String?
        let stage: String?
        let checkpoint: Date?
        let errorCode: Int?

        var summary: String {
            [date.formatted(), state, reason, identifier, track, stage,
             checkpoint.map { "Saved " + $0.formatted() }, errorCode.map { "Error \($0)" }]
                .compactMap { $0 }.joined(separator: " · ")
        }
    }

    private let worker = IntelligenceIndexer.shared
    private let scheduler = BGTaskScheduler.shared
    private let sessionKey = "Metal_IndexingLibraryBackgroundSession"
    private(set) var lastSession: Session?
    private(set) var lastInterruption: Session?
    private(set) var lastBackgroundCheckpointAt: Date?
    private var timer: Timer?
    private var grant: BGTask?
    private var grantToken: UUID?
    private var foreground = false
    private var registered = false
    private var processingQueued = false
    private var checkingRequests = false
    private var nextSubmission = Date.distantPast
    private var submissionRetry = Date.distantPast
    private var needsLibraryRetry = false
    private var importRequest: String?
    private var importIDs: Set<String> = []

    private var prefix: String { (Bundle.main.bundleIdentifier ?? "") + ".analysis." }
    private var processingID: String { prefix + "processing" }
    private var permitted: [String] {
        Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
    }
    private(set) var status = "Waiting for library"

    func register() {
        if let data = UserDefaults.standard.data(forKey: IntelligenceDetailTargets.storageKey),
           let targets = try? JSONDecoder().decode(IntelligenceDetailTargets.self, from: data) {
            worker.setDetailTargets(enriched: targets.enriched, full: targets.full)
        }
        lastBackgroundCheckpointAt = UserDefaults.standard.object(forKey: sessionKey + ".checkpoint") as? Date
        if let data = UserDefaults.standard.data(forKey: sessionKey + ".interruption") {
            lastInterruption = try? JSONDecoder().decode(Session.self, from: data)
        }
        if let data = UserDefaults.standard.data(forKey: sessionKey),
           let previous = try? JSONDecoder().decode(Session.self, from: data) {
            lastSession = previous
            if previous.state == "Running" || previous.state == "Paused" {
                lastSession = Session(identifier: previous.identifier, date: Date(), state: "Interrupted",
                    reason: "Process interruption observed on launch. End time and system reason unknown.",
                    track: previous.track, stage: previous.stage, checkpoint: previous.checkpoint, errorCode: nil)
                lastInterruption = lastSession
                save()
            }
        }
        guard permitted.contains(processingID) else {
            status = "Background identifiers do not match this signed installation"
            return
        }
        registered = scheduler.register(forTaskWithIdentifier: processingID, using: nil) { task in
            DispatchQueue.main.async { Self.shared.begin(task) }
        }
        status = registered ? "Waiting for library" : "iOS rejected registration of Indexing Library"
    }

    func setForeground(_ active: Bool) {
        if foreground != active {
            // The scheduler may have removed the request while Metal was suspended.
            processingQueued = false
        }
        foreground = active
        reconcile()
        if !active { submitProcessing(allowBeforeHydration: true) }
        monitor()
    }

    /// The continued processing request belongs to this user-initiated import only.
    /// Deferred processing handles the rest of the library, including subsequent launches.
    func didImport(_ ids: Set<String>) {
        guard #available(iOS 26.0, *), ids.count >= 20, foreground,
              importRequest == nil, grant == nil, permitted.contains(prefix + "*") else { return }
        let id = prefix + "import." + UUID().uuidString
        guard scheduler.register(forTaskWithIdentifier: id, using: nil, launchHandler: { task in
            DispatchQueue.main.async { Self.shared.begin(task) }
        }) else {
            record(id, "Failed", "iOS rejected registration of the import request")
            return
        }
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: Self.title,
            subtitle: "Preparing \(ids.count) imported tracks")
        request.strategy = .queue
        do {
            try scheduler.submit(request)
            importRequest = id
            importIDs = ids
            status = "Queued · Waiting for iOS to start the import analysis"
        } catch {
            record(id, "Failed", error.localizedDescription, code: (error as NSError).code)
        }
    }

    private func begin(_ task: BGTask) {
        let id = task.identifier
        if id == processingID { processingQueued = false }
        let isImport = id == importRequest
        guard id == processingID || isImport else {
            task.setTaskCompleted(success: true)
            return
        }
        guard grant == nil else {
            if isImport { importRequest = nil; importIDs.removeAll() }
            task.setTaskCompleted(success: true)
            return
        }
        grant = task
        let token = UUID()
        grantToken = token
        task.expirationHandler = {
            DispatchQueue.main.async {
                guard Self.shared.grantToken == token else { return }
                Self.shared.finish("Expired", "iOS ended the session; system reason unknown. Saved checkpoints will resume.",
                    success: false, delay: 300)
            }
        }
        needsLibraryRetry = false
        let previousIndex = worker.snapshot()
        if !previousIndex.libraryRegistered || previousIndex.storageError != nil {
            do {
                let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("All", isDirectory: true)
                if !FileManager.default.fileExists(atPath: folder.path) {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                }
                let urls = try LocalAudioFiles.urls(in: folder).sorted { $0.lastPathComponent < $1.lastPathComponent }
                worker.update(urls: urls, root: Self.indexDirectory)
            } catch {
                needsLibraryRetry = true
                finish("Interrupted", "Could not open the library: " + error.localizedDescription,
                    success: true, delay: 900, code: (error as NSError).code)
                submitProcessing()
                return
            }
        }
        worker.setBackgroundAnalysisEnabled(true)
        record(id, "Running", "iOS granted background execution")
        monitor()
    }

    private func monitor() {
        let stats = worker.snapshot()
        let needed = grant != nil || (foreground && (stats.queueReady != true ||
            stats.hasSchedulableWork || processingQueued || importRequest != nil))
        if needed && timer == nil {
            let timer = Timer(timeInterval: 3, repeats: true) { _ in
                DispatchQueue.main.async { Self.shared.reconcile() }
            }
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
        } else if !needed {
            timer?.invalidate()
            timer = nil
        }
    }

    private func reconcile() {
        let stats = worker.snapshot()
        saveBackgroundCheckpoint(stats)
        guard stats.libraryRegistered, stats.queueReady == true else { return }
        let hasWork = stats.hasSchedulableWork
        if let task = grant {
            let id = task.identifier
            if let error = stats.storageError {
                finish("Interrupted", "Index storage: " + error, success: true, delay: 900)
            } else if !hasWork {
                let reason = stats.workerState == "Failed" ? "Available stages finished. See skipped tracks and model status." : "Indexing complete"
                finish("Completed", reason, success: true)
            } else if !foreground, let reason = stats.pauseReason, reason != "App inactive" {
                finish("Paused", reason, success: true, delay: 300)
            } else {
                status = stats.pauseReason.map { "Paused · " + $0 } ?? "Running · iOS granted background execution"
                if #available(iOS 26.0, *), let continued = task as? BGContinuedProcessingTask {
                    let pending = stats.pendingInitialTrackIDs ?? []
                    let remaining = importIDs.intersection(pending).count
                    if remaining == 0 {
                        finish("Completed", "Initial analysis of imported tracks finished. Detailed analysis continues automatically.", success: true)
                    } else {
                        continued.progress.totalUnitCount = Int64(importIDs.count)
                        continued.progress.completedUnitCount = Int64(importIDs.count - remaining)
                        continued.updateTitle(Self.title, subtitle: stats.pauseReason.map { "Paused · " + $0 }
                            ?? [stats.inFlightStage ?? stats.phase, stats.activeTrack, "\(remaining) imported tracks remaining"]
                                .compactMap { $0 }.joined(separator: " · "))
                    }
                }
                if grant != nil, lastSession?.checkpoint != stats.lastCheckpointAt {
                    let old = lastSession
                    lastSession = Session(identifier: id, date: old?.date ?? Date(), state: "Running",
                        reason: old?.reason ?? "iOS granted background execution",
                        track: stats.lastCheckpointTrack, stage: stats.lastCheckpointStage,
                        checkpoint: stats.lastCheckpointAt, errorCode: nil)
                    save()
                }
            }
        }
        // Keep a successor on iOS's schedule in case the current process is
        // killed without an expiration callback.
        if hasWork { submitProcessing() }
        else if !hasWork, processingQueued {
            scheduler.cancel(taskRequestWithIdentifier: processingID)
            processingQueued = false
            if grant == nil, registered, stats.workerState != "Failed" { status = "Indexing complete" }
        } else if !hasWork, grant == nil, registered, stats.workerState == "Completed" {
            status = "Indexing complete"
        }
        if !hasWork, let id = importRequest, grant?.identifier != id {
            scheduler.cancel(taskRequestWithIdentifier: id)
            importRequest = nil
            importIDs.removeAll()
            record(id, "Completed", "Foreground analysis finished before iOS started the import request")
        }
        monitor()
    }

    private func submitProcessing(allowBeforeHydration: Bool = false) {
        guard registered, !processingQueued, !checkingRequests, Date() >= submissionRetry else { return }
        checkingRequests = true
        let id = processingID
        scheduler.getPendingTaskRequests { requests in
            let alreadyQueued = requests.contains { $0.identifier == id }
            DispatchQueue.main.async { Self.shared.submitAfterChecking(alreadyQueued, allowBeforeHydration: allowBeforeHydration) }
        }
    }

    private func submitAfterChecking(_ alreadyQueued: Bool, allowBeforeHydration: Bool) {
        checkingRequests = false
        let stats = worker.snapshot()
        guard LibraryIndexBackgroundWork.shouldRequest(stats, retryOpeningLibrary: needsLibraryRetry,
            leavingForeground: allowBeforeHydration) else {
            if alreadyQueued, stats.queueReady == true { scheduler.cancel(taskRequestWithIdentifier: processingID) }
            return
        }
        if alreadyQueued {
            processingQueued = true
            if grant == nil { status = "Queued · Waiting for background processing" }
            return
        }
        let request = BGProcessingTaskRequest(identifier: processingID)
        request.requiresExternalPower = false
        request.requiresNetworkConnectivity = false
        request.earliestBeginDate = LibraryIndexBackgroundWork.earliestStart(now: Date(),
            notBefore: nextSubmission, activeGrant: grant != nil)
        do {
            try scheduler.submit(request)
            processingQueued = true
            if grant == nil { status = "Queued · Waiting for background processing" }
        } catch {
            submissionRetry = Date().addingTimeInterval(900)
            record(processingID, "Failed to schedule", error.localizedDescription, code: (error as NSError).code)
        }
    }

    func cancel() {
        if let id = importRequest { scheduler.cancel(taskRequestWithIdentifier: id) }
        importRequest = nil
        importIDs.removeAll()
        scheduler.cancel(taskRequestWithIdentifier: processingID)
        processingQueued = false
        needsLibraryRetry = false
        if grant != nil { finish("Canceled", "Index was reset at the user's request", success: true) }
    }

    private func finish(_ state: String, _ reason: String, success: Bool, delay: TimeInterval = 0, code: Int? = nil) {
        guard let task = grant else { return }
        grant = nil
        grantToken = nil
        worker.setBackgroundAnalysisEnabled(false)
        saveBackgroundCheckpoint(worker.snapshot())
        if task.identifier == importRequest {
            importRequest = nil
            importIDs.removeAll()
        }
        if delay > 0 {
            nextSubmission = Date().addingTimeInterval(delay)
            if processingQueued {
                scheduler.cancel(taskRequestWithIdentifier: processingID)
                processingQueued = false
            }
        }
        record(task.identifier, state, reason, code: code)
        task.expirationHandler = nil
        task.setTaskCompleted(success: success)
        if delay > 0 { submitProcessing() }
        monitor()
    }

    private func saveBackgroundCheckpoint(_ stats: IntelligenceIndexStats) {
        guard let date = stats.lastBackgroundCheckpointAt,
              lastBackgroundCheckpointAt.map({ $0 < date }) ?? true else { return }
        lastBackgroundCheckpointAt = date
        UserDefaults.standard.set(date, forKey: sessionKey + ".checkpoint")
    }

    private func record(_ id: String, _ state: String, _ reason: String, code: Int? = nil) {
        status = state + " · " + reason
        let stats = worker.snapshot()
        lastSession = Session(identifier: id, date: Date(), state: state, reason: reason,
            track: stats.activeTrack ?? stats.lastCheckpointTrack, stage: stats.inFlightStage ?? stats.lastCheckpointStage,
            checkpoint: stats.lastCheckpointAt, errorCode: code)
        if ["Interrupted", "Expired", "Canceled", "Paused"].contains(state) { lastInterruption = lastSession }
        save()
    }

    private func save() {
        if let lastSession, let data = try? JSONEncoder().encode(lastSession) {
            UserDefaults.standard.set(data, forKey: sessionKey)
        }
        if let lastInterruption, let data = try? JSONEncoder().encode(lastInterruption) {
            UserDefaults.standard.set(data, forKey: sessionKey + ".interruption")
        }
    }
}
