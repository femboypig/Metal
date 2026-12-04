import Foundation

package enum Mood: String, CaseIterable, Codable {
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
