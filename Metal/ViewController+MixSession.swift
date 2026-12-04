import Library
#if canImport(Core)
import Core
#endif
import UIKit

extension ViewController {
    var isContinuousMix: Bool { playbackSource == .trackVibe || playbackSource == .pulseVibe }

    var pulseRecentListeningIDs: [String] {
        let since = Date().timeIntervalSince1970 - 6 * 3600
        let history = (listeningTelemetry.sessions ?? []).suffix(180)
            .filter { $0.timestamp >= since && $0.reason != .failure }.map(\.filename)
        return history + mixSessionRecentIDs
    }

    /// Starts from the song already playing, including its current position and pause state.
    func continueTrackVibe(from track: Track) {
        guard audioPlayer?.url == track.url else { return }
        if aidj.isTransitioning { aidj.cancel(keeping: audioPlayer) }
        audioPlayer?.delegate = self
        recordManualSelection(for: track)
        telemetrySessionWasManual = true
        playbackSource = .trackVibe
        vibeSeedFilename = track.url.lastPathComponent
        mixSessionRecentIDs = [track.url.lastPathComponent]
        lastMixExtensionAttempt = nil
        mixSessionID = UUID().uuidString
        playbackQueue = [track]
        currentTrackIndex = 0
        isRepeatEnabled = false
        currentPlaybackContext = "VIBE · \(track.title)"
        replaceMixUpcoming()
        playerHeaderLabel?.text = currentPlaybackContext
        updatePlayerOptionsMenu()
        updateNowPlayingInfo()
        updateMiniPlayerUI()
        savePlaybackState()
        UISelectionFeedbackGenerator().selectionChanged()
        UIAccessibility.post(notification: .announcement, argument: "Playing more like \(track.title).")
    }

    func shakeTrackVibeIfVisible() {
        guard isPlayerPageVisible, playbackSource == .trackVibe, library.tracks.count > 1,
              UIApplication.shared.applicationState == .active, presentedViewController == nil,
              activeSheetView == nil, !isCarouselAnimating,
              ProcessInfo.processInfo.systemUptime - lastMixShakeTime > 1.6 else { return }
        lastMixShakeTime = ProcessInfo.processInfo.systemUptime
        mixSessionID = UUID().uuidString
        replaceMixUpcoming()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        myWaveView?.shakeMix()
        UIAccessibility.post(notification: .announcement, argument: "Mix reshaped. Current song keeps playing.")
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let origin = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        guard let burst = MixBurstView(frame: view.bounds, origin: origin) else { return }
        burst.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(burst)
    }

    /// Queue indices in actual playback order, including the shuffle history.
    private var mixPlaybackOrder: [Int] {
        let queue = currentQueue
        if isShuffleEnabled, shuffledIndices.count == queue.count,
           Set(shuffledIndices).count == queue.count,
           shuffledIndices.allSatisfy({ queue.indices.contains($0) }) {
            return shuffledIndices
        }
        return Array(queue.indices)
    }

    func playbackQueueSnapshot() -> PlaybackQueueSnapshot {
        let order = mixPlaybackOrder
        let queue = currentQueue
        return PlaybackQueueSnapshot(trackIDs: order.map { queue[$0].url.lastPathComponent },
            source: playbackSource.rawValue, context: currentPlaybackContext,
            seedTrackID: playbackSource == .trackVibe ? vibeSeedFilename : nil,
            currentIndex: mixPosition(in: order))
    }

    private func mixPosition(in order: [Int]) -> Int? {
        guard let index = currentTrackIndex else { return nil }
        return order.firstIndex(of: index)
    }

    private func nextMixTracks(reserving reserved: Set<String>) -> [Track] {
        let candidates = vibeCandidates()
        let previousID = currentPlaybackTrack()?.url.lastPathComponent
        let seedID = playbackSource == .trackVibe ? vibeSeedFilename : previousID
        if playbackSource == .pulseVibe {
            // A rapid series of skips can consume the pre-ranked queue before
            // its refill completes. Use the existing taste scores for a short bridge.
            let options = pulseCustomization
            let eligible = candidates.filter { candidate in
                IntelligenceRankingContext.belongsToMode(candidate, vibe: pulseVibe)
                    && (options.language.map { vibeLanguage(for: candidate.id) == $0 } ?? true)
            }
            var adjustments: [String: Double] = [:]
            if let activity = options.activity {
                for candidate in eligible where candidate.hasAnalyzedVibe {
                    let sound = candidate.vibe
                    adjustments[candidate.id] = activity.adjustment(bpm: sound.bpm, energy: sound.energy,
                        brightness: sound.brightness, dynamics: sound.dynamics)
                }
            }
            let ids = PulseFlowEngine.nextTracks(from: eligible, vibe: pulseVibe, previousTrackID: previousID,
                recentTrackIDs: pulseRecentListeningIDs, reservedTrackIDs: reserved,
                previousUpcoming: pulsePreviousUpcoming, seed: UInt64.random(in: .min ... .max), limit: 3,
                personalization: adjustments, useModeAudioTarget: options.activity == nil,
                allowUnfamiliarCandidates: pulseVibe == .discover || options.language != nil)
            let byID = Dictionary(library.tracks.map { ($0.url.lastPathComponent, $0) }, uniquingKeysWith: { a, _ in a })
            return ids.compactMap { byID[$0] }
        }
        let ids = MixSessionEngine.nextTracks(from: candidates, seedTrackID: seedID,
            previousTrackID: previousID, recentTrackIDs: mixSessionRecentIDs,
            reservedTrackIDs: reserved.union(seedID.map { [$0] } ?? []), randomSeed: UInt64.random(in: .min ... .max))
        let byID = Dictionary(library.tracks.map { ($0.url.lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }

    /// Called before preloading, advancing and crossfading. Append only: current
    /// playback and already scheduled songs stay intact.
    func ensureMixContinuation(minimumUpcoming: Int = 5) {
        guard isContinuousMix, !playbackQueue.isEmpty, !isRepeatEnabled, sleepFadeTimer == nil,
              !aidj.isTransitioning, !isUpdatingMixQueue else { return }
        let order = mixPlaybackOrder
        guard let position = mixPosition(in: order), let current = currentPlaybackTrack() else { return }
        let remaining = order.dropFirst(position + 1)
        guard remaining.count <= minimumUpcoming else { return }
        let reserved = Set(remaining.map { playbackQueue[$0].url.lastPathComponent } + [current.url.lastPathComponent])
        let lastEvent = listeningTelemetry.sessions?.last?.timestamp ?? 0
        let attempt = "\(current.url.lastPathComponent)|\(reserved.sorted())|\(library.tracks.count)|\(audioVibeCache.count)|\(lastEvent)|\(intelligenceAnalyses.count)|\(pulseVibe.rawValue)"
        guard lastMixExtensionAttempt != attempt else { return }
        if !remaining.isEmpty {
            guard pulseContinuationRequest == nil else { return }
            lastMixExtensionAttempt = attempt
            enqueuePulseContinuation(current: current, reserved: reserved, order: order, position: position)
            return
        }
        lastMixExtensionAttempt = attempt
        pulseContinuationRequest = nil
        isUpdatingMixQueue = true
        defer { isUpdatingMixQueue = false }
        appendMixTracks(nextMixTracks(reserving: reserved), order: order, position: position)
    }

    private func continuousRankingWork(current: String, reserved: Set<String>) -> () -> (IntelligenceRankingContext, [String]) {
        let anchored = playbackSource == .trackVibe
        let build = intelligenceRankingWork(from: vibeCandidates(), previousTrackID: current,
            recentTrackIDs: pulseRecentListeningIDs, reservedTrackIDs: reserved,
            previousUpcoming: anchored ? [] : pulsePreviousUpcoming, seed: UInt64.random(in: .min ... .max),
            mode: anchored ? .forYou : pulseVibe, referenceTrackID: anchored ? vibeSeedFilename ?? current : nil)
        return {
            let context = build()
            return (context, context.rank(.expanded).map(\.trackID))
        }
    }

    private func stillMatchesMix(_ source: ListeningSource, context: IntelligenceRankingContext) -> Bool {
        guard playbackSource == source else { return false }
        if source == .trackVibe { return vibeSeedFilename == context.referenceTrackID }
        return pulseVibe == context.vibe && pulseCustomization == context.customization
    }

    private func enqueuePulseContinuation(current: Track, reserved: Set<String>, order: [Int], position: Int) {
        let request = UUID()
        pulseContinuationRequest = request
        let queue = playbackQueue.map(\.url)
        let source = current.url.lastPathComponent
        let historyEnd = listeningTelemetry.sessions?.last?.timestamp
        let favoriteVersion = listeningTelemetry.favoriteChanges?.last?.timestamp
        let libraryCount = library.tracks.count
        let shuffle = isShuffleEnabled
        let playbackSource = self.playbackSource
        let work = continuousRankingWork(current: source, reserved: reserved)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (context, ids) = work()
            DispatchQueue.main.async {
                guard let self, self.pulseContinuationRequest == request else { return }
                self.pulseContinuationRequest = nil
                guard self.stillMatchesMix(playbackSource, context: context),
                      self.currentPlaybackTrack()?.url == current.url,
                      self.playbackQueue.map(\.url) == queue, self.mixPlaybackOrder == order,
                      self.isShuffleEnabled == shuffle, self.mixPosition(in: order) == position,
                      self.library.tracks.count == libraryCount, self.sleepFadeTimer == nil,
                      !self.isRepeatEnabled, !self.isUpdatingMixQueue, !self.aidj.isTransitioning,
                      !self.isCarouselAnimating, !self.isCoverDragging,
                      self.listeningTelemetry.sessions?.last?.timestamp == historyEnd,
                      self.listeningTelemetry.favoriteChanges?.last?.timestamp == favoriteVersion else {
                    self.lastMixExtensionAttempt = nil
                    return
                }
                let byID = Dictionary(self.library.tracks.map { ($0.url.lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
                self.publishPulseRanking(context, selected: ids)
                self.isUpdatingMixQueue = true
                self.appendMixTracks(ids.compactMap { byID[$0] }, order: order, position: position)
                self.isUpdatingMixQueue = false
            }
        }
    }

    private func appendMixTracks(_ added: [Track], order: [Int], position: Int) {
        guard !added.isEmpty else { return }
        let oldCount = playbackQueue.count
        playbackQueue.append(contentsOf: added)
        if isShuffleEnabled {
            shuffledIndices = order + Array(oldCount..<playbackQueue.count).shuffled()
            shuffledPosition = position
        }
        trimMixHistoryIfNeeded()
        publishMixQueueChange()
        prepareUpcomingTrack()
        updateCarouselArtworks()
    }

    /// Used after explicit negative feedback or a shake in a track-vibe session.
    /// Preserve a useful Previous history while regenerating only upcoming songs.
    func replaceMixUpcoming() {
        guard isContinuousMix, let current = currentPlaybackTrack(), !isUpdatingMixQueue else { return }
        let id = current.url.lastPathComponent
        let source = playbackSource
        let request = UUID()
        pulseContinuationRequest = request
        let work = continuousRankingWork(current: id, reserved: [id])
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (context, ids) = work()
            DispatchQueue.main.async {
                guard let self, self.pulseContinuationRequest == request else { return }
                self.pulseContinuationRequest = nil
                guard self.stillMatchesMix(source, context: context),
                      self.currentPlaybackTrack()?.url == current.url else { return }
                let byID = Dictionary(self.library.tracks.map { ($0.url.lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
                let additions = ids.compactMap { byID[$0] }.filter { $0.url != current.url }
                self.publishPulseRanking(context, selected: additions.map { $0.url.lastPathComponent })
                self.installMixUpcoming(additions, current: current)
            }
        }
    }

    private func installMixUpcoming(_ added: [Track], current: Track) {
        guard !added.isEmpty else { return }
        pulseContinuationRequest = nil
        isUpdatingMixQueue = true
        defer { isUpdatingMixQueue = false }
        if aidj.isTransitioning { aidj.cancel(keeping: audioPlayer) }
        audioPlayer?.delegate = self
        if playbackQueue.isEmpty { playbackQueue = [current]; currentTrackIndex = 0 }
        lastMixExtensionAttempt = nil
        let order = mixPlaybackOrder
        let position = mixPosition(in: order)
        var history = position.map { p in order.prefix(p + 1).map { playbackQueue[$0] } } ?? [current]
        history = Array(history.suffix(21))
        if history.last?.url != current.url { history.append(current) }
        playbackQueue = history + added
        currentTrackIndex = history.count - 1
        if isShuffleEnabled {
            shuffledIndices = Array(history.indices) + Array(history.count..<playbackQueue.count).shuffled()
            shuffledPosition = history.count - 1
        }
        playbackPreparationGeneration += 1
        preparedPlayer = nil
        preparedPlayerURL = nil
        publishMixQueueChange()
        // Suppress recursive extension while preparing the newly chosen next song.
        prepareUpcomingTrack()
        updateCarouselArtworks(animated: true)
    }

    func continuousNextIndex(offset: Int = 1) -> Int? {
        guard isContinuousMix else { return nil }
        let order = mixPlaybackOrder
        guard let position = mixPosition(in: order), order.indices.contains(position + offset) else { return nil }
        return order[position + offset]
    }

    func stopAtMixEnd() {
        audioPlayer?.pause()
        updateTimer?.invalidate()
        playPauseButton?.setImage(PlaybackIcon.play.image(size: 24), for: .normal)
        stopArtworkAnimation()
        updateNowPlayingInfo()
        updateMiniPlayerUI()
        savePlaybackState()
    }

    private func trimMixHistoryIfNeeded() {
        // Keep memory and saved settings bounded during very long sessions.
        guard playbackQueue.count > 96, queueSheetTable?.window == nil else { return }
        let order = mixPlaybackOrder
        guard let position = mixPosition(in: order), position > 20 else { return }
        let retained = Array(order.dropFirst(position - 20))
        playbackQueue = retained.map { playbackQueue[$0] }
        currentTrackIndex = 20
        if isShuffleEnabled {
            shuffledIndices = Array(playbackQueue.indices)
            shuffledPosition = 20
        }
    }

    private func publishMixQueueChange() {
        queueSheetTable?.reloadData()
        queueSheetCountLabel?.text = "\(playbackQueue.count) songs in queue"
        savePlaybackState()
    }
}
