#if SWIFT_PACKAGE
import Audio
#endif
import Foundation

package struct Candidate: Equatable {
    package init(
        id: String, artist: String, duration: TimeInterval, taste: Double, isUnheard: Bool,
        lastPlayedAt: TimeInterval? = nil, vibe: Features, contextAffinity: Double = 0,
        hasAnalyzedVibe: Bool = true, recentRejection: Double = 0, fatiguePenalty: Double = 0,
        sessionAffinity: Double = 0, remixPenalty: Double = 0, isFavorite: Bool = false,
        equivalentPlays: Double = 0, isRediscovery: Bool = false, availableSince: Double? = nil,
        explicitMoodLabels: [String] = []
    ) {
        self.id = id
        self.artist = artist
        self.duration = duration
        self.taste = taste
        self.isUnheard = isUnheard
        self.lastPlayedAt = lastPlayedAt
        self.vibe = vibe
        self.contextAffinity = contextAffinity
        self.hasAnalyzedVibe = hasAnalyzedVibe
        self.recentRejection = recentRejection
        self.fatiguePenalty = fatiguePenalty
        self.sessionAffinity = sessionAffinity
        self.remixPenalty = remixPenalty
        self.isFavorite = isFavorite
        self.equivalentPlays = equivalentPlays
        self.isRediscovery = isRediscovery
        self.availableSince = availableSince
        self.explicitMoodLabels = explicitMoodLabels
    }

    package let id: String
    package let artist: String
    package let duration: TimeInterval
    package let taste: Double
    package let isUnheard: Bool
    package let lastPlayedAt: TimeInterval?
    package let vibe: Features
    package var contextAffinity: Double = 0
    package var hasAnalyzedVibe: Bool = true
    package var recentRejection: Double = 0
    package var fatiguePenalty: Double = 0
    package var sessionAffinity: Double = 0
    package var remixPenalty: Double = 0
    package var isFavorite: Bool = false
    package var equivalentPlays: Double = 0
    package var isRediscovery: Bool = false
    package var availableSince: Double?
    package var explicitMoodLabels: [String] = []
}
