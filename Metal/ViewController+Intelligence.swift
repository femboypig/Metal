import UIKit
import AVFoundation

extension ViewController {
    func refreshIntelligenceIndex() {
        intelligenceIndexGeneration += 1
        let generation = intelligenceIndexGeneration
        intelligenceAnalyses.removeAll()
        intelligenceDetails.removeAll()
        intelligenceDetailOrder.removeAll()
        var root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root.appendPathComponent("MetalIntelligence", isDirectory: true)
        let priority = Set((listeningTelemetry.sessions ?? []).suffix(80).map(\.filename)).union(favoriteTracks)
        let urls = tracks.filter { priority.contains($0.url.lastPathComponent) }.map(\.url)
            + tracks.filter { !priority.contains($0.url.lastPathComponent) }.map(\.url)
        intelligenceIndexer.update(urls: urls, root: root) { [weak self] id, analysis in
            guard let self, self.intelligenceIndexGeneration == generation else { return }
            self.intelligenceAnalyses[id] = analysis
            self.lastMixExtensionAttempt = nil
            if self.intelligenceReplayIDs.contains(id) { self.loadIntelligenceDetails(id) }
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

    func updateIntelligenceActivity(sceneActive: Bool? = nil) {
        let viewScene = viewIfLoaded?.window?.windowScene
        let active = sceneActive ?? viewScene.map { $0.activationState == .foregroundActive }
            ?? (UIApplication.shared.applicationState == .active)
        intelligenceIndexer.setEnabled(active)
    }

    func loadCurrentIntelligenceProfile(_ completion: @escaping (MetalIntelligence.Profile) -> Void) {
        let date = Date()
        let calendar = Calendar.current
        let events = listeningTelemetry.sessions ?? []
        let analyses = intelligenceAnalyses.merging(intelligenceDetails) { _, details in details }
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

    func intelligentPulseTracks(from candidates: [DailyMixCandidate], previousTrackID: String?,
        recentTrackIDs: [String], reservedTrackIDs: Set<String>, previousUpcoming: [String],
        seed: UInt64) -> [String] {
        let date = Date()
        let calendar = Calendar.current
        let history = listeningTelemetry.sessions ?? []
        let analyses = intelligenceAnalyses.merging(intelligenceDetails) { _, details in details }
        let profile = MetalIntelligence.fit(events: history, analyses: analyses,
            favorites: favoriteTracks, previous: previousTrackID, now: date.timeIntervalSince1970,
            hour: calendar.component(.hour, from: date), weekday: calendar.component(.weekday, from: date),
            favoriteChanges: listeningTelemetry.favoriteChanges ?? [])
        let context = IntelligenceRankingContext(candidates: candidates, profile: profile,
            analyses: analyses, vibe: pulseVibe, now: date.timeIntervalSince1970, previous: previousTrackID,
            recent: recentTrackIDs, reserved: reservedTrackIDs, upcoming: previousUpcoming, seed: seed, events: history)
        intelligenceRanking = context
        let selected = context.rank(.expanded).map(\.trackID)
        if !profile.fragments.isEmpty {
            for id in selected.prefix(6) where intelligenceDetails[id] == nil { loadIntelligenceDetails(id) }
        }
        return selected
    }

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
            self.refreshIntelligenceIndex()
            self.listeningTelemetry = ListeningTelemetryDocument()
            self.telemetrySessionFilename = nil
            self.intelligenceReplayTarget = nil
            self.intelligenceSeeks.removeAll()
            self.intelligenceReplayedRanges.removeAll()
            self.pendingManualSelection = nil
            self.mixSessionRecentIDs.removeAll()
            self.lastMixExtensionAttempt = nil
            self.intelligenceRanking = nil
            self.intelligenceDetails.removeAll()
            self.intelligenceDetailOrder.removeAll()
            self.saveListeningTelemetry()
            // A later library scan or explicit Vibe launch can rebuild analysis.
            if let track = self.currentPlaybackTrack(), self.audioPlayer?.isPlaying == true {
                self.startListeningTelemetry(for: track, resumed: true)
            }
        })
        present(alert, animated: true)
    }
}
