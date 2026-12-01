//
//  ViewController+VibeCandidates.swift
//  Metal
//

import UIKit

extension ViewController {
    var audioVibeCacheURL: URL {
        metalRootDirectoryURL.appendingPathComponent("daily-mix-vibes.json")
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
        let urls = tracks.map(\.url)
        audioVibeAnalyzer.analyze(urls: urls, cached: audioVibeCache) { [weak self] result in
            guard let self else { return }
            let changed = result != self.audioVibeCache
            self.audioVibeCache = result
            self.saveAudioVibeCache()
            guard changed else { return }
            self.scheduleWidgetRecommendationsPublish()
        }
    }

    private func saveAudioVibeCache() {
        let document = AudioVibeCacheDocument(tracks: audioVibeCache)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(document) else { return }
        try? data.write(to: audioVibeCacheURL, options: .atomic)
    }

    func vibeCandidates(now: Date = Date()) -> [DailyMixCandidate] {
        let timestamp = now.timeIntervalSince1970
        let calendar = Calendar.autoupdatingCurrent
        let hour = calendar.component(.hour, from: now)
        let weekday = calendar.component(.weekday, from: now)
        let events = Dictionary(grouping: listeningTelemetry.sessions ?? [], by: \.filename)
        let recentSession = (listeningTelemetry.sessions ?? []).suffix(24).filter {
            timestamp - $0.timestamp < 30 * 60 && $0.reward != 0
        }
        return tracks.map { track -> DailyMixCandidate in
            let filename = track.url.lastPathComponent
            let telemetry = listeningTelemetry.tracks[filename] ?? TrackListeningTelemetry()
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
                        * fallbackTaste(for: track, telemetry: telemetry) * 0.4
                }
            }
            let vibe = audioVibeCache[filename]?.profile
                ?? DailyMixEngine.fallbackVibe(
                    id: filename,
                    artist: track.artist,
                    duration: track.duration
                )
            var sessionEvidence = 0.0
            var sessionWeight = 1.5
            for event in recentSession {
                let similarity: Double
                if event.filename == filename {
                    similarity = 1
                } else if let other = audioVibeCache[event.filename]?.profile,
                          audioVibeCache[filename] != nil {
                    similarity = max(0, 1 - DailyMixEngine.vibeDistance(vibe, other, duration: track.duration) / 0.3) * 0.65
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
                taste: min(1, max(0, fallbackTaste(for: track, telemetry: telemetry) + learned * 0.4)),
                isUnheard: !LibraryCollectionEngine.hasMeaningfulListen(telemetry, duration: track.duration),
                lastPlayedAt: telemetry.lastPlayedAt,
                vibe: vibe,
                contextAffinity: 1 - exp(-affinity / 2),
                hasAnalyzedVibe: audioVibeCache[filename] != nil,
                recentRejection: min(1, rejection),
                fatiguePenalty: fatigue,
                sessionAffinity: sessionEvidence / sessionWeight,
                isFavorite: favoriteTracks.contains(filename),
                equivalentPlays: telemetry.totalListeningSeconds / max(30, track.duration),
                isRediscovery: LibraryCollectionEngine.isRediscovery(telemetry, duration: track.duration,
                    isFavorite: favoriteTracks.contains(filename), now: timestamp),
                availableSince: trackImportedAt[filename]
            )
        }

    }

    private func fallbackTaste(
        for track: Track,
        telemetry: TrackListeningTelemetry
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
        let filename = track.url.lastPathComponent

        var taste = telemetry.playStarts == 0 ? 0.12 : 0.20
        taste += favoriteTracks.contains(filename) ? 0.34 : 0
        taste += playlists.values.contains(where: { $0.contains(filename) }) ? 0.10 : 0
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
