#if canImport(Core)
import Core
#endif
import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

package struct IntelligenceDetailTargets: Codable, Equatable {
    package static let storageKey = "Metal_IndexingLibraryDetailTargets"
    package let enriched: Set<String>
    package let full: Set<String>

    package static func select(library: Set<String>, favorites: Set<String>,
                       events: [ListeningSessionEvent]) -> Self {
        var counts: [String: Int] = [:]
        var latest: [String: Double] = [:]
        var replayed = Set<String>()
        for event in events where library.contains(event.filename) && Taste.reward(event) >= 0.5 {
            counts[event.filename, default: 0] += 1
            latest[event.filename] = max(latest[event.filename] ?? 0, event.timestamp)
            if event.replayedRanges?.isEmpty == false { replayed.insert(event.filename) }
        }
        let ranked = library.filter { favorites.contains($0) || counts[$0, default: 0] >= 2 || replayed.contains($0) }
            .sorted { a, b in
                func score(_ id: String) -> Int {
                    (favorites.contains(id) ? 4 : 0) + (replayed.contains(id) ? 2 : 0) + min(3, counts[id, default: 0])
                }
                if score(a) != score(b) { return score(a) > score(b) }
                if latest[a] != latest[b] { return (latest[a] ?? 0) > (latest[b] ?? 0) }
                return a < b
            }
        let enriched = ranked.prefix(12)
        return Self(enriched: Set(enriched),
                    full: Set(enriched.filter { favorites.contains($0) || replayed.contains($0) }.prefix(3)))
    }
}
