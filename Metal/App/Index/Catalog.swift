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
        guard !library.tracks.isEmpty, indexCatalog.worker.snapshot().submittedFiles == 0 else { return }
        refreshIntelligenceIndex()
    }

    func refreshIntelligenceIndex(files: [URL]? = nil, invalidated: Set<String> = []) {
        intelligenceLibraryError = nil
        let files = files ?? library.tracks.map(\.url)
        let byID = Dictionary(files.map { ($0.lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
        let retained = Set(byID.keys).subtracting(invalidated)
        let generation = indexCatalog.retain(retained)
        var seen = Set<String>()
        let engaged = (listeningTelemetry.sessions ?? []).reversed().lazy
            .filter { Taste.reward($0) != 0 }.map(\.filename).prefix(120)
        let ordered = library.favorites.sorted() + Array(engaged)
        let urls = (ordered + files.map(\.lastPathComponent)).compactMap { id in
            seen.insert(id).inserted ? byID[id] : nil
        }
        indexCatalog.worker.update(urls: urls, root: Background.indexDirectory) { [weak self] id, analysis in
            guard let self, self.indexCatalog.generation == generation else { return }
            let previous = self.indexCatalog.summaries[id]
            self.indexCatalog.remember(analysis, for: id)
            let settings = self.match.settings
            let wordlessChanged = settings.language == .wordless &&
                previous?.suggestsWordlessAudio != analysis.suggestsWordlessAudio && analysis.suggestsWordlessAudio
            let moodChanged = settings.mood.map { mood in
                let before = previous?.tags?.first { $0.id == mood.descriptorID }?.value
                let after = analysis.tags?.first { $0.id == mood.descriptorID }?.value
                return after != nil && before != after
            } ?? false
            if (wordlessChanged || moodChanged), self.playback.source == .pulseVibe || self.match.startCustomizedVibe {
                self.applyNewVibeEvidence()
            }
            self.match.lastExtension = nil
            self.scheduleWidgetRecommendationsPublish(delay: 3)
            let playbackCueChanged = self.pulseDetailIDs.contains(id) &&
                (previous?.checkpointStage != analysis.checkpointStage ||
                 previous?.survey?.vocal?.cursor != analysis.survey?.vocal?.cursor)
            if playbackCueChanged || self.intelligenceReplayIDs.contains(id) { self.loadIntelligenceDetails(id) }
        }
        refreshVibeLanguages(urls, retaining: retained)
        updateDetailTargets(library: Set(byID.keys))
        let replayIDs = intelligenceReplayIDs
        for event in (listeningTelemetry.sessions ?? []).suffix(150) where replayIDs.contains(event.filename) {
            for range in (event.replayedRanges ?? []).suffix(3) {
                indexCatalog.worker.prioritizeReplay(id: event.filename, range: range)
            }
        }
        intelligenceLyricRestore?.cancel()
        intelligenceLyricProfiles = intelligenceLyricProfiles.filter { retained.contains($0.key) }
        intelligenceLyricRestore = Task { [weak self] in
            let restored = await LyricSemanticsIndex.shared.cached(urls)
            guard !Task.isCancelled, let self, self.indexCatalog.generation == generation else { return }
            self.intelligenceLyricProfiles = restored.merging(self.intelligenceLyricProfiles) { _, current in current }
        }
        updateIntelligenceActivity()
    }

    func updateDetailTargets(library: Set<String>? = nil) {
        let targets = DetailTargets.select(
            library: library ?? Set(self.library.tracks.map { $0.url.lastPathComponent }), favorites: self.library.favorites,
            events: listeningTelemetry.sessions ?? [])
        let defaults = UserDefaults.standard
        let previous = defaults.data(forKey: DetailTargets.storageKey)
            .flatMap { try? JSONDecoder().decode(DetailTargets.self, from: $0) }
        if targets != previous, let data = try? JSONEncoder().encode(targets) {
            defaults.set(data, forKey: DetailTargets.storageKey)
        }
        indexCatalog.worker.setDetailTargets(enriched: targets.enriched, full: targets.full)
    }

    func indexIntelligenceLyrics(track: Track, document: LyricsDocument? = nil) {
        let id = track.url.lastPathComponent
        if let document {
            Task(priority: .utility) { [weak self] in
                let evidence = await LanguageIndex.shared.record(document, at: track.url)
                guard let self, self.library.tracks.contains(where: { $0.url == track.url }) else { return }
                let changed = self.pulseLyricEvidence[id]?.language != evidence.language
                self.pulseLyricEvidence[id] = evidence
                if self.match.settings.language != nil {
                    self.match.lastExtension = nil
                    if changed {
                        self.applyNewVibeEvidence()
                    }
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
                self.match.lastExtension = nil
            } catch {
                print("Lyric analysis failed: \(error.localizedDescription)")
            }
        }
    }

    func intelligenceLearningCatalog() -> [String: Analysis] {
        var catalog = indexCatalog.analyses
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
              let player = playback.audio, history.currentID != nil else { return }
        finishListeningTelemetry(completed: false, skipped: false,
            progress: player.duration > 0 ? player.currentTime / player.duration : 0, reason: .interruption)
    }

    func updateIntelligenceActivity(sceneActive: Bool? = nil) {
        let viewScene = viewIfLoaded?.window?.windowScene
        let active = sceneActive ?? viewScene.map { $0.activationState == .foregroundActive }
            ?? (UIApplication.shared.applicationState == .active)
        if active, intelligenceLibraryError != nil { loadLocalTracks() }
        indexCatalog.worker.setEnabled(active)
        Background.shared.setForeground(active)
    }


    var intelligenceReplayIDs: Set<String> {
        Set((listeningTelemetry.sessions ?? []).reversed()
            .lazy.filter { !($0.replayedRanges ?? []).isEmpty }.prefix(12).map(\.filename))
    }

    func loadIntelligenceDetails(_ id: String) {
        let generation = indexCatalog.generation
        indexCatalog.worker.loadDetails(id: id) { [weak self] result in
            guard let self, self.indexCatalog.generation == generation, let result else { return }
            self.indexCatalog.rememberDetails(result, for: id, retaining: self.intelligenceReplayIDs)
        }
    }

    var pulsePlaybackContext: String {
        "YOUR VIBE · " + match.mode.title.uppercased()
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
        let filters = referenceTrackID == nil ? match.settings : Settings()
        let languages = filters.language == nil ? [:] : Dictionary(uniqueKeysWithValues:
            candidates.compactMap { candidate in vibeLanguage(for: candidate.id).map { (candidate.id, $0) } })
        return match.prepare(candidates: candidates, analyses: intelligenceLearningCatalog(),
            history: listeningTelemetry.sessions ?? [], favorites: library.favorites,
            favoriteChanges: listeningTelemetry.favoriteChanges ?? [], previous: previousTrackID,
            recent: recentTrackIDs, reserved: reservedTrackIDs, upcoming: previousUpcoming, seed: seed,
            mode: mode, reference: referenceTrackID, languages: languages,
            moodThresholds: Tags.manifest?.customizationThresholds ?? [:], date: date)
    }

    func publishPulseRanking(_ context: Ranking, selected: [String]) {
        if !context.profile.fragments.isEmpty {
            for id in selected.prefix(6) where indexCatalog.details[id] == nil { loadIntelligenceDetails(id) }
        }
    }
}
