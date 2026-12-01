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
}

enum DayPart: Int, CaseIterable {
    case morning = 1
    case day = 2
    case evening = 3
    case night = 4

    static func part(forHour hour: Int) -> DayPart {
        switch hour {
        case 6..<12: return .morning
        case 12..<18: return .day
        case 18..<23: return .evening
        default: return .night
        }
    }
}

enum DailyMixMode: String, CaseIterable {
    case forYou, favorites, discovery, rediscover

    var title: String {
        switch self {
        case .forYou: return "For You"
        case .favorites: return "Favorites"
        case .discovery: return "Discover"
        case .rediscover: return "Rediscover"
        }
    }

    var symbol: String {
        switch self {
        case .forYou: return "waveform.path"
        case .favorites: return "heart.fill"
        case .discovery: return "sparkles"
        case .rediscover: return "arrow.counterclockwise"
        }
    }
}

struct DailyMixRemixContext {
    let seed: UInt64
    let recentMixes: [[String]]
    var excludedTrackID: String? = nil
}

enum DailyMixEngine {
    static let maximumTrackCount = 30

    static func dayKey(for date: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> Int64 {
        let components = calendar.dateComponents([.year, .month, .day, .hour], from: date)
        let base = Int64((components.year ?? 0) * 10_000
            + (components.month ?? 0) * 100
            + (components.day ?? 0))
        let part = DayPart.part(forHour: components.hour ?? 0).rawValue
        return base * 10 + Int64(part)
    }

    static func fallbackVibe(
        id: String,
        artist: String,
        duration: TimeInterval
    ) -> AudioVibeProfile {
        return AudioVibeProfile(
            bpm: 120, energy: 0.5, brightness: 0.5, dynamics: 0.5, musicalKey: -1
        )
    }

    static func select(
        from candidates: [DailyMixCandidate],
        dayKey: Int64,
        now: TimeInterval,
        limit: Int = maximumTrackCount,
        remix: DailyMixRemixContext? = nil,
        mode: DailyMixMode = .forYou
    ) -> [String] {
        let scoped = Self.candidates(for: mode, from: candidates)
        guard let remix else {
            return buildSelection(from: scoped, dayKey: dayKey, now: now, limit: limit, remix: nil)
        }
        let history = remix.recentMixes.map { mix in mix.filter { $0 != remix.excludedTrackID } }
        var fallback: [String]?
        // Retry only exact recent repetitions. Tiny libraries may exhaust their
        // possible orders, so retain a bounded fallback rather than looping.
        for attempt in 0..<12 {
            let context = DailyMixRemixContext(
                seed: remix.seed &+ UInt64(attempt) &* 0x9e3779b97f4a7c15,
                recentMixes: remix.recentMixes, excludedTrackID: remix.excludedTrackID)
            let result = buildSelection(from: scoped, dayKey: dayKey, now: now, limit: limit, remix: context)
            if !history.contains(result) { return result }
            if fallback == nil || (fallback == history.last && result != history.last) { fallback = result }
        }
        return fallback ?? []
    }

    static func candidates(for mode: DailyMixMode, from candidates: [DailyMixCandidate]) -> [DailyMixCandidate] {
        guard mode != .forYou else { return candidates }
        let safe = candidates.filter { $0.recentRejection < 0.7 && $0.fatiguePenalty < 0.6 }
        switch mode {
        case .forYou:
            return candidates
        case .favorites:
            return safe.filter { $0.isFavorite || (!$0.isUnheard && $0.taste >= 0.58) }
        case .discovery:
            let lessFamiliar = safe.filter { !$0.isFavorite }
            let pool = lessFamiliar.isEmpty ? safe : lessFamiliar
            guard !pool.isEmpty else { return [] }
            let exposure = pool.map(\.equivalentPlays).sorted()
            let cutoff = max(1.5, exposure[min(exposure.count - 1, exposure.count / 3)])
            return pool.filter { $0.equivalentPlays <= cutoff }
        case .rediscover:
            return safe.filter(\.isRediscovery)
        }
    }

    private static func buildSelection(
        from candidates: [DailyMixCandidate],
        dayKey: Int64,
        now: TimeInterval,
        limit: Int,
        remix: DailyMixRemixContext?
    ) -> [String] {
        guard limit > 0, !candidates.isEmpty else { return [] }

        let available = candidates.filter { $0.id != remix?.excludedTrackID }
        guard !available.isEmpty else { return [] }
        let eligible = available.filter { $0.recentRejection < 0.7 && $0.fatiguePenalty < 0.6 }
        let pool = eligible.isEmpty ? available : eligible
        let exposure = exposureWeights(in: remix?.recentMixes ?? [], excluding: remix?.excludedTrackID)
        let anchors = pool.map { candidate in
            RankedCandidate(candidate: candidate, score: anchorScore(candidate, dayKey: dayKey, now: now)
                - exposure[candidate.id, default: 0] * 0.22)
        }.sorted {
            if abs($0.score - $1.score) > 0.000_001 { return $0.score > $1.score }
            return $0.candidate.id < $1.candidate.id
        }
        let anchor: DailyMixCandidate
        if let remix, let best = anchors.first {
            var shortlist = Array(anchors.filter { $0.score >= best.score - 0.30 }.prefix(8))
            let recentAnchors = Set(remix.recentMixes.suffix(3).compactMap { mix in
                mix.first { $0 != remix.excludedTrackID }
            })
            let fresh = shortlist.filter { !recentAnchors.contains($0.candidate.id) }
            if !fresh.isEmpty { shortlist = fresh }
            anchor = shortlist.max {
                $0.score + remixNoise(seed: remix.seed, key: "anchor|\($0.candidate.id)") * 0.10
                    < $1.score + remixNoise(seed: remix.seed, key: "anchor|\($1.candidate.id)") * 0.10
            }!.candidate
        } else {
            anchor = anchors[0].candidate
        }

        let neighbors = pool.filter {
            $0.hasAnalyzedVibe && vibeDistance($0.vibe, anchor.vibe, duration: $0.duration) < 0.22
        }
        let theme = learnedTheme(neighbors, fallback: anchor.vibe)
        let currentHour = Calendar.autoupdatingCurrent.component(.hour, from: Date(timeIntervalSince1970: now))
        let currentDayPart = DayPart.part(forHour: currentHour)

        let ranked = pool.map { candidate in
            let similarity = candidate.hasAnalyzedVibe
                ? 1 - vibeDistance(candidate.vibe, theme, duration: candidate.duration) : 0.45
            let discovery = candidate.isUnheard ? 0.06 : 0
            let jitter = remix.map { stableUnitValue(for: "pick|\($0.seed)|\(candidate.id)") * 0.20 }
                ?? (stableUnitValue(for: "pick|\(dayKey)|\(candidate.id)") * 0.035)
            let recentPenalty = recencyPenalty(candidate.lastPlayedAt, now: now)
            return RankedCandidate(
                candidate: candidate,
                score: similarity * 0.48
                    + clamp(candidate.taste, 0, 1) * 0.18
                    + candidate.contextAffinity * 0.28
                    + candidate.sessionAffinity * 0.45
                    - candidate.remixPenalty * 0.35
                    - exposure[candidate.id, default: 0] * 0.18
                    + discovery
                    + jitter
                    - recentPenalty
                    - candidate.recentRejection * 0.5
                    - candidate.fatiguePenalty * 0.6
            )
        }
        .sorted {
            if abs($0.score - $1.score) > 0.000_001 { return $0.score > $1.score }
            return $0.candidate.id < $1.candidate.id
        }

        let sessionCount = pool.count <= 5 ? pool.count : max(5, Int(ceil(Double(pool.count) * 0.6)))
        let desiredCount = min(limit, sessionCount)
        if desiredCount == 1 { return [anchor.id] }
        let perArtistLimit = ranked.count >= 10 ? 2 : desiredCount
        var artistCounts = [normalizedArtistKey(for: anchor): 1]
        var selected = [anchor]
        var selectedIDs: Set<String> = [anchor.id]

        for item in ranked where !selectedIDs.contains(item.candidate.id) {
            let artistKey = normalizedArtistKey(for: item.candidate)
            guard artistCounts[artistKey, default: 0] < perArtistLimit else { continue }
            selected.append(item.candidate)
            selectedIDs.insert(item.candidate.id)
            artistCounts[artistKey, default: 0] += 1
            if selected.count == desiredCount { break }
        }

        if selected.count < desiredCount {
            for item in ranked where !selectedIDs.contains(item.candidate.id) {
                selected.append(item.candidate)
                selectedIDs.insert(item.candidate.id)
                if selected.count == desiredCount { break }
            }
        }

        return orderAsEnergyArc(selected, anchor: anchor, theme: theme, dayKey: dayKey, dayPart: currentDayPart, remix: remix)
            .map(\.id)
    }

    private struct RankedCandidate {
        let candidate: DailyMixCandidate
        let score: Double
    }

    private static func anchorScore(
        _ candidate: DailyMixCandidate,
        dayKey: Int64,
        now: TimeInterval
    ) -> Double {
        if candidate.isUnheard {
            return -0.3 + stableUnitValue(for: "new|\(dayKey)|\(candidate.id)") * 0.2
                - candidate.remixPenalty * 0.75 + candidate.sessionAffinity * 0.5
        }
        if candidate.fatiguePenalty > 0.3 { return -10.0 }
        let rotation = stableUnitValue(for: "anchor|\(dayKey)|\(candidate.id)") * 0.04
        return clamp(candidate.taste, 0, 1) * 0.35
            + candidate.contextAffinity * 0.60
            + candidate.sessionAffinity * 0.85
            - candidate.remixPenalty * 0.75
            + (candidate.hasAnalyzedVibe ? 0.10 : 0)
            + rotation
            - candidate.recentRejection * 1.5
            - candidate.fatiguePenalty * 2.0
            - recencyPenalty(candidate.lastPlayedAt, now: now) * 0.8
    }

    private static func learnedTheme(_ candidates: [DailyMixCandidate], fallback: AudioVibeProfile) -> AudioVibeProfile {
        guard !candidates.isEmpty else { return fallback }
        let weights = candidates.map { max(0.05, $0.contextAffinity + $0.taste * 0.3) }
        let total = weights.reduce(0, +)
        func mean(_ key: KeyPath<AudioVibeProfile, Double>) -> Double {
            zip(candidates, weights).reduce(0) { $0 + $1.0.vibe[keyPath: key] * $1.1 } / total
        }
        return AudioVibeProfile(
            bpm: mean(\.bpm), energy: mean(\.energy),
            brightness: mean(\.brightness), dynamics: mean(\.dynamics),
            musicalKey: fallback.musicalKey
        )
    }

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

    private static func orderAsEnergyArc(
        _ candidates: [DailyMixCandidate],
        anchor: DailyMixCandidate,
        theme: AudioVibeProfile,
        dayKey: Int64,
        dayPart: DayPart,
        remix: DailyMixRemixContext?
    ) -> [DailyMixCandidate] {
        guard candidates.count > 1 else { return candidates }
        var ordered = [anchor]
        var remaining = candidates.filter { $0.id != anchor.id }

        while !remaining.isEmpty {
            let progress = Double(ordered.count) / Double(max(1, candidates.count - 1))
            let arc = sin(progress * .pi)
            let baseEnergy = (dayPart == .night) ? min(theme.energy, 0.45) : theme.energy
            let energySpread = (dayPart == .night) ? 0.14 : 0.24
            let targetEnergy = clamp(baseEnergy - 0.08 + arc * energySpread, 0, 1)
            let targetTempo = clamp(theme.bpm - 5 + arc * 12, 70, 180)
            let previous = ordered[ordered.count - 1]

            let scores = remaining.indices.map { index in
                (index: index, score: flowScore(remaining[index], previous: previous,
                    targetEnergy: targetEnergy, targetTempo: targetTempo,
                    dayKey: dayKey, position: ordered.count))
            }.sorted {
                if abs($0.score - $1.score) > 0.000_001 { return $0.score > $1.score }
                return remaining[$0.index].id < remaining[$1.index].id
            }
            let nextIndex: Int
            if let remix, let best = scores.first {
                // Choose among musically compatible neighbors, rather than
                // rebuilding the same greedy path on every shake.
                let shortlist = scores.filter { $0.score >= best.score - 0.18 }.prefix(5)
                nextIndex = shortlist.max {
                    $0.score + remixNoise(seed: remix.seed, key: "flow|\(ordered.count)|\(remaining[$0.index].id)") * 0.09
                        < $1.score + remixNoise(seed: remix.seed, key: "flow|\(ordered.count)|\(remaining[$1.index].id)") * 0.09
                }!.index
            } else {
                nextIndex = scores[0].index
            }
            ordered.append(remaining.remove(at: nextIndex))
        }
        return ordered
    }

    private static func flowScore(
        _ candidate: DailyMixCandidate,
        previous: DailyMixCandidate,
        targetEnergy: Double,
        targetTempo: Double,
        dayKey: Int64,
        position: Int
    ) -> Double {
        let energyFit = 1 - abs(candidate.vibe.energy - targetEnergy)
        let tempoFit = 1 - tempoDistance(candidate.vibe.bpm, targetTempo)
        let transitionTempo = 1 - tempoDistance(candidate.vibe.bpm, previous.vibe.bpm)
        let transitionTone = 1 - abs(candidate.vibe.brightness - previous.vibe.brightness)
        let harmonicFit = harmonicCompatibility(candidate.vibe.musicalKey, previous.vibe.musicalKey)
        let tieBreak = stableUnitValue(for: "flow|\(dayKey)|\(position)|\(candidate.id)")
        return energyFit * 0.26
            + tempoFit * 0.18
            + transitionTempo * 0.18
            + transitionTone * 0.12
            + harmonicFit * 0.14
            + clamp(candidate.taste, 0, 1) * 0.09
            + tieBreak * 0.03
    }

    private static func harmonicCompatibility(_ key1: Int, _ key2: Int) -> Double {
        guard key1 >= 0, key2 >= 0 else { return 0.5 }
        let fifths1 = (key1 * 7) % 12
        let fifths2 = (key2 * 7) % 12
        let directDist = abs(fifths1 - fifths2)
        let circularDist = min(directDist, 12 - directDist)
        return clamp(1.0 - (Double(circularDist) / 4.0), 0.0, 1.0)
    }

    private static func tempoDistance(_ lhs: Double, _ rhs: Double) -> Double {
        let direct = abs(lhs - rhs)
        let halfTime = abs(lhs * 2 - rhs)
        let doubleTime = abs(lhs - rhs * 2)
        return clamp(min(direct, halfTime, doubleTime) / 70, 0, 1)
    }

    private static func recencyPenalty(_ lastPlayedAt: TimeInterval?, now: TimeInterval) -> Double {
        guard let lastPlayedAt else { return 0 }
        let days = max(0, now - lastPlayedAt) / 86_400
        if days < 1 { return 0.24 }
        if days < 4 { return 0.24 * (1 - (days - 1) / 3) }
        return 0
    }

    private static func normalizedArtistKey(for candidate: DailyMixCandidate) -> String {
        let artist = candidate.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return artist.isEmpty || artist == "unknown artist" ? "unknown:\(candidate.id)" : artist
    }

    private static func clamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        min(upper, max(lower, value))
    }

    private static func exposureWeights(in history: [[String]], excluding excludedID: String?) -> [String: Double] {
        var weights = [String: Double]()
        var total = 0.0
        for (age, mix) in history.reversed().enumerated() {
            let weight = pow(0.72, Double(age))
            total += weight
            for (position, id) in mix.filter({ $0 != excludedID }).enumerated() {
                weights[id, default: 0] += weight * (position < 5 ? 1 : 0.55)
            }
        }
        guard total > 0 else { return weights }
        return weights.mapValues { $0 / total }
    }

    private static func remixNoise(seed: UInt64, key: String) -> Double {
        let unit = clamp(stableUnitValue(for: "\(seed)|\(key)"), 0.000_001, 0.999_999)
        return -log(-log(unit))
    }

    private static func stableUnitValue(for value: String) -> Double {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        // Avalanche the hash so adjacent revision/seed values do not produce
        // correlated rankings for similarly named tracks.
        hash = (hash ^ (hash >> 30)) &* 0xbf58476d1ce4e5b9
        hash = (hash ^ (hash >> 27)) &* 0x94d049bb133111eb
        hash ^= hash >> 31
        let mantissa = hash & 0x001f_ffff_ffff_ffff
        return Double(mantissa) / Double(0x001f_ffff_ffff_ffff as UInt64)
    }
}
