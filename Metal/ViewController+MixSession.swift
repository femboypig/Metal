import Player
import Library
#if canImport(Core)
import Core
#endif
import UIKit

extension ViewController {
    var isContinuousMix: Bool { playback.source == .trackVibe || playback.source == .pulseVibe }

    var pulseRecentListeningIDs: [String] {
        let since = Date().timeIntervalSince1970 - 6 * 3600
        let history = (listeningTelemetry.sessions ?? []).suffix(180)
            .filter { $0.timestamp >= since && $0.reason != .failure }.map(\.filename)
        return history + mixSessionRecentIDs
    }

    /// Starts from the song already playing, including its current position and pause state.
    func continueTrackVibe(from track: Track) {
        guard playback.audio?.url == track.url else { return }
        if playback.transition.isTransitioning { playback.transition.cancel(keeping: playback.audio) }
        playback.observe()
        recordManualSelection(for: track)
        telemetrySessionWasManual = true
        playback.source = .trackVibe
        vibeSeedFilename = track.url.lastPathComponent
        mixSessionRecentIDs = [track.url.lastPathComponent]
        lastMixExtensionAttempt = nil
        mixSessionID = UUID().uuidString
        playback.items = [track]
        playback.index = 0
        playback.repeats = false
        playback.context = "VIBE · \(track.title)"
        replaceMixUpcoming()
        playerHeaderLabel?.text = playback.context
        updatePlayerOptionsMenu()
        updateNowPlayingInfo()
        updateMiniPlayerUI()
        savePlaybackState()
        UISelectionFeedbackGenerator().selectionChanged()
        UIAccessibility.post(notification: .announcement, argument: "Playing more like \(track.title).")
    }

    func shakeTrackVibeIfVisible() {
        guard isPlayerPageVisible, playback.source == .trackVibe, library.tracks.count > 1,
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
        if playback.shuffle, playback.shuffleOrder.count == queue.count,
           Set(playback.shuffleOrder).count == queue.count,
           playback.shuffleOrder.allSatisfy({ queue.indices.contains($0) }) {
            return playback.shuffleOrder
        }
        return Array(queue.indices)
    }

    func playbackQueueSnapshot() -> PlaybackQueueSnapshot {
        let order = mixPlaybackOrder
        let queue = currentQueue
        return PlaybackQueueSnapshot(trackIDs: order.map { queue[$0].url.lastPathComponent },
            source: playback.source.rawValue, context: playback.context,
            seedTrackID: playback.source == .trackVibe ? vibeSeedFilename : nil,
            currentIndex: mixPosition(in: order))
    }

    private func mixPosition(in order: [Int]) -> Int? {
        guard let index = playback.index else { return nil }
        return order.firstIndex(of: index)
    }

    private func nextMixTracks(reserving reserved: Set<String>) -> [Track] {
        let candidates = vibeCandidates()
        let previousID = currentPlaybackTrack()?.url.lastPathComponent
        let seedID = playback.source == .trackVibe ? vibeSeedFilename : previousID
        if playback.source == .pulseVibe {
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
        guard isContinuousMix, !playback.items.isEmpty, !playback.repeats, playback.sleepFadeTimer == nil,
              !playback.transition.isTransitioning, !isUpdatingMixQueue else { return }
        let order = mixPlaybackOrder
        guard let position = mixPosition(in: order), let current = currentPlaybackTrack() else { return }
        let remaining = order.dropFirst(position + 1)
        guard remaining.count <= minimumUpcoming else { return }
        let reserved = Set(remaining.map { playback.items[$0].url.lastPathComponent } + [current.url.lastPathComponent])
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
        let anchored = playback.source == .trackVibe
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
        guard playback.source == source else { return false }
        if source == .trackVibe { return vibeSeedFilename == context.referenceTrackID }
        return pulseVibe == context.vibe && pulseCustomization == context.customization
    }

    private func enqueuePulseContinuation(current: Track, reserved: Set<String>, order: [Int], position: Int) {
        let request = UUID()
        pulseContinuationRequest = request
        let queue = playback.items.map(\.url)
        let source = current.url.lastPathComponent
        let historyEnd = listeningTelemetry.sessions?.last?.timestamp
        let favoriteVersion = listeningTelemetry.favoriteChanges?.last?.timestamp
        let libraryCount = library.tracks.count
        let shuffle = playback.shuffle
        let playbackSource = self.playback.source
        let work = continuousRankingWork(current: source, reserved: reserved)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (context, ids) = work()
            DispatchQueue.main.async {
                guard let self, self.pulseContinuationRequest == request else { return }
                self.pulseContinuationRequest = nil
                guard self.stillMatchesMix(playbackSource, context: context),
                      self.currentPlaybackTrack()?.url == current.url,
                      self.playback.items.map(\.url) == queue, self.mixPlaybackOrder == order,
                      self.playback.shuffle == shuffle, self.mixPosition(in: order) == position,
                      self.library.tracks.count == libraryCount, self.playback.sleepFadeTimer == nil,
                      !self.playback.repeats, !self.isUpdatingMixQueue, !self.playback.transition.isTransitioning,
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
        let oldCount = playback.items.count
        playback.items.append(contentsOf: added)
        if playback.shuffle {
            playback.shuffleOrder = order + Array(oldCount..<playback.items.count).shuffled()
            playback.shufflePosition = position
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
        let source = playback.source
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
        if playback.transition.isTransitioning { playback.transition.cancel(keeping: playback.audio) }
        playback.observe()
        if playback.items.isEmpty { playback.items = [current]; playback.index = 0 }
        lastMixExtensionAttempt = nil
        let order = mixPlaybackOrder
        let position = mixPosition(in: order)
        var history = position.map { p in order.prefix(p + 1).map { playback.items[$0] } } ?? [current]
        history = Array(history.suffix(21))
        if history.last?.url != current.url { history.append(current) }
        playback.items = history + added
        playback.index = history.count - 1
        if playback.shuffle {
            playback.shuffleOrder = Array(history.indices) + Array(history.count..<playback.items.count).shuffled()
            playback.shufflePosition = history.count - 1
        }
        playback.discardPreparation()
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
        playback.audio?.pause()
        playback.progressTimer?.invalidate()
        playPauseButton?.setImage(PlaybackIcon.play.image(size: 24), for: .normal)
        stopArtworkAnimation()
        updateNowPlayingInfo()
        updateMiniPlayerUI()
        savePlaybackState()
    }

    private func trimMixHistoryIfNeeded() {
        // Keep memory and saved settings bounded during very long sessions.
        guard playback.items.count > 96, queueSheetTable?.window == nil else { return }
        let order = mixPlaybackOrder
        guard let position = mixPosition(in: order), position > 20 else { return }
        let retained = Array(order.dropFirst(position - 20))
        playback.items = retained.map { playback.items[$0] }
        playback.index = 20
        if playback.shuffle {
            playback.shuffleOrder = Array(playback.items.indices)
            playback.shufflePosition = 20
        }
    }

    private func publishMixQueueChange() {
        queueSheetTable?.reloadData()
        queueSheetCountLabel?.text = "\(playback.items.count) songs in queue"
        savePlaybackState()
    }
}
