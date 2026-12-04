import Foundation

package struct TrackListeningTelemetry: Codable {
    package var playStarts = 0
    package var manualSelections = 0
    package var completedPlays = 0
    package var skips = 0
    package var earlySkips = 0
    package var resumeCount = 0
    package var totalListeningSeconds: TimeInterval = 0
    package var totalDurationAtStarts: TimeInterval = 0
    package var longestListeningSession: TimeInterval = 0
    package var firstPlayedAt: TimeInterval?
    package var lastPlayedAt: TimeInterval?
    package var lastCompletedAt: TimeInterval?
    package var recentPlayTimestamps: [TimeInterval] = []
    package var consecutiveEarlySkips: Int = 0
    package var lastEarlySkipAt: TimeInterval?

    package enum CodingKeys: String, CodingKey {
        case playStarts
        case manualSelections
        case completedPlays
        case skips
        case earlySkips
        case resumeCount
        case totalListeningSeconds
        case totalDurationAtStarts
        case longestListeningSession
        case firstPlayedAt
        case lastPlayedAt
        case lastCompletedAt
        case recentPlayTimestamps
        case consecutiveEarlySkips
        case lastEarlySkipAt
    }

    package init(
        playStarts: Int = 0,
        manualSelections: Int = 0,
        completedPlays: Int = 0,
        skips: Int = 0,
        earlySkips: Int = 0,
        resumeCount: Int = 0,
        totalListeningSeconds: TimeInterval = 0,
        totalDurationAtStarts: TimeInterval = 0,
        longestListeningSession: TimeInterval = 0,
        firstPlayedAt: TimeInterval? = nil,
        lastPlayedAt: TimeInterval? = nil,
        lastCompletedAt: TimeInterval? = nil,
        recentPlayTimestamps: [TimeInterval] = [],
        consecutiveEarlySkips: Int = 0,
        lastEarlySkipAt: TimeInterval? = nil
    ) {
        self.playStarts = playStarts
        self.manualSelections = manualSelections
        self.completedPlays = completedPlays
        self.skips = skips
        self.earlySkips = earlySkips
        self.resumeCount = resumeCount
        self.totalListeningSeconds = totalListeningSeconds
        self.totalDurationAtStarts = totalDurationAtStarts
        self.longestListeningSession = longestListeningSession
        self.firstPlayedAt = firstPlayedAt
        self.lastPlayedAt = lastPlayedAt
        self.lastCompletedAt = lastCompletedAt
        self.recentPlayTimestamps = recentPlayTimestamps
        self.consecutiveEarlySkips = consecutiveEarlySkips
        self.lastEarlySkipAt = lastEarlySkipAt
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        playStarts = try container.decodeIfPresent(Int.self, forKey: .playStarts) ?? 0
        manualSelections = try container.decodeIfPresent(Int.self, forKey: .manualSelections) ?? 0
        completedPlays = try container.decodeIfPresent(Int.self, forKey: .completedPlays) ?? 0
        skips = try container.decodeIfPresent(Int.self, forKey: .skips) ?? 0
        earlySkips = try container.decodeIfPresent(Int.self, forKey: .earlySkips) ?? 0
        resumeCount = try container.decodeIfPresent(Int.self, forKey: .resumeCount) ?? 0
        totalListeningSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .totalListeningSeconds) ?? 0
        totalDurationAtStarts = try container.decodeIfPresent(TimeInterval.self, forKey: .totalDurationAtStarts) ?? 0
        longestListeningSession = try container.decodeIfPresent(TimeInterval.self, forKey: .longestListeningSession) ?? 0
        firstPlayedAt = try container.decodeIfPresent(TimeInterval.self, forKey: .firstPlayedAt)
        lastPlayedAt = try container.decodeIfPresent(TimeInterval.self, forKey: .lastPlayedAt)
        lastCompletedAt = try container.decodeIfPresent(TimeInterval.self, forKey: .lastCompletedAt)
        recentPlayTimestamps = try container.decodeIfPresent([TimeInterval].self, forKey: .recentPlayTimestamps) ?? []
        consecutiveEarlySkips = try container.decodeIfPresent(Int.self, forKey: .consecutiveEarlySkips) ?? 0
        lastEarlySkipAt = try container.decodeIfPresent(TimeInterval.self, forKey: .lastEarlySkipAt)
    }
}

package struct ListeningFavoriteChange: Codable {
    package init(
        filename: String, timestamp: TimeInterval, added: Bool
    ) {
        self.filename = filename
        self.timestamp = timestamp
        self.added = added
    }

    package let filename: String
    package let timestamp: TimeInterval
    package let added: Bool
}

package struct ListeningTelemetryDocument: Codable {
    package init() {}
    package var version = 2
    package var tracks: [String: TrackListeningTelemetry] = [:]
    package var sessions: [ListeningSessionEvent]?
    package var dailyMixQuality: ListeningQuality?
    package var favoriteChanges: [ListeningFavoriteChange]?
}

package struct ListeningRange: Codable {
    package init(
        start: Double, end: Double
    ) {
        self.start = start
        self.end = end
    }

    package let start: Double
    package let end: Double
}

package struct ListeningCoverage {
    package init() {}
    package private(set) var ranges: [ListeningRange] = []

    package mutating func record(from: Double, to: Double) {
        guard from.isFinite, to.isFinite, from >= 0, to > from else { return }
        if let last = ranges.last, from >= last.start && from <= last.end + 0.05 {
            ranges[ranges.count - 1] = ListeningRange(start: last.start, end: max(last.end, to))
        } else if ranges.count < 256 {
            ranges.append(ListeningRange(start: from, end: to))
        }
    }

    package var uniqueSeconds: Double {
        var total = 0.0
        var end = 0.0
        for range in ranges.sorted(by: { $0.start < $1.start }) {
            total += max(0, range.end - max(end, range.start))
            end = max(end, range.end)
        }
        return total
    }
}

package struct ListeningSeek: Codable {
    package init(
        from: Double, to: Double
    ) {
        self.from = from
        self.to = to
    }

    package let from: Double
    package let to: Double
}

package struct ListeningSessionEvent: Codable {
    package init(
        filename: String, timestamp: TimeInterval, hour: Int,
        weekday: Int, listenedSeconds: TimeInterval, progress: Double,
        skipped: Bool, source: ListeningSource? = nil, reason: ListeningEndReason? = nil,
        duration: TimeInterval? = nil, startedAt: TimeInterval? = nil, mixID: String? = nil,
        manuallySelected: Bool? = nil, favorited: Bool? = nil, uniqueListenedSeconds: Double? = nil,
        seeks: [ListeningSeek]? = nil, replayedRanges: [ListeningRange]? = nil, vibe: String? = nil
    ) {
        self.filename = filename
        self.timestamp = timestamp
        self.hour = hour
        self.weekday = weekday
        self.listenedSeconds = listenedSeconds
        self.progress = progress
        self.skipped = skipped
        self.source = source
        self.reason = reason
        self.duration = duration
        self.startedAt = startedAt
        self.mixID = mixID
        self.manuallySelected = manuallySelected
        self.favorited = favorited
        self.uniqueListenedSeconds = uniqueListenedSeconds
        self.seeks = seeks
        self.replayedRanges = replayedRanges
        self.vibe = vibe
    }

    package let filename: String
    package let timestamp: TimeInterval
    package let hour: Int
    package let weekday: Int
    package let listenedSeconds: TimeInterval
    package let progress: Double
    package let skipped: Bool
    package var source: ListeningSource?
    package var reason: ListeningEndReason?
    package var duration: TimeInterval?
    package var startedAt: TimeInterval?
    package var mixID: String?
    package var manuallySelected: Bool?
    package var favorited: Bool?
    package var uniqueListenedSeconds: Double?
    package var seeks: [ListeningSeek]?
    package var replayedRanges: [ListeningRange]?
    package var vibe: String?

    // Media position alone is misleading after seeking or resuming.
    package var engagement: Double {
        guard let duration, duration > 0 else { return min(1, max(0, progress)) }
        return min(1, max(0, (uniqueListenedSeconds ?? listenedSeconds) / duration))
    }
    package var isRejection: Bool {
        if reason == .dislike { return true }
        return (reason == .next || (reason == nil && skipped)) && engagement < 0.35
    }
    package var reward: Double {
        if reason == .dislike { return -1 }
        if isRejection { return -0.7 * (1 - engagement) }
        if reason == .sleepTimer || reason == .failure || reason == .interruption { return 0 }
        return engagement >= 0.65 ? engagement : 0
    }
}

package enum ListeningSource: String, Codable {
    case library, dailyMix, favorites, playlist, widget, trackVibe, pulseVibe

    package var restoredPlaybackSource: Self { self == .dailyMix ? .pulseVibe : self }
}

package enum ListeningEndReason: String, Codable {
    case completed, next, previous, selection, dislike, sleepTimer, failure, interruption
}

package struct ListeningQuality: Codable {
    package let impressions: Int
    package let earlySkipRate: Double
    package let completionRate: Double
    package let favoriteRate: Double

    package static func dailyMix(in events: [ListeningSessionEvent]) -> ListeningQuality {
        let mix = events.filter { $0.source == .dailyMix && $0.reason != .failure && $0.reason != .sleepTimer }
        let count = Double(max(1, mix.count))
        return ListeningQuality(impressions: mix.count,
            earlySkipRate: Double(mix.filter(\.isRejection).count) / count,
            completionRate: Double(mix.filter { $0.engagement >= 0.85 }.count) / count,
            favoriteRate: Double(mix.filter { $0.favorited == true }.count) / count)
    }
}

// A prior prevents one accidental action from defining a permanent preference.
// Evidence decays so a user's recent listening can outweigh old habits.
package enum ListeningTaste {
    package static func learnedAdjustment(events: [ListeningSessionEvent], now: TimeInterval) -> Double {
        var evidence = 0.0
        var weight = 4.0
        for event in events {
            let decay = exp(-max(0, now - event.timestamp) / (30 * 86_400))
            guard event.reward != 0 else { continue }
            let intent = event.manuallySelected == true && event.reward > 0 ? 1.4 : 1.0
            evidence += event.reward * decay * intent
            weight += decay * intent
        }
        return evidence / weight
    }
}
