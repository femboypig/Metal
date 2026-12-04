import Audio
import Design
import Match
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
        return history + match.recent
    }

    /// Starts from the song already playing, including its current position and pause state.
    func continueTrackVibe(from track: Track) {
        guard playback.audio?.url == track.url else { return }
        if playback.transition.isTransitioning { playback.transition.cancel(keeping: playback.audio) }
        playback.observe()
        recordManualSelection(for: track)
        history.markManual()
        playback.source = .trackVibe
        match.referenceID = track.url.lastPathComponent
        match.recent = [track.url.lastPathComponent]
        match.lastExtension = nil
        match.sessionID = UUID().uuidString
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
        match.sessionID = UUID().uuidString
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
            seedTrackID: playback.source == .trackVibe ? match.referenceID : nil,
            currentIndex: mixPosition(in: order))
    }

    private func mixPosition(in order: [Int]) -> Int? {
        guard let index = playback.index else { return nil }
        return order.firstIndex(of: index)
    }

    private func nextMixTracks(reserving reserved: Set<String>) -> [Track] {
        let candidates = vibeCandidates()
        let previousID = currentPlaybackTrack()?.url.lastPathComponent
        let seedID = playback.source == .trackVibe ? match.referenceID : previousID
        if playback.source == .pulseVibe {
            // A rapid series of skips can consume the pre-ranked queue before
            // its refill completes. Use the existing taste scores for a short bridge.
            let options = match.settings
            let eligible = candidates.filter { candidate in
                Ranking.belongsToMode(candidate, vibe: match.mode)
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
            if let mood = options.mood {
                let thresholds = Tags.manifest?.customizationThresholds ?? [:]
                for candidate in eligible {
                    if let boost = Ranking.moodAdjustment(mood, candidate: candidate,
                        analysis: indexCatalog.summaries[candidate.id], thresholds: thresholds) {
                        adjustments[candidate.id, default: 0] += boost
                    }
                }
            }
            let ids = Flow.nextTracks(from: eligible, vibe: match.mode, previousTrackID: previousID,
                recentTrackIDs: pulseRecentListeningIDs, reservedTrackIDs: reserved,
                previousUpcoming: match.previousUpcoming, seed: UInt64.random(in: .min ... .max), limit: 3,
                personalization: adjustments, useModeAudioTarget: options.activity == nil && adjustments.isEmpty,
                allowUnfamiliarCandidates: match.mode == .discover || options.language != nil)
            let byID = Dictionary(library.tracks.map { ($0.url.lastPathComponent, $0) }, uniquingKeysWith: { a, _ in a })
            return ids.compactMap { byID[$0] }
        }
        let ids = Session.nextTracks(from: candidates, seedTrackID: seedID,
            previousTrackID: previousID, recentTrackIDs: match.recent,
            reservedTrackIDs: reserved.union(seedID.map { [$0] } ?? []), randomSeed: UInt64.random(in: .min ... .max))
        let byID = Dictionary(library.tracks.map { ($0.url.lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }

    /// Called before preloading, advancing and crossfading. Append only: current
    /// playback and already scheduled songs stay intact.
    func ensureMixContinuation(minimumUpcoming: Int = 5) {
        guard isContinuousMix, !playback.items.isEmpty, !playback.repeats, !playback.sleep.isFading,
              !playback.transition.isTransitioning, !isUpdatingMixQueue else { return }
        let order = mixPlaybackOrder
        guard let position = mixPosition(in: order), let current = currentPlaybackTrack() else { return }
        let remaining = order.dropFirst(position + 1)
        guard remaining.count <= minimumUpcoming else { return }
        let reserved = Set(remaining.map { playback.items[$0].url.lastPathComponent } + [current.url.lastPathComponent])
        let lastEvent = listeningTelemetry.sessions?.last?.timestamp ?? 0
        let attempt = "\(current.url.lastPathComponent)|\(reserved.sorted())|\(library.tracks.count)|\(audioVibeCache.count)|\(lastEvent)|\(indexCatalog.summaries.count)|\(match.mode.rawValue)"
        guard match.lastExtension != attempt else { return }
        if !remaining.isEmpty {
            guard match.continuation == nil else { return }
            match.lastExtension = attempt
            enqueuePulseContinuation(current: current, reserved: reserved, order: order, position: position)
            return
        }
        match.lastExtension = attempt
        match.continuation = nil
        isUpdatingMixQueue = true
        defer { isUpdatingMixQueue = false }
        appendMixTracks(nextMixTracks(reserving: reserved), order: order, position: position)
    }

    private func continuousRankingWork(current: String, reserved: Set<String>) -> () -> (Ranking, [String]) {
        let anchored = playback.source == .trackVibe
        let build = intelligenceRankingWork(from: vibeCandidates(), previousTrackID: current,
            recentTrackIDs: pulseRecentListeningIDs, reservedTrackIDs: reserved,
            previousUpcoming: anchored ? [] : match.previousUpcoming, seed: UInt64.random(in: .min ... .max),
            mode: anchored ? .forYou : match.mode, referenceTrackID: anchored ? match.referenceID ?? current : nil)
        return {
            let context = build()
            return (context, context.rank(.expanded).map(\.trackID))
        }
    }

    private func stillMatchesMix(_ source: ListeningSource, context: Ranking) -> Bool {
        guard playback.source == source else { return false }
        if source == .trackVibe { return match.referenceID == context.referenceTrackID }
        return match.mode == context.vibe && match.settings == context.customization
    }

    private func enqueuePulseContinuation(current: Track, reserved: Set<String>, order: [Int], position: Int) {
        let request = UUID()
        match.continuation = request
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
                guard let self, self.match.continuation == request else { return }
                self.match.continuation = nil
                guard self.stillMatchesMix(playbackSource, context: context),
                      self.currentPlaybackTrack()?.url == current.url,
                      self.playback.items.map(\.url) == queue, self.mixPlaybackOrder == order,
                      self.playback.shuffle == shuffle, self.mixPosition(in: order) == position,
                      self.library.tracks.count == libraryCount, !self.playback.sleep.isFading,
                      !self.playback.repeats, !self.isUpdatingMixQueue, !self.playback.transition.isTransitioning,
                      !self.isCarouselAnimating, !self.isCoverDragging,
                      self.listeningTelemetry.sessions?.last?.timestamp == historyEnd,
                      self.listeningTelemetry.favoriteChanges?.last?.timestamp == favoriteVersion else {
                    self.match.lastExtension = nil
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

    func refreshCustomizedQueue(replacingRequest: Bool = false) {
        if replacingRequest {
            customizeQueueTask?.cancel()
            customizeQueueTask = nil
        }
        guard playback.source == .pulseVibe, customizeQueueTask == nil else { return }
        customizeQueueTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            while !Task.isCancelled {
                guard let self else { return }
                guard self.playback.source == .pulseVibe else {
                    self.customizeQueueTask = nil
                    return
                }
                if !self.isCarouselAnimating, !self.isCoverDragging, !self.playback.transition.isTransitioning,
                   !self.playback.isLoading, !self.isUpdatingMixQueue, !self.playback.sleep.isFading,
                   self.match.continuation == nil {
                    self.customizeQueueTask = nil
                    self.replaceMixUpcoming(preservingNext: true)
                    return
                }
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
        }
    }

    /// Used after explicit negative feedback or a shake in a track-vibe session.
    /// Preserve a useful Previous history while regenerating only upcoming songs.
    func replaceMixUpcoming(preservingNext: Bool = false) {
        guard isContinuousMix, let current = currentPlaybackTrack(), !isUpdatingMixQueue else { return }
        let id = current.url.lastPathComponent
        let source = playback.source
        let upcoming = preservingNext ? continuousNextIndex().flatMap { playback.items.indices.contains($0) ? playback.items[$0] : nil } : nil
        let locked = Set([id] + (upcoming.map { [$0.url.lastPathComponent] } ?? []))
        let request = UUID()
        match.continuation = request
        let work = continuousRankingWork(current: id, reserved: locked)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (context, ids) = work()
            DispatchQueue.main.async {
                guard let self, self.match.continuation == request else { return }
                self.match.continuation = nil
                guard self.stillMatchesMix(source, context: context),
                      self.currentPlaybackTrack()?.url == current.url else {
                    if preservingNext { self.refreshCustomizedQueue() }
                    return
                }
                if preservingNext {
                    let actualNext = self.continuousNextIndex().map { self.playback.items[$0].url }
                    guard actualNext == upcoming?.url, !self.playback.transition.isTransitioning,
                          !self.isCarouselAnimating, !self.isCoverDragging, !self.playback.isLoading,
                          !self.playback.sleep.isFading else {
                        self.refreshCustomizedQueue()
                        return
                    }
                }
                let byID = Dictionary(self.library.tracks.map { ($0.url.lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
                let ranked = ids.compactMap { byID[$0] }.filter { !locked.contains($0.url.lastPathComponent) }
                guard !ranked.isEmpty else { return }
                let additions = (upcoming.flatMap { byID[$0.url.lastPathComponent] }.map { [$0] } ?? []) + ranked
                self.publishPulseRanking(context, selected: additions.map { $0.url.lastPathComponent })
                self.installMixUpcoming(additions, current: current, keepPrepared: upcoming?.url == additions.first?.url,
                    animated: !preservingNext)
            }
        }
    }

    private func installMixUpcoming(_ added: [Track], current: Track, keepPrepared: Bool, animated: Bool) {
        guard !added.isEmpty else { return }
        match.continuation = nil
        isUpdatingMixQueue = true
        defer { isUpdatingMixQueue = false }
        if playback.transition.isTransitioning { playback.transition.cancel(keeping: playback.audio) }
        playback.observe()
        if playback.items.isEmpty { playback.items = [current]; playback.index = 0 }
        match.lastExtension = nil
        let order = mixPlaybackOrder
        let position = mixPosition(in: order)
        var history = position.map { p in order.prefix(p + 1).map { playback.items[$0] } } ?? [current]
        history = Array(history.suffix(21))
        if history.last?.url != current.url { history.append(current) }
        playback.items = history + added
        playback.index = history.count - 1
        if playback.shuffle {
            let upcoming = history.count..<playback.items.count
            let tail = keepPrepared
                ? [upcoming.lowerBound] + Array(upcoming.dropFirst()).shuffled()
                : Array(upcoming).shuffled()
            playback.shuffleOrder = Array(history.indices) + tail
            playback.shufflePosition = history.count - 1
        }
        if !keepPrepared { playback.discardPreparation() }
        publishMixQueueChange()
        // Suppress recursive extension while preparing the newly chosen next song.
        prepareUpcomingTrack()
        updateCarouselArtworks(animated: animated)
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
