import Foundation
#if SWIFT_PACKAGE
import Audio
import Core
#endif

/// Settings and session history belong to the ranker. Playback receives track IDs.
package final class Engine {
    package private(set) var mode: Mode
    package private(set) var settings: Settings
    package var recent: [String] = []
    package var previousUpcoming: [String] = []
    package var sessionID = UUID().uuidString
    package var referenceID: String?
    package var activation: UUID?
    package var continuation: UUID?
    package var lastExtension: String?
    package var startCustomizedVibe = false

    private let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        mode = defaults.string(forKey: "Metal_PulseVibe").flatMap(Mode.init(rawValue:)) ?? .forYou
        settings = defaults.data(forKey: Settings.storageKey)
            .flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
    }

    package func select(_ mode: Mode) {
        if self.mode != mode { activation = nil }
        self.mode = mode
        defaults.set(mode.rawValue, forKey: "Metal_PulseVibe")
    }

    package func configure(_ draft: Settings) {
        settings = draft
        if let data = try? JSONEncoder().encode(draft) { defaults.set(data, forKey: Settings.storageKey) }
        continuation = nil
        lastExtension = nil
    }

    package func prepare(candidates: [Candidate], analyses: [String: Analysis], history: [ListeningSessionEvent],
                         favorites: Set<String>, favoriteChanges: [ListeningFavoriteChange], previous: String?,
                         recent: [String], reserved: Set<String>, upcoming: [String], seed: UInt64,
                         mode: Mode?, reference: String?, languages: [String: TrackLanguage],
                         moodThresholds: [String: Double], date: Date) -> () -> Ranking {
        let selected = mode ?? self.mode
        let filters = reference == nil ? settings : Settings()
        let calendar = Calendar.current
        return {
            let profile = Taste.fit(events: history, analyses: analyses, favorites: favorites, previous: previous,
                now: date.timeIntervalSince1970, hour: calendar.component(.hour, from: date),
                weekday: calendar.component(.weekday, from: date), favoriteChanges: favoriteChanges)
            return Ranking(candidates: candidates, profile: profile, analyses: analyses, vibe: selected,
                now: date.timeIntervalSince1970, previous: previous, recent: recent, reserved: reserved,
                upcoming: upcoming, seed: seed, events: history, favoriteChanges: favoriteChanges,
                mood: filters.mood, moodThresholds: moodThresholds,
                customization: filters, languages: languages, referenceTrackID: reference)
        }
    }
}
