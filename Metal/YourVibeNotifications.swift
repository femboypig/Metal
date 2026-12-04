import Library
import Foundation
import UIKit
import UserNotifications

@MainActor
final class YourVibeNotifications {
    static let shared = YourVibeNotifications()
    static let category = "METAL_YOUR_VIBE"
    private static let legacyCategory = "METAL_DAILY_MIX"
    private static let destinationKey = "metal.destination"
    private static let modeKey = "metal.vibe"

    private let center = UNUserNotificationCenter.current()
    private let rankingQueue = DispatchQueue(label: "metal.vibe-notifications", qos: .utility)
    private let identifier = "metal.your-vibe.next"
    private let lastDateKey = "Metal_YourVibeNotificationDate"
    private let lastModesKey = "Metal_YourVibeNotificationModes"
    private var scheduling = false

    static func mode(for content: UNNotificationContent) -> PulseVibe? {
        if content.categoryIdentifier == category,
           let name = content.userInfo[modeKey] as? String { return PulseVibe(rawValue: name) }
        if content.categoryIdentifier == legacyCategory || content.userInfo[destinationKey] as? String == "daily-mix" {
            return .forYou
        }
        return nil
    }

    func register() {
        let categories: Set<UNNotificationCategory> = [
            UNNotificationCategory(identifier: Self.category, actions: [], intentIdentifiers: [], options: [])
        ]
        center.setNotificationCategories(categories)
        let legacy = (1...31).map { "metal.daily-mix.day.\($0)" } +
            (0..<60).map { "metal.daily-mix.minute.\($0)" }
        center.removePendingNotificationRequests(withIdentifiers: legacy)
        center.removeDeliveredNotifications(withIdentifiers: legacy)
    }

    func update(for owner: ViewController) {
        guard !owner.library.tracks.isEmpty else {
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            return
        }
        guard !scheduling else { return }
        scheduling = true
        Task { [weak owner] in
            defer { scheduling = false }
            let settings = await center.notificationSettings()
            switch settings.authorizationStatus {
            case .notDetermined:
                guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            case .denied:
                center.removePendingNotificationRequests(withIdentifiers: [identifier])
                return
            case .authorized, .provisional, .ephemeral:
                break
            @unknown default:
                return
            }
            guard let owner, !owner.library.tracks.isEmpty,
                  !(await center.pendingNotificationRequests()).contains(where: { $0.identifier == identifier }) else { return }

            let defaults = UserDefaults.standard
            let now = Date()
            let events = owner.listeningTelemetry.sessions ?? []
            let date = PulseInvitation.nextDate(after: now, lastScheduled: defaults.object(forKey: lastDateKey) as? Date,
                listeningHours: events.suffix(80).filter { $0.engagement >= 0.3 }.map(\.hour))
            let recentModes = (defaults.stringArray(forKey: lastModesKey) ?? []).compactMap(PulseVibe.init(rawValue:))
            let revision = owner.libraryLoadGeneration
            let candidates = owner.vibeCandidates(now: date)
            let recent = owner.pulseRecentListeningIDs
            let work = owner.intelligenceRankingWork(from: candidates, previousTrackID: recent.last,
                recentTrackIDs: recent, reservedTrackIDs: [], previousUpcoming: [],
                seed: UInt64(max(0, date.timeIntervalSince1970)), date: date)
            let mode: PulseVibe? = await withCheckedContinuation { continuation in
                rankingQueue.async {
                    var context = work()
                    let modes = PulseInvitation.modes(hour: Calendar.current.component(.hour, from: date),
                        recent: recentModes)
                    let byID = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    let match = modes.first { mode in
                        context.vibe = mode
                        return context.rank(.expanded).contains { item in
                            byID[item.trackID].map { $0.fitsVibeInvitation(mode) } ?? false
                        }
                    }
                    continuation.resume(returning: match)
                }
            }
            guard let mode, owner.libraryLoadGeneration == revision, !owner.library.tracks.isEmpty else { return }
            let content = UNMutableNotificationContent()
            let copy = mode.invitationCopy
            content.title = copy.title
            content.body = copy.body
            content.sound = .default
            content.categoryIdentifier = Self.category
            content.threadIdentifier = "metal.your-vibe"
            content.userInfo = [Self.destinationKey: "your-vibe", Self.modeKey: mode.rawValue]
            let calendar = Calendar.autoupdatingCurrent
            let time = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: time, repeats: false)
            do {
                try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
                defaults.set(date, forKey: lastDateKey)
                defaults.set(Array((recentModes + [mode]).suffix(3)).map(\.rawValue), forKey: lastModesKey)
            } catch {
                print("Your Vibe invitation could not be scheduled: \(error.localizedDescription)")
            }
        }
    }
}

private extension DailyMixCandidate {
    func fitsVibeInvitation(_ vibe: PulseVibe) -> Bool {
        switch vibe {
        case .forYou: return true
        case .favorites: return isFavorite || equivalentPlays >= 2 && taste >= 0.45
        case .discover: return isUnheard || equivalentPlays < 1
        case .rediscover: return isRediscovery
        }
    }
}

private extension PulseVibe {
    var invitationCopy: (title: String, body: String) {
        switch self {
        case .forYou: return ("Your vibe is ready.", "A selection shaped by what you listen to.")
        case .favorites: return ("Back to your favorites.", "Play the songs you keep coming back to.")
        case .discover: return ("Try something different.", "Find a new favorite in your library.")
        case .rediscover: return ("Give it another listen.", "Rediscover songs you haven’t played in a while.")
        }
    }
}
