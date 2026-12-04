import Foundation
#if SWIFT_PACKAGE
import Core
import Audio
#endif

package enum Mode: String, CaseIterable {
    case forYou, favorites, discover, rediscover

    package var title: String {
        switch self {
        case .forYou: return "For you"
        case .favorites: return "Favorites"
        case .discover: return "Discover"
        case .rediscover: return "Rediscover"
        }
    }

    // speed, deformation, fine detail, glow
    package var dynamics: SIMD4<Float> {
        switch self {
        case .forYou: return SIMD4(1, 1, 1, 1)
        case .favorites: return SIMD4(0.68, 0.70, 0.55, 0.85)
        case .discover: return SIMD4(1.35, 1.25, 1.35, 1.10)
        case .rediscover: return SIMD4(0.48, 0.45, 0.40, 0.70)
        }
    }

    package var tint: SIMD3<Float> {
        switch self {
        case .forYou: return SIMD3(0.66, 0.16, 0.76)
        case .favorites: return SIMD3(0.96, 0.43, 0.24)
        case .discover: return SIMD3(0.30, 0.35, 0.97)
        case .rediscover: return SIMD3(0.18, 0.62, 0.66)
        }
    }
}

package enum Activity: String, CaseIterable, Codable {
    case night = "Night", focus = "Focus", walk = "Walk"

    package func adjustment(bpm: Double, energy: Double, brightness: Double, dynamics: Double) -> Double {
        let tempo = bpm > 0 ? bpm : 110
        let distance: Double
        switch self {
        case .night:
            distance = abs(energy - 0.26) * 0.65 + abs(brightness - 0.34) * 0.35
        case .focus:
            distance = abs(energy - 0.38) * 0.45 + abs(dynamics - 0.30) * 0.55
        case .walk:
            let walkingTempo = [tempo, tempo * 2, tempo * 0.5].map { abs($0 - 116) }.min() ?? 0
            distance = min(1, walkingTempo / 55) * 0.55 + abs(energy - 0.62) * 0.45
        }
        return (0.50 - distance) * 0.6
    }
}

package struct Settings: Codable, Equatable {
    package init(
        activity: Activity? = nil, mood: Mood? = nil, language: TrackLanguage? = nil
    ) {
        self.activity = activity
        self.mood = mood
        self.language = language
    }

    package var activity: Activity?
    package var mood: Mood?
    package var language: TrackLanguage?
    package static let storageKey = "Metal_VibeCustomization"
}
