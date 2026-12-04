import Foundation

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

package enum Language: String, CaseIterable, Codable {
    case russian = "Russian", foreign = "Foreign", wordless = "Wordless"
}

package struct Settings: Codable, Equatable {
    package init(
        activity: Activity? = nil, language: Language? = nil
    ) {
        self.activity = activity
        self.language = language
    }

    package var activity: Activity?
    package var language: Language?
    package static let storageKey = "Metal_VibeCustomization"
}

package enum PulseMood: String, CaseIterable {
    case energetic = "Energetic"
    case cheerful = "Cheerful"
    case calm = "Calm"
    case sad = "Sad"

    package var descriptorID: String {
        switch self {
        case .energetic: return "mood/theme---energetic"
        case .cheerful: return "mood/theme---happy"
        case .calm: return "mood/theme---calm"
        case .sad: return "mood/theme---sad"
        }
    }

    package static func explicitLabels(_ value: String) -> [String] {
        let tokens = value.components(separatedBy: CharacterSet(charactersIn: ",;/\0"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        return allCases.filter { mood in
            tokens.contains(mood.rawValue.lowercased()) || (mood == .cheerful && tokens.contains("happy"))
        }.map(\.descriptorID)
    }

    package func boost(score: Double, threshold: Double, reliability: Double) -> Double? {
        guard score.isFinite, threshold > 0, threshold < 1, score >= threshold,
              reliability.isFinite, reliability > 0 else { return nil }
        return (0.62 + 0.28 * min(1, (score - threshold) / (1 - threshold))) * min(1, reliability)
    }
}
