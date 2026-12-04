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
            let compatible = candidates.filter { candidate in
                options.language.map { vibeLanguage(for: candidate.id) == $0 } ?? true
            }
            let eligible = Ranking.select(compatible, mode: match.mode, now: Date().timeIntervalSince1970, reserving: reserved)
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
                allowUnfamiliarCandidates: match.mode == .discover || match.mode == .rediscover || options.language != nil)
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

    func refreshCustomizedQueue() {
        guard playback.audio != nil, playback.source == .pulseVibe, !match.startCustomizedVibe,
              customizeQueueTask == nil else { return }
        let source = playback.source
        let mode = match.mode
        let settings = match.settings
        customizeQueueTask = Task { [weak self] in
            var needsRefresh = false
            defer {
                if !Task.isCancelled {
                    self?.customizeQueueTask = nil
                    if needsRefresh { self?.refreshCustomizedQueue() }
                }
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
            while !Task.isCancelled {
                guard let self, self.playback.source == source,
                      self.match.mode == mode, self.match.settings == settings,
                      let current = self.currentPlaybackTrack() else { return }
                guard self.canUpdateCustomizedQueue else {
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    continue
                }

                let id = current.url.lastPathComponent
                let evidence = self.customizationEvidenceRevision
                let work = self.intelligenceRankingWork(from: self.vibeCandidates(), previousTrackID: id,
                    recentTrackIDs: self.pulseRecentListeningIDs, reservedTrackIDs: [id],
                    previousUpcoming: [], seed: UInt64.random(in: .min ... .max))
                let (context, ids) = await Task.detached(priority: .userInitiated) {
                    let context = work()
                    return (context, context.rank(.expanded).map(\.trackID))
                }.value
                guard !Task.isCancelled, self.playback.source == source,
                      self.match.mode == mode, self.match.settings == settings else { return }
                guard self.canUpdateCustomizedQueue, self.currentPlaybackTrack()?.url == current.url else { continue }
                let tracks = self.resolveUpcoming(ids, excluding: current)
                let newerEvidence = self.customizationEvidenceRevision != evidence
                if tracks.isEmpty && newerEvidence { continue }
                self.publishPulseRanking(context, selected: tracks.map { $0.url.lastPathComponent })
                self.installMixUpcoming(tracks, current: current, customizing: true)
                needsRefresh = newerEvidence
                return
            }
        }
    }

    private var canUpdateCustomizedQueue: Bool {
        !isCarouselAnimating && !isCoverDragging && !playback.transition.isTransitioning
            && !playback.isLoading && !isUpdatingMixQueue && !playback.sleep.isFading
    }

    /// Rebuild the tail of a track-based session after negative feedback or a shake.
    func replaceMixUpcoming() {
        guard isContinuousMix, let current = currentPlaybackTrack(), !isUpdatingMixQueue else { return }
        let source = playback.source
        let request = UUID()
        match.continuation = request
        let work = continuousRankingWork(current: current.url.lastPathComponent, reserved: [current.url.lastPathComponent])
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (context, ids) = work()
            DispatchQueue.main.async {
                guard let self, self.match.continuation == request else { return }
                self.match.continuation = nil
                guard self.stillMatchesMix(source, context: context),
                      self.currentPlaybackTrack()?.url == current.url else { return }
                let tracks = self.resolveUpcoming(ids, excluding: current)
                guard !tracks.isEmpty else { return }
                self.publishPulseRanking(context, selected: tracks.map { $0.url.lastPathComponent })
                self.installMixUpcoming(tracks, current: current, customizing: false)
            }
        }
    }

    func keepCurrentVibe(_ track: Track) {
        installMixUpcoming([], current: track, customizing: true)
    }

    private func resolveUpcoming(_ ids: [String], excluding current: Track) -> [Track] {
        let byID = Dictionary(library.tracks.map { ($0.url.lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
        return Session.upcoming(ids, excluding: current.url.lastPathComponent, available: Set(byID.keys)).compactMap { byID[$0] }
    }

    private func installMixUpcoming(_ added: [Track], current: Track, customizing: Bool) {
        match.continuation = nil
        isUpdatingMixQueue = true
        defer { isUpdatingMixQueue = false }
        if playback.transition.isTransitioning { playback.transition.cancel(keeping: playback.audio) }
        playback.observe()
        match.lastExtension = nil
        let order = mixPlaybackOrder
        let queue = currentQueue
        let position = mixPosition(in: order).flatMap { order[$0] < queue.count && queue[order[$0]].url == current.url ? $0 : nil }
        var previous = position.map { p in order.prefix(p + 1).map { queue[$0] } } ?? [current]
        previous = Array(previous.suffix(21))
        let nextBefore = position.flatMap { p in order.indices.contains(p + 1) ? queue[order[p + 1]].url : nil }
        if customizing, playback.source != .pulseVibe {
            playback.source = .pulseVibe
            match.sessionID = UUID().uuidString
            match.recent = [current.url.lastPathComponent]
            playback.context = pulsePlaybackContext
            playerHeaderLabel?.text = playback.context
        }
        playback.items = previous + added
        if playback.shuffle {
            let tail = Array(previous.count..<playback.items.count)
            playback.shuffleOrder = Array(previous.indices) + (customizing ? tail : tail.shuffled())
            playback.shufflePosition = previous.count - 1
        }
        playback.index = previous.count - 1
        if !customizing || nextBefore != added.first?.url { playback.discardPreparation() }
        publishMixQueueChange()
        prepareUpcomingTrack()
        updateCarouselArtworks(animated: !customizing)
        if customizing {
            updatePlayerOptionsMenu()
            updatePulsePlayButton()
        }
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
