#if SWIFT_PACKAGE
import Audio
#endif
#if canImport(Core)
import Core
#endif
import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

package struct MusicTaste: Codable {
    package struct Moment: Codable {
        var weight = 0.0
        var sum = 0.0
        var squares = 0.0
        mutating func add(_ value: Double, _ importance: Double) {
            weight += importance
            sum += value * importance
            squares += value * value * importance
        }
        var mean: Double { sum / max(0.001, weight) }
        var variance: Double { max(0, squares / max(0.001, weight) - mean * mean) }
    }
    package struct Evidence: Codable {
        var positive = Moment()
        var negative = Moment()
        var session = Moment()
    }
    package var measurements: [String: Evidence] = [:]

    package static func group(_ id: String) -> String {
        if let prefix = id.components(separatedBy: "---").first, prefix != id {
            return prefix == "mood/theme" ? "mood" : prefix
        }
        if id.hasPrefix("chroma") { return "harmony" }
        if MusicDSP.rhythmNames.contains(id) { return "rhythm" }
        if id == "section_boundaries_per_minute" { return "structure" }
        return "acoustic"
    }

    private static func measurementKey(_ descriptor: MusicDescriptor) -> String {
        // Models that estimate the same instrument can have different score
        // distributions. Keep their learned scales separate during migration.
        if group(descriptor.id) == "instrument" {
            return descriptor.id + " · " + descriptor.source
        }
        return descriptor.id
    }

    private static func reliability(_ descriptor: MusicDescriptor) -> Double {
        descriptor.confidence.map { max(0.10, min(1, Double($0))) } ?? 1
    }

    package mutating func observe(_ descriptors: [MusicDescriptor], reward: Double, currentSession: Bool) {
        guard reward.isFinite, abs(reward) > 0.02 else { return }
        for descriptor in descriptors where descriptor.value.isFinite {
            let key = Self.measurementKey(descriptor)
            let weight = abs(reward) * Self.reliability(descriptor)
            let value = Double(descriptor.value)
            if reward > 0 {
                measurements[key, default: Evidence()].positive.add(value, weight)
                if currentSession { measurements[key, default: Evidence()].session.add(value, weight) }
            } else {
                measurements[key, default: Evidence()].negative.add(value, weight)
            }
        }
    }

    package func contributions(_ descriptors: [MusicDescriptor]) -> [String: Double] {
        var scores: [String: (Double, Double)] = [:]
        for descriptor in descriptors {
            guard let learned = measurements[Self.measurementKey(descriptor)], descriptor.value.isFinite else { continue }
            let group = Self.group(descriptor.id)
            let scaleFloor: Double
            if descriptor.id.contains("hz") { scaleFloor = 180 }
            else if descriptor.id.hasSuffix("_midi") || descriptor.id.hasSuffix("_semitones") { scaleFloor = 3 }
            else if descriptor.id.hasSuffix("_db") || descriptor.id.hasSuffix("_dbtp") || descriptor.id.contains("dbfs") { scaleFloor = 5 }
            else if descriptor.id.contains("bpm") { scaleFloor = 10 }
            else if descriptor.id.hasPrefix("mfcc_") { scaleFloor = 2 }
            else { scaleFloor = 0.12 }
            let scale = max(scaleFloor, sqrt(max(learned.positive.variance, learned.negative.variance)))
            let value = Double(descriptor.value)
            func match(_ moment: Moment) -> Double {
                min(1, moment.weight / 4) * exp(-abs(value - moment.mean) / scale)
            }
            let reliability = Self.reliability(descriptor)
            let signed = match(learned.positive) - 0.75 * match(learned.negative)
            let old = scores[group] ?? (0, 0)
            scores[group] = (old.0 + signed * reliability, old.1 + 1)
            let session = scores["session_descriptors"] ?? (0, 0)
            if learned.session.weight > 0 {
                scores["session_descriptors"] = (session.0 + match(learned.session) * reliability, session.1 + 1)
            }
        }
        return scores.mapValues { $0.0 / max(1, $0.1) }
    }
}

package struct IntelligenceRankItem: Codable {
    package let trackID: String
    package let score: Double
    package let contributions: [String: Double]
    package let completion: Double?
    package let skip: Double?
}

package struct IntelligenceRankComparison: Codable {
    package let seed: UInt64
    package let candidates: Int
    package let vibe: String
    package let legacy: [IntelligenceRankItem]
    package let mert: [IntelligenceRankItem]
    package let expanded: [IntelligenceRankItem]
    package var holdout: [String: IntelligenceHoldout]?
    package var mertCandidates: Int?
    package var featureCandidates: Int?
    package var contributionCounts: [String: Int]?
    package var holdoutByVibe: [String: [String: IntelligenceHoldout]]?
    package var diversityByVibe: [String: [String: Double]]?
    package var featureAblationByVibe: [String: [String: IntelligenceHoldout]]?
    package var featureCandidatesBySource: [String: Int]?
    package var featureAblationScope: String?
    package var baselineDescription: String?
    package var customized: [IntelligenceRankItem]?
}

package enum IntelligenceFeatureSource: String, CaseIterable {
    case basicPitch, yamnet, openUnmix, loudness, truePeak, moodTags, mertInstrumentTags

    package func contains(_ descriptor: MusicDescriptor) -> Bool {
        switch self {
        case .basicPitch: return descriptor.source == "Basic Pitch"
        case .yamnet: return descriptor.source == "Google YAMNet / AudioSet"
        case .openUnmix: return VocalAnalysis.ids.contains(descriptor.id)
        case .loudness: return descriptor.id == IntegratedLoudness.descriptorID
        case .truePeak: return descriptor.id == TruePeakMeter.descriptorID
        case .moodTags:
            return descriptor.id.hasPrefix("mood/theme---")
                && (descriptor.source == "MTG-Jamendo / MERT" || descriptor.source == "Emotify / MERT")
        case .mertInstrumentTags:
            return descriptor.id.hasPrefix("instrument---") && descriptor.source == "MTG-Jamendo / MERT"
        }
    }

    package var resultKey: String { "without_" + rawValue }
}

package struct IntelligenceHoldout: Codable {
    package let recallAt10: Double
    package let ndcgAt10: Double
    package let relevantTracks: Int
    package let holdoutInteractions: Int
    package var windows: Int?
}

package struct Ranking {
    package init(
        candidates: [Candidate], profile: Taste.Profile, analyses: [String: Analysis], vibe: Mode,
        now: Double, previous: String? = nil, recent: [String], reserved: Set<String>,
        upcoming: [String], seed: UInt64, events: [ListeningSessionEvent] = [],
        favoriteChanges: [ListeningFavoriteChange] = [], mood: Mood? = nil,
        moodThresholds: [String: Double] = [:], customization: Settings = Settings(), languages: [String: TrackLanguage] = [:],
        referenceTrackID: String? = nil
    ) {
        self.candidates = candidates
        self.profile = profile
        self.analyses = analyses
        self.vibe = vibe
        self.now = now
        self.previous = previous
        self.recent = recent
        self.reserved = reserved
        self.upcoming = upcoming
        self.seed = seed
        self.events = events
        self.favoriteChanges = favoriteChanges
        self.mood = mood
        self.moodThresholds = moodThresholds
        self.customization = customization
        self.languages = languages
        self.referenceTrackID = referenceTrackID
    }

    package enum Variant: Equatable { case legacy, mert, expanded }
    package let candidates: [Candidate]
    package let profile: Taste.Profile
    package let analyses: [String: Analysis]
    package var vibe: Mode
    package let now: Double
    package let previous: String?
    package let recent: [String]
    package let reserved: Set<String>
    package let upcoming: [String]
    package let seed: UInt64
    package var events: [ListeningSessionEvent] = []
    package var favoriteChanges: [ListeningFavoriteChange] = []
    package var mood: Mood?

    package var moodThresholds: [String: Double] = [:]
    package var customization = Settings()
    package var languages: [String: TrackLanguage] = [:]
    package var referenceTrackID: String?

    package func eligible(reserving reserved: Set<String>) -> [Candidate] {
        let compatible = candidates.filter { candidate in
            candidate.id != referenceTrackID &&
                (customization.language.map { languages[candidate.id] == $0 } ?? true)
        }
        return Self.select(compatible, mode: vibe, now: now, reserving: reserved)
    }

    package static func select(_ candidates: [Candidate], mode: Mode, now: Double,
                               reserving reserved: Set<String> = []) -> [Candidate] {
        let safe = candidates.filter { $0.recentRejection < 0.7 && $0.fatiguePenalty < 0.6 }
        let preferred = safe.filter { belongsToMode($0, vibe: mode) }
        guard mode == .rediscover, !preferred.contains(where: { !reserved.contains($0.id) }) else {
            return preferred
        }

        // Older favorites still have first choice. Thin histories can return a
        // previously heard song even if it lacks repeat counts or a favorite.
        let heard = safe.filter { candidate in
            !reserved.contains(candidate.id) && !candidate.isUnheard &&
                (candidate.lastPlayedAt.map { now - $0 >= 3 * 86_400 } ?? false)
        }
        let older = heard.filter { candidate in
            candidate.lastPlayedAt.map { now - $0 >= 7 * 86_400 } ?? false
        }
        // Keep reserved members for transition scoring. Flow excludes them from picks.
        return preferred + (older.isEmpty ? heard : older)
    }

    package func activityAdjustment(for candidate: Candidate) -> Double {
        guard let activity = customization.activity, candidate.hasAnalyzedVibe else { return 0 }
        let sound = candidate.vibe
        return activity.adjustment(bpm: sound.bpm, energy: sound.energy,
            brightness: sound.brightness, dynamics: sound.dynamics)
    }

    package static func belongsToMode(_ candidate: Candidate, vibe: Mode) -> Bool {
        switch vibe {
        case .forYou: return true
        case .favorites: return candidate.isFavorite || (candidate.equivalentPlays >= 2 && candidate.taste >= 0.58)
        case .discover: return !candidate.isFavorite && (candidate.isUnheard || candidate.equivalentPlays < 1)
        case .rediscover: return candidate.isRediscovery
        }
    }

    package static func moodAdjustment(_ mood: Mood, candidate: Candidate,
                                       analysis: Analysis?, thresholds: [String: Double]) -> Double? {
        let id = mood.descriptorID
        if candidate.explicitMoodLabels.contains(id) { return 1 }
        guard let threshold = thresholds[id], let tag = analysis?.tags?.first(where: { $0.id == id }),
              let confidence = tag.confidence else { return nil }
        return mood.boost(score: Double(tag.value), threshold: threshold, reliability: Double(confidence))
    }

    package func rank(_ variant: Variant, omitting source: IntelligenceFeatureSource? = nil) -> [IntelligenceRankItem] {
        rank(variant, omitting: source, evidenceCache: [:])
    }

    private func rank(_ variant: Variant, omitting source: IntelligenceFeatureSource?,
                      evidenceCache: [String: Taste.Evidence]) -> [IntelligenceRankItem] {
        var evidenceByID: [String: Taste.Evidence] = [:]
        var components: [String: [String: Double]] = [:]
        var adjustment: [String: Double] = [:]
        let eligible = eligible(reserving: reserved)
        let selectedMood = variant == .expanded ? mood : nil
        let reference = referenceTrackID.flatMap { analyses[$0] }
        let referenceCandidate = referenceTrackID.flatMap { id in candidates.first { $0.id == id } }
        var referenceTaste = MusicTaste()
        if variant == .expanded, let reference {
            referenceTaste.observe(reference.acousticDescriptors + (reference.tags ?? []), reward: 4, currentSession: false)
        }
        var moodMatches: [String: Double] = [:]
        if let selectedMood {
            for candidate in eligible where !reserved.contains(candidate.id) {
                if let score = Self.moodAdjustment(selectedMood, candidate: candidate,
                    analysis: analyses[candidate.id], thresholds: moodThresholds) {
                    moodMatches[candidate.id] = score
                }
            }
        }
        for candidate in eligible {
            var parts: [String: Double] = [:]
            if let activity = customization.activity, candidate.hasAnalyzedVibe {
                parts["Activity · " + activity.rawValue] = activityAdjustment(for: candidate)
            }
            if let referenceCandidate, referenceCandidate.hasAnalyzedVibe, candidate.hasAnalyzedVibe {
                parts["Reference audio"] = 0.26 * (1 - Similarity.vibeDistance(
                    referenceCandidate.vibe, candidate.vibe, duration: candidate.duration))
            }
            if let mood = selectedMood, !moodMatches.isEmpty {
                parts["Mood · " + mood.rawValue] = moodMatches[candidate.id]
            }
            if variant != .legacy, let analysis = analyses[candidate.id] {
                if let reference, !analysis.embedding.isEmpty, reference.embedding.count == analysis.embedding.count {
                    parts["Reference MERT"] = Double(Vectors.dot(reference.embedding, analysis.embedding)) * 0.8
                }
                if variant == .expanded, reference != nil {
                    let features = referenceTaste.contributions(analysis.acousticDescriptors + (analysis.tags ?? []))
                    if !features.isEmpty {
                        parts["Reference music features"] = features.values.reduce(0, +) / Double(features.count) * 0.35
                    }
                    if let left = reference?.lyricEmbedding, let right = analysis.lyricEmbedding {
                        parts["Reference lyrics"] = Double(Vectors.dot(left, right)) * 0.18
                    }
                }
                let filtered = source.map { omitted in
                    (analysis.acousticDescriptors + (analysis.tags ?? [])).filter { !omitted.contains($0) }
                }
                let hasFeatures = variant == .expanded && (analysis.lyricEmbedding?.isEmpty == false ||
                    (filtered.map { !$0.isEmpty } ?? (analysis.descriptorCount > 0)))
                if !analysis.embedding.isEmpty || hasFeatures {
                    var evidence = evidenceCache[candidate.id] ?? Taste.evidence(for: analysis, id: candidate.id,
                        profile: profile, includeDescriptors: variant == .expanded)
                    if variant == .expanded, let filtered {
                        evidence.features = profile.musicTaste.contributions(filtered)
                    }
                    parts.merge(Taste.rankingComponents(evidence, candidate: candidate, vibe: vibe,
                        profile: profile, now: now, includeDescriptors: variant == .expanded), uniquingKeysWith: +)
                    evidenceByID[candidate.id] = evidence
                }
            }
            if !parts.isEmpty {
                components[candidate.id] = parts
                adjustment[candidate.id] = parts.sorted { $0.key < $1.key }.reduce(0) { $0 + $1.value }
            }
        }
        var selected: [IntelligenceRankItem] = []
        _ = Flow.nextTracks(from: eligible, vibe: vibe, previousTrackID: previous,
            recentTrackIDs: recent, reservedTrackIDs: reserved, previousUpcoming: upcoming, seed: seed,
            personalization: adjustment, embeddings: variant == .legacy ? [:] : analyses.mapValues(\.embedding),
            useModeAudioTarget: moodMatches.isEmpty && customization.activity == nil,
            allowUnfamiliarCandidates: vibe == .discover || vibe == .rediscover || referenceTrackID != nil || customization.language != nil) {
                id, score, base in
                let parts = (components[id] ?? [:]).merging(base) { first, second in first + second }
                selected.append(IntelligenceRankItem(trackID: id, score: score, contributions: parts,
                    completion: evidenceByID[id]?.completion, skip: evidenceByID[id]?.skip))
            }
        return selected
    }

    private func holdout(sources: [IntelligenceFeatureSource]) -> [String: [String: IntelligenceHoldout]] {
        let ordered = events.sorted { $0.timestamp < $1.timestamp }
        guard ordered.count >= 24 else { return [:] }
        let cutoff = ordered.count * 4 / 5
        let windowSize = max(5, (ordered.count - cutoff + 5) / 6)
        let variants: [(String, Variant, IntelligenceFeatureSource?)] =
            [("legacy", .legacy, nil), ("mert", .mert, nil), ("expanded", .expanded, nil)]
            + sources.map { ($0.resultKey, .expanded, $0) }
        var totals: [Mode: [String: (recall: Double, ndcg: Double)]] = [:]
        var relevantTracks = Set<String>()
        var interactions = 0
        var windows = 0
        for start in stride(from: cutoff, to: ordered.count, by: windowSize) {
            let first = ordered[start]
            let date = min(first.startedAt ?? first.timestamp, first.timestamp) - 0.001
            let prefix = ordered[..<start].filter { $0.timestamp <= date }
            let suffix = ordered[start..<min(ordered.count, start + windowSize)]
            let prior = prefix.last?.filename
            let history = Dictionary(grouping: prefix, by: \.filename)
            let available = candidates.filter { candidate in
                history[candidate.id] != nil || candidate.availableSince.map { $0 <= date } != false
            }
            let known = Set(available.map(\.id))
            let relevant = Set(suffix.filter {
                known.contains($0.filename) && $0.filename != prior && Taste.reward($0) >= 0.5
            }.map(\.filename))
            guard !relevant.isEmpty, !prefix.isEmpty else { continue }
            windows += 1
            interactions += suffix.count
            relevantTracks.formUnion(relevant)
            let changes = favoriteChanges.filter { $0.timestamp <= date }
            var observations: [String: (time: Double, favorite: Bool)] = [:]
            for event in prefix {
                guard let favorite = event.favorited else { continue }
                let time = event.startedAt ?? event.timestamp
                if observations[event.filename].map({ $0.time <= time }) ?? true {
                    observations[event.filename] = (time, favorite)
                }
            }
            for change in changes {
                if observations[change.filename].map({ $0.time <= change.timestamp }) ?? true {
                    observations[change.filename] = (change.timestamp, change.added)
                }
            }
            let favorites = Set(observations.filter { $0.value.favorite }.keys)
            let historicalCandidates = available.map { candidate -> Candidate in
                let events = history[candidate.id] ?? []
                let reward = events.reduce(0) { $0 + Taste.reward($1) }
                let taste = max(0, min(1, 0.55 + 0.35 * reward / Double(events.count + 2)))
                let listened = events.reduce(0) { $0 + $1.listenedSeconds }
                let completions = events.filter { $0.reason == .completed || $0.engagement >= 0.85 }.count
                let isFavorite = favorites.contains(candidate.id)
                let isUnheard = completions == 0 && listened < min(30, candidate.duration > 0 ? candidate.duration / 2 : 30)
                let last = events.last?.timestamp
                let rediscover = !isUnheard && (last.map { date - $0 >= 14 * 86_400 } ?? false) &&
                    (isFavorite || (completions >= 2 && completions * 2 >= events.count) ||
                     events.filter { $0.manuallySelected == true }.count >= 3)
                return Candidate(id: candidate.id, artist: candidate.artist, duration: candidate.duration,
                    taste: taste, isUnheard: isUnheard, lastPlayedAt: last, vibe: candidate.vibe,
                    hasAnalyzedVibe: candidate.hasAnalyzedVibe, isFavorite: isFavorite,
                    equivalentPlays: events.reduce(0) { $0 + $1.engagement }, isRediscovery: rediscover)
            }
            let learned = Taste.fit(events: prefix, analyses: analyses, favorites: favorites,
                previous: prior, now: date, hour: first.hour, weekday: first.weekday, favoriteChanges: changes)
            let evidenceCache = Dictionary(historicalCandidates.compactMap { candidate
                -> (String, Taste.Evidence)? in
                guard let analysis = analyses[candidate.id] else { return nil }
                return (candidate.id, Taste.evidence(for: analysis, id: candidate.id, profile: learned))
            }, uniquingKeysWith: { first, _ in first })
            let recentTracks = prefix.suffix(40).map(\.filename)
            for mode in Mode.allCases {
                let replay = Ranking(candidates: historicalCandidates, profile: learned, analyses: analyses,
                    vibe: mode, now: date, previous: prior, recent: recentTracks,
                    reserved: Set(prior.map { [$0] } ?? []), upcoming: [], seed: seed ^ UInt64(start))
                for (name, variant, source) in variants {
                    let ranked = replay.rank(variant, omitting: source, evidenceCache: evidenceCache)
                    let metrics = Taste.metrics(ranked: ranked.map(\.trackID), relevant: relevant, k: 10)
                    let previous = totals[mode]?[name] ?? (0, 0)
                    totals[mode, default: [:]][name] = (previous.recall + metrics.recall, previous.ndcg + metrics.ndcg)
                }
            }
        }
        guard windows > 0 else { return [:] }
        return Dictionary(uniqueKeysWithValues: totals.map { mode, scores in
            (mode.rawValue, scores.mapValues {
                IntelligenceHoldout(recallAt10: $0.recall / Double(windows), ndcgAt10: $0.ndcg / Double(windows),
                    relevantTracks: relevantTracks.count, holdoutInteractions: interactions, windows: windows)
            })
        })
    }

    package func comparison() -> IntelligenceRankComparison {
        var comparisonContext = self
        comparisonContext.mood = nil
        let outputs = comparisonContext.rank(.expanded)
        let candidateAnalyses = candidates.compactMap { analyses[$0.id] }
        let sourceCounts = IntelligenceFeatureSource.allCases.map { source in
            (source, candidateAnalyses.filter {
                ($0.acousticDescriptors + ($0.tags ?? [])).contains(where: source.contains)
            }.count)
        }
        let evaluations = holdout(sources: sourceCounts.filter { $0.1 > 0 }.map { $0.0 })
        let baseline = evaluations.mapValues { $0.filter { !$0.key.hasPrefix("without_") } }
        let ablations = evaluations.mapValues { $0.filter { $0.key.hasPrefix("without_") } }
        var diversity: [String: [String: Double]] = [:]
        let byID = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let recentIDs = Set(recent.suffix(40))
        for mode in Mode.allCases {
            let ranked = mode == vibe ? outputs : Ranking(candidates: candidates, profile: profile,
                analyses: analyses, vibe: mode, now: now, previous: previous, recent: recent,
                reserved: reserved, upcoming: upcoming, seed: seed).rank(.expanded)
            let chosen = ranked.compactMap { byID[$0.trackID] }
            let count = Double(max(1, chosen.count))
            diversity[mode.rawValue] = [
                "uniqueArtistShare": Double(Set(chosen.map { $0.artist.isEmpty ? $0.id : $0.artist.lowercased() }).count) / count,
                "recentTrackShare": Double(chosen.filter { recentIDs.contains($0.id) }.count) / count,
                "unheardShare": Double(chosen.filter(\.isUnheard).count) / count,
                "favoriteShare": Double(chosen.filter(\.isFavorite).count) / count,
                "rediscoveryShare": Double(chosen.filter(\.isRediscovery).count) / count
            ]
        }
        let counts = outputs.flatMap { $0.contributions.filter { abs($0.value) > 1e-8 }.map(\.key) }
        return IntelligenceRankComparison(seed: seed, candidates: candidates.count, vibe: vibe.title,
            legacy: comparisonContext.rank(.legacy), mert: comparisonContext.rank(.mert),
            expanded: outputs, holdout: baseline[vibe.rawValue],
            mertCandidates: candidateAnalyses.filter { !$0.embedding.isEmpty }.count,
            featureCandidates: candidateAnalyses.filter { $0.descriptorCount > 0 || $0.lyricEmbedding?.isEmpty == false }.count,
            contributionCounts: Dictionary(grouping: counts, by: { $0 }).mapValues(\.count),
            holdoutByVibe: baseline, diversityByVibe: diversity,
            featureAblationByVibe: ablations, featureCandidatesBySource: Dictionary(uniqueKeysWithValues:
                sourceCounts.map { ($0.0.rawValue, $0.1) }),
            featureAblationScope: "Retrospective replay with the current audio index and preferences learned only before each evaluation window.",
            baselineDescription: "Current Pulse queue rules without Intelligence features. Comparison queues share the mode and omit mood customization.",
            customized: mood == nil ? nil : rank(.expanded))
    }
}

/// ITU-R BS.1770-5 integrated programme loudness for mono or stereo PCM.
/// K weights operate at the decoded sample rate, before any mono downmix.
/// Accumulated 100 ms energy blocks and filter delays survive a checkpoint.
