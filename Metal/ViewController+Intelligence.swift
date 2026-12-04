import Lyrics
import Audio
import Match
import Index
import Player
import Library
#if canImport(Core)
import Core
#endif
import UIKit
import AVFoundation

extension ViewController {
    func ensureIntelligenceLibrarySubmitted() {
        guard !library.tracks.isEmpty, intelligenceIndexer.snapshot().submittedFiles == 0 else { return }
        refreshIntelligenceIndex()
    }

    func refreshIntelligenceIndex(files: [URL]? = nil, invalidated: Set<String> = []) {
        intelligenceLibraryError = nil
        intelligenceIndexGeneration += 1
        let generation = intelligenceIndexGeneration
        let library = files ?? self.library.tracks.map(\.url)
        let byID = Dictionary(library.map { ($0.lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
        let retained = Set(byID.keys).subtracting(invalidated)
        intelligenceAnalyses = intelligenceAnalyses.filter { retained.contains($0.key) }
        intelligenceDetails = intelligenceDetails.filter { retained.contains($0.key) }
        intelligenceDetailOrder.removeAll { !retained.contains($0) }
        var seen = Set<String>()
        let engaged = (listeningTelemetry.sessions ?? []).reversed().lazy
            .filter { Taste.reward($0) != 0 }.map(\.filename).prefix(120)
        let ordered = library.favorites.sorted() + Array(engaged)
        let urls = (ordered + library.map(\.lastPathComponent)).compactMap { id in
            seen.insert(id).inserted ? byID[id] : nil
        }
        intelligenceIndexer.update(urls: urls, root: Background.indexDirectory) { [weak self] id, analysis in
            guard let self, self.intelligenceIndexGeneration == generation else { return }
            self.intelligenceAnalyses[id] = analysis
            self.lastMixExtensionAttempt = nil
            self.scheduleWidgetRecommendationsPublish(delay: 3)
            if self.intelligenceReplayIDs.contains(id) { self.loadIntelligenceDetails(id) }
        }
        refreshVibeLanguages(urls, retaining: retained)
        updateIntelligenceDetailTargets(library: Set(byID.keys))
        let replayIDs = intelligenceReplayIDs
        for event in (listeningTelemetry.sessions ?? []).suffix(150) where replayIDs.contains(event.filename) {
            for range in (event.replayedRanges ?? []).suffix(3) {
                intelligenceIndexer.prioritizeReplay(id: event.filename, range: range)
            }
        }
        intelligenceLyricRestore?.cancel()
        intelligenceLyricProfiles = intelligenceLyricProfiles.filter { retained.contains($0.key) }
        intelligenceLyricRestore = Task { [weak self] in
            let restored = await LyricSemanticsIndex.shared.cached(urls)
            guard !Task.isCancelled, let self, self.intelligenceIndexGeneration == generation else { return }
            self.intelligenceLyricProfiles = restored.merging(self.intelligenceLyricProfiles) { _, current in current }
        }
        updateIntelligenceActivity()
    }

    func updateIntelligenceDetailTargets(library: Set<String>? = nil) {
        let targets = IntelligenceDetailTargets.select(
            library: library ?? Set(self.library.tracks.map { $0.url.lastPathComponent }), favorites: library.favorites,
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
        if let document {
            Task(priority: .utility) { [weak self] in
                let evidence = await VibeLanguageIndex.shared.record(document, at: track.url)
                guard let self, self.library.tracks.contains(where: { $0.url == track.url }) else { return }
                self.pulseLyricEvidence[id] = evidence
                if self.pulseCustomization.language != nil {
                    self.lastMixExtensionAttempt = nil
                    self.lastWidgetSelection = nil
                    self.scheduleWidgetRecommendationsPublish()
                }
            }
        }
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
                      self.library.tracks.contains(where: { $0.url == track.url }) else { return }
                self.intelligenceLyricProfiles[id] = result.compact
                self.lastMixExtensionAttempt = nil
            } catch {
                print("Lyric analysis failed: \(error.localizedDescription)")
            }
        }
    }

    func intelligenceLearningCatalog() -> [String: Analysis] {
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
              let player = playback.audio, telemetrySessionFilename != nil else { return }
        finishListeningTelemetry(completed: false, skipped: false,
            progress: player.duration > 0 ? player.currentTime / player.duration : 0, reason: .interruption)
    }

    func updateIntelligenceActivity(sceneActive: Bool? = nil) {
        let viewScene = viewIfLoaded?.window?.windowScene
        let active = sceneActive ?? viewScene.map { $0.activationState == .foregroundActive }
            ?? (UIApplication.shared.applicationState == .active)
        if active, intelligenceLibraryError != nil { loadLocalTracks() }
        intelligenceIndexer.setEnabled(active)
        Background.shared.setForeground(active)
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

    var pulsePlaybackContext: String {
        "YOUR VIBE · " + pulseVibe.title.uppercased()
    }

    func pulseRankingWork(from candidates: [Candidate], previousTrackID: String?,
        recentTrackIDs: [String], reservedTrackIDs: Set<String>, previousUpcoming: [String],
        seed: UInt64) -> () -> (Ranking, [String]) {
        let work = intelligenceRankingWork(from: candidates, previousTrackID: previousTrackID,
            recentTrackIDs: recentTrackIDs, reservedTrackIDs: reservedTrackIDs, previousUpcoming: previousUpcoming, seed: seed)
        return {
            let context = work()
            return (context, context.rank(.expanded).map(\.trackID))
        }
    }

    func intelligenceRankingWork(from candidates: [Candidate], previousTrackID: String?,
        recentTrackIDs: [String], reservedTrackIDs: Set<String>, previousUpcoming: [String],
        seed: UInt64, mode: Mode? = nil, referenceTrackID: String? = nil, date: Date = Date()) -> () -> Ranking {
        let calendar = Calendar.current
        let history = listeningTelemetry.sessions ?? []
        let analyses = intelligenceLearningCatalog()
        let favorites = library.favorites
        let changes = listeningTelemetry.favoriteChanges ?? []
        let vibe = mode ?? pulseVibe
        let options = referenceTrackID == nil ? pulseCustomization : Settings()
        let languages = options.language == nil ? [:] : Dictionary(uniqueKeysWithValues:
            candidates.compactMap { candidate in vibeLanguage(for: candidate.id).map { (candidate.id, $0) } })
        return {
            let profile = Taste.fit(events: history, analyses: analyses,
                favorites: favorites, previous: previousTrackID, now: date.timeIntervalSince1970,
                hour: calendar.component(.hour, from: date), weekday: calendar.component(.weekday, from: date),
                favoriteChanges: changes)
            return Ranking(candidates: candidates, profile: profile,
                analyses: analyses, vibe: vibe, now: date.timeIntervalSince1970, previous: previousTrackID,
                recent: recentTrackIDs, reserved: reservedTrackIDs, upcoming: previousUpcoming, seed: seed, events: history,
                favoriteChanges: changes, customization: options, languages: languages, referenceTrackID: referenceTrackID)
        }
    }

    func publishPulseRanking(_ context: Ranking, selected: [String]) {
        if !context.profile.fragments.isEmpty {
            for id in selected.prefix(6) where intelligenceDetails[id] == nil { loadIntelligenceDetails(id) }
        }
    }
}
