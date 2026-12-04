import Library
import Core
//
//  ViewController+VibeCandidates.swift
//  Metal
//

import UIKit

extension ViewController {
    var audioVibeCacheURL: URL {
        library.metalRootDirectoryURL.appendingPathComponent("daily-mix-vibes.json")
    }

    func loadAudioVibeCache() {
        guard let data = try? Data(contentsOf: audioVibeCacheURL),
              let document = try? JSONDecoder().decode(AudioVibeCacheDocument.self, from: data) else {
            audioVibeCache = [:]
            return
        }
        audioVibeCache = document.tracks
    }

    func prepareAudioVibes() {
        let current = currentPlaybackTrack()?.url
        let urls = (current.map { [$0] } ?? []) + library.tracks.map(\.url).filter { $0 != current }
        let covered = Set(intelligenceAnalyses.compactMap { id, analysis in
            analysis.survey?.dspComplete == true ? id : nil
        })
        audioVibeAnalyzer.analyze(urls: urls, cached: audioVibeCache, coveredBySurvey: covered) { [weak self] result in
            guard let self else { return }
            let changed = result != self.audioVibeCache
            guard changed else { return }
            self.audioVibeCache = result
            self.saveAudioVibeCache()
            self.scheduleWidgetRecommendationsPublish()
        }
    }

    private func saveAudioVibeCache() {
        LocalStateFiles.save(AudioVibeCacheDocument(tracks: audioVibeCache), at: audioVibeCacheURL)
    }

    func vibeCandidates(now: Date = Date()) -> [DailyMixCandidate] {
        let timestamp = now.timeIntervalSince1970
        let calendar = Calendar.autoupdatingCurrent
        let hour = calendar.component(.hour, from: now)
        let weekday = calendar.component(.weekday, from: now)
        let events = Dictionary(grouping: listeningTelemetry.sessions ?? [], by: \.filename)
        let playlistTracks = Set(library.playlists.values.joined())
        let recentSession = (listeningTelemetry.sessions ?? []).suffix(24).filter {
            timestamp - $0.timestamp < 30 * 60 && $0.reward != 0
        }
        let recentProfiles = Dictionary(recentSession.compactMap { event in
            vibeProfile(for: event.filename).map { (event.filename, $0) }
        }, uniquingKeysWith: { first, _ in first })
        return library.tracks.map { track -> DailyMixCandidate in
            let filename = track.url.lastPathComponent
            let telemetry = listeningTelemetry.tracks[filename] ?? TrackListeningTelemetry()
            let baseTaste = fallbackTaste(telemetry: telemetry, favorite: library.favorites.contains(filename),
                                          inPlaylist: playlistTracks.contains(filename))
            var affinity = 0.0
            var rejection = 0.0
            for event in events[filename] ?? [] {
                let ageDays = max(0, timestamp - event.timestamp) / 86_400
                let recency = exp(-ageDays / 14)
                let hourDelta = abs(hour - event.hour)
                let distance = min(hourDelta, 24 - hourDelta)
                let timeFit = exp(-Double(distance * distance) / 18)
                let dayFit = (weekday == event.weekday) ? 1.0 : 0.65
                let positive = max(0, event.reward)
                affinity += positive * recency * (0.25 + 0.75 * timeFit * dayFit)
                if event.isRejection {
                    rejection += exp(-ageDays / 3) * (event.reason == .dislike ? 1 : 0.55 * (1 - event.engagement))
                }
            }
            // Existing installations can learn time-of-day preferences before
            // the richer session journal has accumulated enough observations.
            if events[filename] == nil {
                for playedAt in telemetry.recentPlayTimestamps {
                    let pastHour = calendar.component(.hour, from: Date(timeIntervalSince1970: playedAt))
                    let delta = abs(hour - pastHour)
                    let distance = min(delta, 24 - delta)
                    affinity += exp(-max(0, timestamp - playedAt) / (14 * 86_400))
                        * exp(-Double(distance * distance) / 18)
                        * baseTaste * 0.4
                }
            }
            let profile = vibeProfile(for: filename)
            let vibe = profile ?? VibeAudioSimilarity.fallback
            var sessionEvidence = 0.0
            var sessionWeight = 1.5
            for event in recentSession {
                let similarity: Double
                if event.filename == filename {
                    similarity = 1
                } else if let other = recentProfiles[event.filename], profile != nil {
                    similarity = max(0, 1 - VibeAudioSimilarity.vibeDistance(vibe, other, duration: track.duration) / 0.3) * 0.65
                } else { continue }
                let recency = exp(-max(0, timestamp - event.timestamp) / 600)
                sessionEvidence += event.reward * similarity * recency
                sessionWeight += similarity * recency
            }
            let learned = ListeningTaste.learnedAdjustment(events: events[filename] ?? [], now: timestamp)
            let fatigue = trackFatiguePenalty(for: filename, now: timestamp)
            return DailyMixCandidate(
                id: filename,
                artist: track.artist,
                duration: track.duration,
                taste: min(1, max(0, baseTaste + learned * 0.4)),
                isUnheard: !LibraryCollectionEngine.hasMeaningfulListen(telemetry, duration: track.duration),
                lastPlayedAt: telemetry.lastPlayedAt,
                vibe: vibe,
                contextAffinity: 1 - exp(-affinity / 2),
                hasAnalyzedVibe: profile != nil,
                recentRejection: min(1, rejection),
                fatiguePenalty: fatigue,
                sessionAffinity: sessionEvidence / sessionWeight,
                isFavorite: library.favorites.contains(filename),
                equivalentPlays: telemetry.totalListeningSeconds / max(30, track.duration),
                isRediscovery: LibraryCollectionEngine.isRediscovery(telemetry, duration: track.duration,
                    isFavorite: library.favorites.contains(filename), now: timestamp),
                availableSince: library.importedAt[filename], explicitMoodLabels: track.explicitMoodLabels
            )
        }

    }

    private func vibeProfile(for id: String) -> AudioVibeProfile? {
        if let quick = audioVibeCache[id]?.profile { return quick }
        guard let survey = intelligenceAnalyses[id]?.survey, survey.dspComplete == true,
              let rms = survey.descriptors.first(where: { $0.id == "rms_dbfs" })?.value,
              let crossings = survey.descriptors.first(where: { $0.id == "zero_crossing_fraction" })?.value,
              let range = survey.descriptors.first(where: { $0.id == "rms_range_p90_p10_db" })?.value,
              rms.isFinite, crossings.isFinite, range.isFinite else { return nil }
        let tempo = survey.descriptors.first { $0.id == "tempo_bpm" && $0.value.isFinite && ($0.confidence ?? 0) >= 0.2 }
        let spread = min(3, Double(range) * log(10) / (20 * 2.56))
        func unit(_ value: Double) -> Double { max(0, min(1, value)) }
        return AudioVibeProfile(bpm: tempo.map { Double($0.value) } ?? VibeAudioSimilarity.fallback.bpm,
            energy: unit((Double(rms) + 45) / 40),
            brightness: unit(Double(crossings) * 24_000 / (44_100 * 0.18)),
            dynamics: unit(sqrt(expm1(spread * spread)) / 0.8))
    }

    private func fallbackTaste(
        telemetry: TrackListeningTelemetry, favorite: Bool, inPlaylist: Bool
    ) -> Double {
        let starts = Double(max(1, telemetry.playStarts))
        let completionRate = min(1, Double(telemetry.completedPlays) / starts)
        let skipRate = min(1, Double(telemetry.skips) / starts)
        let earlySkipRate = min(1, Double(telemetry.earlySkips) / starts)
        let listenRatio = min(
            1,
            telemetry.totalListeningSeconds
                / max(60, telemetry.totalDurationAtStarts)
        )
        let manualIntent = min(1, log2(Double(telemetry.manualSelections) + 1) / 4)
        var taste = telemetry.playStarts == 0 ? 0.12 : 0.20
        taste += favorite ? 0.34 : 0
        taste += inPlaylist ? 0.10 : 0
        taste += completionRate * 0.20
        taste += listenRatio * 0.13
        taste += manualIntent * 0.11
        taste -= skipRate * 0.20
        taste -= earlySkipRate * 0.16
        return min(1, max(0, taste))
    }
}


extension ViewController {
    var listeningSourceForActiveFilter: ListeningSource {
        switch activeFilter {
        case .all: return .library
        case .favorites: return .favorites
        case .playlist: return .playlist
        }
    }
}
