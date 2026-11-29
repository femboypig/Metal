import UIKit
import AVFoundation

extension ViewController {
    func refreshIntelligenceIndex() {
        intelligenceIndexGeneration += 1
        let generation = intelligenceIndexGeneration
        intelligenceAnalyses.removeAll()
        var root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root.appendPathComponent("MetalIntelligence", isDirectory: true)
        let priority = Set((listeningTelemetry.sessions ?? []).suffix(80).map(\.filename)).union(favoriteTracks)
        let urls = tracks.filter { priority.contains($0.url.lastPathComponent) }.map(\.url)
            + tracks.filter { !priority.contains($0.url.lastPathComponent) }.map(\.url)
        intelligenceIndexer.update(urls: urls, root: root) { [weak self] id, analysis in
            guard let self, self.intelligenceIndexGeneration == generation, !analysis.embedding.isEmpty else { return }
            // Keep segment vectors for recent/favorite tracks first. Full analysis
            // remains on disk even for catalogs too large to hold it all in RAM.
            self.intelligenceAnalyses[id] = self.intelligenceAnalyses.count < 768 ? analysis : analysis.globalOnly
        }
        updateIntelligenceActivity()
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

    func updateIntelligenceActivity() {
        // Allow indexing in the foreground only, including under active music.
        intelligenceIndexer.setEnabled(UIApplication.shared.applicationState == .active)
    }

    func intelligentPulseTracks(from candidates: [DailyMixCandidate], previousTrackID: String?,
        recentTrackIDs: [String], reservedTrackIDs: Set<String>, previousUpcoming: [String],
        seed: UInt64) -> [String] {
        let date = Date()
        let calendar = Calendar.current
        let history = listeningTelemetry.sessions ?? []
        let profile = MetalIntelligence.fit(events: history, analyses: intelligenceAnalyses,
            favorites: favoriteTracks, previous: previousTrackID, now: date.timeIntervalSince1970,
            hour: calendar.component(.hour, from: date), weekday: calendar.component(.weekday, from: date),
            favoriteChanges: listeningTelemetry.favoriteChanges ?? [])
        let adjustments = Dictionary(candidates.map { candidate in
            let evidence = MetalIntelligence.evidence(for: intelligenceAnalyses[candidate.id], id: candidate.id, profile: profile)
            let adjustment = MetalIntelligence.rankingAdjustment(evidence, candidate: candidate, vibe: pulseVibe,
                profile: profile, now: date.timeIntervalSince1970)
            return (candidate.id, adjustment)
        }, uniquingKeysWith: { first, _ in first })
        let ids = PulseFlowEngine.nextTracks(from: candidates, vibe: pulseVibe,
            previousTrackID: previousTrackID, recentTrackIDs: recentTrackIDs, reservedTrackIDs: reservedTrackIDs,
            previousUpcoming: previousUpcoming, seed: seed, personalization: adjustments,
            embeddings: intelligenceAnalyses.mapValues(\.embedding))
        #if DEBUG
        intelligenceDebug = IntelligenceDebug(profile: profile, adjustments: adjustments, selected: ids)
        #endif
        return ids
    }

    #if DEBUG
    func similarIntelligenceFragments(trackID: String, at time: Double, limit: Int = 10)
        -> [(trackID: String, start: Double, end: Double, similarity: Float)] {
        guard let source = intelligenceAnalyses[trackID]?.segments.first(where: {
            $0.start <= time && time < $0.end
        }), limit > 0 else { return [] }
        return Array(intelligenceAnalyses.flatMap { id, analysis in
            id == trackID ? [] : analysis.segments.map { segment in
                (trackID: id, start: segment.start, end: segment.end,
                    similarity: MetalIntelligence.dot(source.embedding, segment.embedding))
            }
        }.sorted { $0.similarity > $1.similarity }.prefix(limit))
    }
    #endif

    func confirmIntelligenceReset() {
        let alert = UIAlertController(title: "Reset Music Personalization?",
            message: "This clears your listening history and saved audio analysis. Your music and Favorites stay on this device.",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Reset", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.intelligenceIndexGeneration += 1
            self.intelligenceAnalyses.removeAll()
            self.intelligenceIndexer.reset()
            self.listeningTelemetry = ListeningTelemetryDocument()
            self.telemetrySessionFilename = nil
            self.intelligenceReplayTarget = nil
            self.intelligenceSeeks.removeAll()
            self.intelligenceReplayedRanges.removeAll()
            self.pendingManualSelection = nil
            self.mixSessionRecentIDs.removeAll()
            self.lastMixExtensionAttempt = nil
            #if DEBUG
            self.intelligenceDebug = nil
            #endif
            self.saveListeningTelemetry()
            // A later library scan or explicit Vibe launch can rebuild analysis.
            if let track = self.currentPlaybackTrack(), self.audioPlayer?.isPlaying == true {
                self.startListeningTelemetry(for: track, resumed: true)
            }
        })
        present(alert, animated: true)
    }
}

#if DEBUG
/// Inspect this alongside intelligenceAnalyses in LLDB. Nothing is uploaded.
struct IntelligenceDebug {
    let profile: MetalIntelligence.Profile
    let adjustments: [String: Double]
    let selected: [String]
}
#endif
