import Foundation
#if SWIFT_PACKAGE
import Core
#endif

package final class History {
    private let file: URL
    package private(set) var document = ListeningTelemetryDocument()

    package var pendingEnd: ListeningEndReason = .selection
    private var manualSelection: String?
    private var source: ListeningSource = .library
    private var coverage = ListeningCoverage()
    private var seeks: [ListeningSeek] = []
    private var replayed: [ListeningRange] = []
    private var replayTarget: ListeningRange?
    private var continuousStart = 0.0
    private var vibe: String?
    private var startedAt = Date()
    private var duration: TimeInterval = 0
    private var isManual = false
    private var favoriteAtStart = false
    private var sessionID: String?
    private var lastUptime: TimeInterval = 0
    package private(set) var currentID: String?
    private var lastTime: TimeInterval = 0
    private var listenedSeconds: TimeInterval = 0

    package init(root: URL) {
        file = root.appendingPathComponent("telemetry.json")
    }

    package func markManual() { isManual = true }

    package func restore() {
        if case let .found(saved) = LocalStateFiles.read(ListeningTelemetryDocument.self, at: file) {
            document = saved
            document.version = 2
        }
    }

    package func save() {
        LocalStateFiles.save(document, at: file, excludeFromBackup: true)
    }

    package func select(_ filename: String) {
        manualSelection = filename
        pendingEnd = .selection
        var stats = document.tracks[filename] ?? TrackListeningTelemetry()
        stats.manualSelections += 1
        document.tracks[filename] = stats
        save()
    }

    package func start(_ filename: String, trackDuration: TimeInterval, resumed: Bool, source: ListeningSource,
                       duration: TimeInterval, position: TimeInterval, favorite: Bool, sessionID: String?, vibe: String?) {
        let now = Date().timeIntervalSince1970
        var stats = document.tracks[filename] ?? TrackListeningTelemetry()

        stats.playStarts += 1
        stats.totalDurationAtStarts += max(0, trackDuration)
        stats.firstPlayedAt = stats.firstPlayedAt ?? now
        stats.lastPlayedAt = now
        stats.recentPlayTimestamps.append(now)
        stats.recentPlayTimestamps = Array(stats.recentPlayTimestamps
            .filter { now - $0 <= 90 * 86_400 }
            .suffix(60))
        if resumed {
            stats.resumeCount += 1
        }

        document.tracks[filename] = stats
        self.source = source
        startedAt = Date()
        self.duration = duration
        coverage = ListeningCoverage()
        seeks.removeAll()
        replayed.removeAll()
        replayTarget = nil
        self.vibe = vibe
        isManual = manualSelection == filename
        favoriteAtStart = favorite
        manualSelection = nil
        self.sessionID = sessionID
        pendingEnd = .selection
        lastUptime = ProcessInfo.processInfo.systemUptime
        currentID = filename
        lastTime = position
        continuousStart = lastTime
        listenedSeconds = 0
        save()
    }

    package func update(_ id: String?, position currentTime: TimeInterval, playing: Bool) {
        guard let filename = currentID, id == filename else { return }
        let delta = currentTime - lastTime
        lastTime = currentTime

        let uptime = ProcessInfo.processInfo.systemUptime
        let elapsed = max(0, uptime - lastUptime)
        lastUptime = uptime
        // Accept background timer intervals, reject seeks and suspension gaps.
        guard playing, delta > 0, elapsed < 120,
              abs(delta - elapsed) < max(0.75, elapsed * 0.15) else { return }
        let listened = min(delta, elapsed)
        listenedSeconds += listened
        coverage.record(from: currentTime - listened, to: currentTime)
        if let target = replayTarget {
            let end = min(currentTime, target.end)
            if end > target.start {
                replayTarget = currentTime >= target.end ? nil : target
                if let range = replayed.last, range.start == target.start {
                    replayed[replayed.count - 1] = ListeningRange(start: range.start, end: max(range.end, end))
                } else if replayed.count < 24 {
                    replayed.append(ListeningRange(start: target.start, end: end))
                }
            }
        }
        var stats = document.tracks[filename] ?? TrackListeningTelemetry()
        stats.totalListeningSeconds += listened
        stats.longestListeningSession = max(stats.longestListeningSession, listenedSeconds)
        document.tracks[filename] = stats
    }

    package func finish(completed: Bool, progress: Double, reason: ListeningEndReason?,
                        favorite: Bool) -> ListeningSessionEvent? {
        guard let filename = currentID else { return nil }
        var stats = document.tracks[filename] ?? TrackListeningTelemetry()

        let endReason = reason ?? (completed ? .completed : pendingEnd)
        let engagement = duration > 0
            ? min(1, coverage.uniqueSeconds / duration) : 0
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

        stats.longestListeningSession = max(stats.longestListeningSession, listenedSeconds)
        document.tracks[filename] = stats
        let date = Date()
        let started = startedAt
        var event = ListeningSessionEvent(
            filename: filename, timestamp: date.timeIntervalSince1970,
            hour: Calendar.current.component(.hour, from: started),
            weekday: Calendar.current.component(.weekday, from: started),
            listenedSeconds: listenedSeconds,
            progress: min(1, max(0, progress)), skipped: endReason == .next || endReason == .dislike,
            source: source, reason: endReason, duration: duration,
            startedAt: started.timeIntervalSince1970, mixID: sessionID,
            manuallySelected: isManual,
            favorited: favorite && !favoriteAtStart
        )
        event.uniqueListenedSeconds = coverage.uniqueSeconds
        event.seeks = seeks.isEmpty ? nil : seeks
        event.replayedRanges = replayed.isEmpty ? nil : replayed
        event.vibe = vibe
        var sessions = document.sessions ?? []
        sessions.append(event)
        document.sessions = Array(sessions.filter {
            date.timeIntervalSince1970 - $0.timestamp < 90 * 86_400
        }.suffix(1000))
        currentID = nil
        lastTime = 0
        listenedSeconds = 0
        save()
        return event
    }

    package func seek(from previous: TimeInterval, to position: TimeInterval) {
        if currentID != nil, abs(position - previous) >= 1 {
            if seeks.count < 48 {
                seeks.append(ListeningSeek(from: previous, to: position))
            }
            // Only count material recently heard in this session. Seeking over
            // an interval and jumping back must not create positive evidence.
            let heardFrom = max(continuousStart, previous - 45)
            replayTarget = position < previous - 2 && position >= heardFrom
                ? ListeningRange(start: position, end: previous) : nil
            continuousStart = position
        }
        anchor(at: position)
    }

    package func anchor(at position: TimeInterval) {
        lastTime = position
        lastUptime = ProcessInfo.processInfo.systemUptime
    }

    package func favorite(_ filename: String, added: Bool) {
        var changes = document.favoriteChanges ?? []
        changes.append(ListeningFavoriteChange(filename: filename,
            timestamp: Date().timeIntervalSince1970, added: added))
        document.favoriteChanges = Array(changes.suffix(500))
        save()
    }

    package func fatigue(for filename: String, now: TimeInterval = Date().timeIntervalSince1970) -> Double {
        guard let stats = document.tracks[filename],
              stats.consecutiveEarlySkips >= 2,
              let lastSkip = stats.lastEarlySkipAt else { return 0 }
        let elapsedDays = max(0, now - lastSkip) / 86_400
        guard elapsedDays < 10 else { return 0 }
        return max(0, 1.0 - (elapsedDays / 10.0))
    }
}
