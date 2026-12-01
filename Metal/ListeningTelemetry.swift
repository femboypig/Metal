//
//  ListeningTelemetry.swift
//  Metal
//

import Foundation
import AVFoundation

extension ViewController {
    var telemetryFileURL: URL {
        metalRootDirectoryURL.appendingPathComponent("telemetry.json")
    }

    func loadListeningTelemetry() {
        guard let data = try? Data(contentsOf: telemetryFileURL),
              let document = try? JSONDecoder().decode(ListeningTelemetryDocument.self, from: data) else {
            listeningTelemetry = ListeningTelemetryDocument()
            saveListeningTelemetry()
            return
        }
        listeningTelemetry = document
        listeningTelemetry.version = 2
    }

    func saveListeningTelemetry() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(listeningTelemetry) else { return }
        var url = telemetryFileURL
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
        } catch {
            print("Could not save local listening history")
        }
    }

    func recordManualSelection(for track: Track) {
        let filename = track.url.lastPathComponent
        pendingManualSelection = filename
        pendingListeningEndReason = .selection
        var stats = listeningTelemetry.tracks[filename] ?? TrackListeningTelemetry()
        stats.manualSelections += 1
        listeningTelemetry.tracks[filename] = stats
        saveListeningTelemetry()
    }

    func startListeningTelemetry(for track: Track, resumed: Bool) {
        let filename = track.url.lastPathComponent
        let now = Date().timeIntervalSince1970
        var stats = listeningTelemetry.tracks[filename] ?? TrackListeningTelemetry()

        stats.playStarts += 1
        stats.totalDurationAtStarts += max(0, track.duration)
        stats.firstPlayedAt = stats.firstPlayedAt ?? now
        stats.lastPlayedAt = now
        stats.recentPlayTimestamps.append(now)
        stats.recentPlayTimestamps = Array(stats.recentPlayTimestamps
            .filter { now - $0 <= 90 * 86_400 }
            .suffix(60))
        if resumed {
            stats.resumeCount += 1
        }

        listeningTelemetry.tracks[filename] = stats
        if isContinuousMix {
            mixSessionRecentIDs.append(filename)
            mixSessionRecentIDs = Array(mixSessionRecentIDs.suffix(MixSessionEngine.retainedHistoryCount))
        }
        telemetrySessionSource = playbackSource
        telemetrySessionStartedAt = Date()
        telemetrySessionDuration = audioPlayer?.duration ?? track.duration
        intelligenceCoverage = ListeningCoverage()
        intelligenceSeeks.removeAll()
        intelligenceReplayedRanges.removeAll()
        intelligenceReplayTarget = nil
        intelligenceSessionVibe = playbackSource == .pulseVibe ? pulseVibe.rawValue : nil
        telemetrySessionWasManual = pendingManualSelection == filename
        telemetrySessionFavoriteAtStart = favoriteTracks.contains(filename)
        pendingManualSelection = nil
        telemetrySessionMixID = isContinuousMix ? dailyMixID : nil
        pendingListeningEndReason = .selection
        telemetryLastUptime = ProcessInfo.processInfo.systemUptime
        telemetrySessionFilename = filename
        ensureIntelligenceLibrarySubmitted()
        intelligenceIndexer.setPlaybackTrack(filename)
        telemetryLastPlaybackTime = audioPlayer?.currentTime ?? 0
        intelligenceContinuousPlaybackStart = telemetryLastPlaybackTime
        indexIntelligenceLyrics(track: track)
        telemetrySessionListeningSeconds = 0
        saveListeningTelemetry()
    }

    func updateListeningTelemetry(with player: AVAudioPlayer) {
        guard let filename = telemetrySessionFilename,
              player.url?.lastPathComponent == filename else { return }

        let currentTime = player.currentTime
        let delta = currentTime - telemetryLastPlaybackTime
        telemetryLastPlaybackTime = currentTime

        let uptime = ProcessInfo.processInfo.systemUptime
        let elapsed = max(0, uptime - telemetryLastUptime)
        telemetryLastUptime = uptime
        // Accept background timer intervals, reject seeks and suspension gaps.
        guard player.isPlaying, delta > 0, elapsed < 120,
              abs(delta - elapsed) < max(0.75, elapsed * 0.15) else { return }
        let listened = min(delta, elapsed)
        telemetrySessionListeningSeconds += listened
        intelligenceCoverage.record(from: currentTime - listened, to: currentTime)
        if let target = intelligenceReplayTarget {
            let end = min(currentTime, target.end)
            if end > target.start {
                intelligenceReplayTarget = currentTime >= target.end ? nil : target
                if let range = intelligenceReplayedRanges.last, range.start == target.start {
                    intelligenceReplayedRanges[intelligenceReplayedRanges.count - 1] = ListeningRange(start: range.start, end: max(range.end, end))
                } else if intelligenceReplayedRanges.count < 24 {
                    intelligenceReplayedRanges.append(ListeningRange(start: target.start, end: end))
                }
            }
        }
        var stats = listeningTelemetry.tracks[filename] ?? TrackListeningTelemetry()
        stats.totalListeningSeconds += listened
        stats.longestListeningSession = max(stats.longestListeningSession, telemetrySessionListeningSeconds)
        listeningTelemetry.tracks[filename] = stats
    }

    func finishListeningTelemetry(completed: Bool, skipped: Bool, progress: Double, reason: ListeningEndReason? = nil) {
        guard let filename = telemetrySessionFilename else { return }
        var stats = listeningTelemetry.tracks[filename] ?? TrackListeningTelemetry()

        let endReason = reason ?? (completed ? .completed : pendingListeningEndReason)
        let engagement = telemetrySessionDuration > 0
            ? min(1, intelligenceCoverage.uniqueSeconds / telemetrySessionDuration) : 0
        let rejected = endReason == .dislike || (endReason == .next && engagement < 0.35)
        if engagement >= 0.85, endReason != .dislike, endReason != .sleepTimer, endReason != .failure, endReason != .interruption {
            stats.completedPlays += 1
            stats.lastCompletedAt = Date().timeIntervalSince1970
            stats.consecutiveEarlySkips = 0
        } else if endReason == .next || endReason == .dislike {
            stats.skips += 1
            if rejected {
                stats.earlySkips += 1
                stats.consecutiveEarlySkips += 1
                stats.lastEarlySkipAt = Date().timeIntervalSince1970
            }
        }

        stats.longestListeningSession = max(stats.longestListeningSession, telemetrySessionListeningSeconds)
        listeningTelemetry.tracks[filename] = stats
        let date = Date()
        let started = telemetrySessionStartedAt
        var event = ListeningSessionEvent(
            filename: filename, timestamp: date.timeIntervalSince1970,
            hour: Calendar.current.component(.hour, from: started),
            weekday: Calendar.current.component(.weekday, from: started),
            listenedSeconds: telemetrySessionListeningSeconds,
            progress: min(1, max(0, progress)), skipped: endReason == .next || endReason == .dislike,
            source: telemetrySessionSource, reason: endReason, duration: telemetrySessionDuration,
            startedAt: started.timeIntervalSince1970, mixID: telemetrySessionMixID,
            manuallySelected: telemetrySessionWasManual,
            favorited: favoriteTracks.contains(filename) && !telemetrySessionFavoriteAtStart
        )
        event.uniqueListenedSeconds = intelligenceCoverage.uniqueSeconds
        event.seeks = intelligenceSeeks.isEmpty ? nil : intelligenceSeeks
        event.replayedRanges = intelligenceReplayedRanges.isEmpty ? nil : intelligenceReplayedRanges
        for range in intelligenceReplayedRanges.suffix(6) where range.end - range.start >= 1.5 {
            intelligenceIndexer.prioritizeReplay(id: filename, range: range)
        }
        event.vibe = intelligenceSessionVibe
        var sessions = listeningTelemetry.sessions ?? []
        sessions.append(event)
        listeningTelemetry.sessions = Array(sessions.filter {
            date.timeIntervalSince1970 - $0.timestamp < 90 * 86_400
        }.suffix(1000))
        listeningTelemetry.dailyMixQuality = ListeningQuality.dailyMix(in: listeningTelemetry.sessions ?? [])
        telemetrySessionFilename = nil
        intelligenceIndexer.setPlaybackTrack(nil)
        telemetryLastPlaybackTime = 0
        telemetrySessionListeningSeconds = 0
        saveListeningTelemetry()
        publishWidgetRecommendations()
        if activeFilter == .all, libraryCollection != .all { filterTracks() }
        refreshCollectionMenus()
    }

    func trackFatiguePenalty(for filename: String, now: TimeInterval = Date().timeIntervalSince1970) -> Double {
        guard let stats = listeningTelemetry.tracks[filename],
              stats.consecutiveEarlySkips >= 2,
              let lastSkip = stats.lastEarlySkipAt else { return 0 }
        let elapsedDays = max(0, now - lastSkip) / 86_400
        guard elapsedDays < 10 else { return 0 }
        return max(0, 1.0 - (elapsedDays / 10.0))
    }

    func recommendedTracks(from source: [Track]) -> [Track] {
        source
            .map { ($0, recommendationScore(for: $0)) }
            .filter { $0.1 >= 24 }
            .sorted {
                if abs($0.1 - $1.1) > 0.01 { return $0.1 > $1.1 }
                return $0.0.title.localizedCompare($1.0.title) == .orderedAscending
            }
            .prefix(50)
            .map(\.0)
    }

    func recommendationScore(for track: Track, now: TimeInterval = Date().timeIntervalSince1970) -> Double {
        let filename = track.url.lastPathComponent
        let stats = listeningTelemetry.tracks[filename] ?? TrackListeningTelemetry()
        let isFavorite = favoriteTracks.contains(filename)
        let isInPlaylist = playlists.values.contains { $0.contains(filename) }

        guard stats.playStarts > 0 || isFavorite || isInPlaylist else { return 0 }

        let starts = Double(max(1, stats.playStarts))
        let completionRate = min(1, Double(stats.completedPlays) / starts)
        let skipRate = min(1, Double(stats.skips) / starts)
        let earlySkipRate = min(1, Double(stats.earlySkips) / starts)
        let duration = max(60, track.duration)
        let equivalentListens = stats.totalListeningSeconds / duration
        let averageListenRatio = min(1, stats.totalListeningSeconds / max(duration, stats.totalDurationAtStarts))
        let longestSessionRatio = min(1, stats.longestListeningSession / duration)

        let recentWeek = stats.recentPlayTimestamps.filter { now - $0 <= 7 * 86_400 }.count
        let recentMonth = stats.recentPlayTimestamps.filter { now - $0 <= 30 * 86_400 }.count
        let activeWeeks = Set(stats.recentPlayTimestamps.map { Int($0 / (7 * 86_400)) }).count

        var score = 0.0
        score += isFavorite ? 42 : 0
        score += isInPlaylist ? 8 : 0
        score += completionRate * 28
        score += min(25, log2(Double(stats.completedPlays) + 1) * 10)
        score += min(24, equivalentListens * 2.4)
        score += longestSessionRatio * 8
        score += min(21, log2(Double(stats.manualSelections) + 1) * 7)
        score += min(8, Double(stats.resumeCount) * 2)
        score += min(18, Double(recentWeek) * 4)
        score += min(12, Double(recentMonth - recentWeek) * 1.5)
        score += min(10, Double(activeWeeks) * 2)

        if let lastPlayedAt = stats.lastPlayedAt {
            let daysSinceLastPlay = max(0, now - lastPlayedAt) / 86_400
            score += max(0, 12 - daysSinceLastPlay * 0.4)
        }

        if let lastCompletedAt = stats.lastCompletedAt {
            let daysSinceCompletion = max(0, now - lastCompletedAt) / 86_400
            score += max(0, 6 - daysSinceCompletion * 0.2)
        }

        if stats.playStarts >= 2, averageListenRatio < 0.20 {
            score -= 10
        }
        if stats.playStarts >= 3, stats.completedPlays == 0 {
            score -= 6
        }
        score -= skipRate * 30
        score -= earlySkipRate * 18

        return score
    }
}
