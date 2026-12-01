import Foundation

struct AudioVibeProfile: Codable, Equatable {
    let bpm: Double
    let energy: Double
    let brightness: Double
    let dynamics: Double
    var musicalKey: Int = -1

    enum CodingKeys: String, CodingKey {
        case bpm
        case energy
        case brightness
        case dynamics
        case musicalKey
    }

    init(
        bpm: Double,
        energy: Double,
        brightness: Double,
        dynamics: Double,
        musicalKey: Int = -1
    ) {
        self.bpm = bpm
        self.energy = energy
        self.brightness = brightness
        self.dynamics = dynamics
        self.musicalKey = musicalKey
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bpm = try container.decode(Double.self, forKey: .bpm)
        energy = try container.decode(Double.self, forKey: .energy)
        brightness = try container.decode(Double.self, forKey: .brightness)
        dynamics = try container.decode(Double.self, forKey: .dynamics)
        musicalKey = try container.decodeIfPresent(Int.self, forKey: .musicalKey) ?? -1
    }
}

struct DailyMixCandidate: Equatable {
    let id: String
    let artist: String
    let duration: TimeInterval
    let taste: Double
    let isUnheard: Bool
    let lastPlayedAt: TimeInterval?
    let vibe: AudioVibeProfile
    var contextAffinity: Double = 0
    var hasAnalyzedVibe: Bool = true
    var recentRejection: Double = 0
    var fatiguePenalty: Double = 0
    var sessionAffinity: Double = 0
    var remixPenalty: Double = 0
    var isFavorite: Bool = false
    var equivalentPlays: Double = 0
    var isRediscovery: Bool = false
    var availableSince: Double?
    var explicitMoodLabels: [String] = []
}

enum VibeAudioSimilarity {
    static let fallback = AudioVibeProfile(bpm: 120, energy: 0.5, brightness: 0.5, dynamics: 0.5)

    static func vibeDistance(
        _ lhs: AudioVibeProfile,
        _ rhs: AudioVibeProfile,
        duration: TimeInterval
    ) -> Double {
        let tempo = tempoDistance(lhs.bpm, rhs.bpm)
        let energy = abs(lhs.energy - rhs.energy)
        let brightness = abs(lhs.brightness - rhs.brightness)
        let dynamics = abs(lhs.dynamics - rhs.dynamics)
        let extremeDurationPenalty = duration > 0 && (duration < 55 || duration > 720) ? 0.08 : 0
        return clamp(
            tempo * 0.38 + energy * 0.34 + brightness * 0.20 + dynamics * 0.08
                + extremeDurationPenalty,
            0,
            1
        )
    }

    private static func tempoDistance(_ lhs: Double, _ rhs: Double) -> Double {
        let direct = abs(lhs - rhs)
        let halfTime = abs(lhs * 2 - rhs)
        let doubleTime = abs(lhs - rhs * 2)
        return clamp(min(direct, halfTime, doubleTime) / 70, 0, 1)
    }

    private static func clamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        min(upper, max(lower, value))
    }

}
