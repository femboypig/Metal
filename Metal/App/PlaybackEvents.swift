import Match
import Player
import Library
import Core
import AVFoundation

extension ViewController {
    func loadListeningTelemetry() { history.restore() }

    func recordManualSelection(for track: Track) { history.select(track.url.lastPathComponent) }

    func startListeningTelemetry(for track: Track, resumed: Bool) {
        let id = track.url.lastPathComponent
        if isContinuousMix {
            match.recent.append(id)
            match.recent = Array(match.recent.suffix(Session.retainedHistoryCount))
        }
        let source = playback.source
        history.start(id, trackDuration: track.duration, resumed: resumed, source: source,
            duration: playback.audio?.duration ?? track.duration, position: playback.audio?.currentTime ?? 0,
            favorite: library.favorites.contains(id), sessionID: isContinuousMix ? match.sessionID : nil,
            vibe: source == .pulseVibe ? match.mode.rawValue : nil)
        ensureIntelligenceLibrarySubmitted()
        indexCatalog.worker.setPlaybackTrack(id)
        indexIntelligenceLyrics(track: track)
    }

    func updateListeningTelemetry(with player: AVAudioPlayer) {
        history.update(player.url?.lastPathComponent, position: player.currentTime, playing: player.isPlaying)
    }

    func finishListeningTelemetry(completed: Bool, skipped: Bool, progress: Double, reason: ListeningEndReason? = nil) {
        guard let id = history.currentID,
              let event = history.finish(completed: completed, progress: progress, reason: reason,
                favorite: library.favorites.contains(id)) else { return }
        for range in (event.replayedRanges ?? []).suffix(6) where range.end - range.start >= 1.5 {
            indexCatalog.worker.prioritizeReplay(id: id, range: range)
        }
        indexCatalog.worker.setPlaybackTrack(nil)
        updateDetailTargets()
        publishWidgetRecommendations()
        if activeFilter == .all, library.collection != .all { filterTracks() }
        refreshCollectionMenus()
    }
}
