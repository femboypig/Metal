import Foundation

enum LocalStateFiles {
    enum Read<Value> {
        case found(Value)
        case missing
        case unreadable
    }

    private static let writer = DispatchQueue(label: "metal.local-state", qos: .utility)
    private static var protectedFiles = Set<URL>()

    static func read<Value: Decodable>(_ type: Value.Type, at url: URL) -> Read<Value> {
        writer.sync {
            do {
                let value = try JSONDecoder().decode(type, from: Data(contentsOf: url))
                protectedFiles.remove(url)
                return .found(value)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                protectedFiles.remove(url)
                return .missing
            } catch {
                protectedFiles.insert(url)
                print("Metal local state read failed for \(url.lastPathComponent): \(error)")
                return .unreadable
            }
        }
    }

    static func save<Value: Encodable>(_ value: Value, at url: URL, excludeFromBackup: Bool = false) {
        writer.async {
            guard !protectedFiles.contains(url) else { return }
            do {
                var options: Data.WritingOptions = .atomic
                #if os(iOS)
                if excludeFromBackup { options.insert(.completeFileProtectionUntilFirstUserAuthentication) }
                #endif
                try JSONEncoder().encode(value).write(to: url, options: options)
                if excludeFromBackup {
                    var target = url
                    var attributes = URLResourceValues()
                    attributes.isExcludedFromBackup = true
                    try target.setResourceValues(attributes)
                }
            } catch {
                print("Metal local state write failed for \(url.lastPathComponent): \(error)")
            }
        }
    }

    static func whenWritesFinish(_ completion: @escaping () -> Void) {
        writer.async { DispatchQueue.main.async(execute: completion) }
    }
}

struct TrackListeningTelemetry: Codable {
    var playStarts = 0
    var manualSelections = 0
    var completedPlays = 0
    var skips = 0
    var earlySkips = 0
    var resumeCount = 0
    var totalListeningSeconds: TimeInterval = 0
    var totalDurationAtStarts: TimeInterval = 0
    var longestListeningSession: TimeInterval = 0
    var firstPlayedAt: TimeInterval?
    var lastPlayedAt: TimeInterval?
    var lastCompletedAt: TimeInterval?
    var recentPlayTimestamps: [TimeInterval] = []
    var consecutiveEarlySkips: Int = 0
    var lastEarlySkipAt: TimeInterval?

    enum CodingKeys: String, CodingKey {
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

    init(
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

    init(from decoder: Decoder) throws {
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

struct ListeningFavoriteChange: Codable {
    let filename: String
    let timestamp: TimeInterval
    let added: Bool
}

struct ListeningTelemetryDocument: Codable {
    var version = 2
    var tracks: [String: TrackListeningTelemetry] = [:]
    var sessions: [ListeningSessionEvent]?
    var dailyMixQuality: ListeningQuality?
    var favoriteChanges: [ListeningFavoriteChange]?
}

struct ListeningRange: Codable {
    let start: Double
    let end: Double
}

struct ListeningCoverage {
    private(set) var ranges: [ListeningRange] = []

    mutating func record(from: Double, to: Double) {
        guard from.isFinite, to.isFinite, from >= 0, to > from else { return }
        if let last = ranges.last, from >= last.start && from <= last.end + 0.05 {
            ranges[ranges.count - 1] = ListeningRange(start: last.start, end: max(last.end, to))
        } else if ranges.count < 256 {
            ranges.append(ListeningRange(start: from, end: to))
        }
    }

    var uniqueSeconds: Double {
        var total = 0.0
        var end = 0.0
        for range in ranges.sorted(by: { $0.start < $1.start }) {
            total += max(0, range.end - max(end, range.start))
            end = max(end, range.end)
        }
        return total
    }
}

struct ListeningSeek: Codable {
    let from: Double
    let to: Double
}

struct ListeningSessionEvent: Codable {
    let filename: String
    let timestamp: TimeInterval
    let hour: Int
    let weekday: Int
    let listenedSeconds: TimeInterval
    let progress: Double
    let skipped: Bool
    var source: ListeningSource?
    var reason: ListeningEndReason?
    var duration: TimeInterval?
    var startedAt: TimeInterval?
    var mixID: String?
    var manuallySelected: Bool?
    var favorited: Bool?
    var uniqueListenedSeconds: Double?
    var seeks: [ListeningSeek]?
    var replayedRanges: [ListeningRange]?
    var vibe: String?

    // Media position alone is misleading after seeking or resuming.
    var engagement: Double {
        guard let duration, duration > 0 else { return min(1, max(0, progress)) }
        return min(1, max(0, (uniqueListenedSeconds ?? listenedSeconds) / duration))
    }
    var isRejection: Bool {
        if reason == .dislike { return true }
        return (reason == .next || (reason == nil && skipped)) && engagement < 0.35
    }
    var reward: Double {
        if reason == .dislike { return -1 }
        if isRejection { return -0.7 * (1 - engagement) }
        if reason == .sleepTimer || reason == .failure || reason == .interruption { return 0 }
        return engagement >= 0.65 ? engagement : 0
    }
}

enum ListeningSource: String, Codable {
    case library, dailyMix, favorites, playlist, widget, trackVibe, pulseVibe

    var restoredPlaybackSource: Self { self == .dailyMix ? .pulseVibe : self }
}

enum ListeningEndReason: String, Codable {
    case completed, next, previous, selection, dislike, sleepTimer, failure, interruption
}

struct ListeningQuality: Codable {
    let impressions: Int
    let earlySkipRate: Double
    let completionRate: Double
    let favoriteRate: Double

    static func dailyMix(in events: [ListeningSessionEvent]) -> ListeningQuality {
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
enum ListeningTaste {
    static func learnedAdjustment(events: [ListeningSessionEvent], now: TimeInterval) -> Double {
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
