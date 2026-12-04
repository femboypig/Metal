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

/// A bounded mixture of taste clusters with separate recent, contextual and
/// negative evidence. The encoder stays frozen. Clusters are fitted from
/// observed interactions each time a station batch is generated.
package enum Taste {
    package struct Evidence {
        package var preference = 0.0
        package var recent = 0.0
        package var context = 0.0
        package var avoidance = 0.0
        package var fragment = 0.0
        package var session = 0.0
        package var features: [String: Double] = [:]
        package var semantic = 0.0
        package var completion = 0.5
        package var skip = 0.5
    }

    package struct Cluster {
        package var center: [Float]
        package var weight: Float
    }

    package struct BehaviorHead {
        private var weights: [Float] = []
        private var bias: Float = 0
        private var temporal = SIMD4<Float>.zero
        private var positive = 0
        private var negative = 0
        package var trainingCounts: [String: Int] { ["positive": positive, "negative": negative] }

        private static func context(hour: Int, weekday: Int) -> SIMD4<Float> {
            let daily = 2 * Float.pi * Float(hour) / 24
            let weekly = 2 * Float.pi * Float(weekday - 1) / 7
            return SIMD4(sin(daily), cos(daily), sin(weekly), cos(weekly))
        }

        private func probability(vector: [Float], context: SIMD4<Float>) -> Float {
            let time = temporal * context
            let logit = Vectors.dot(weights, vector) + bias + time.x + time.y + time.z + time.w
            return 1 / (1 + exp(-min(12, max(-12, logit))))
        }

        package mutating func observe(_ vector: [Float], hour: Int, weekday: Int, target: Bool, weight: Double) {
            guard !vector.isEmpty else { return }
            if weights.isEmpty { weights = Array(repeating: 0, count: vector.count) }
            guard weights.count == vector.count else { return }
            let context = Self.context(hour: hour, weekday: weekday)
            let error = (target ? Float(1) : 0) - probability(vector: vector, context: context)
            let step = 0.08 * Float(weight) * error
            for index in weights.indices {
                weights[index] = weights[index] * 0.999 + step * vector[index]
            }
            temporal = temporal * 0.999 + context * (step * 0.45)
            bias += step * 0.35
            if target { positive += 1 } else { negative += 1 }
        }

        package func estimate(_ vector: [Float], hour: Int, weekday: Int) -> Double? {
            guard positive >= 4, negative >= 4, positive + negative >= 16,
                  !vector.isEmpty, vector.count == weights.count else { return nil }
            return Double(probability(vector: vector, context: Self.context(hour: hour, weekday: weekday)))
        }
    }

    package struct Profile {
        package var longTerm: [Cluster] = []
        package var recent: [Cluster] = []
        package var context: [Cluster] = []
        package var negative: [Cluster] = []
        package var fragments: [Cluster] = []
        package var fragmentQueries: [(signature: Data, weight: Float)] = []
        package var semantic: [Cluster] = []
        package var semanticNegative: [Cluster] = []
        package var session: [Cluster] = []
        package var musicTaste = MusicTaste()
        package var sessionEvents = 0
        package var transitions: [String: Double] = [:]
        package var completion: [String: Double] = [:]
        package var skip: [String: Double] = [:]
        package var noveltyAcceptance = 0.5
        package var completionHead = BehaviorHead()
        package var skipHead = BehaviorHead()
        package var hour = 0
        package var weekday = 1
    }

    private static func learn(_ vector: [Float], weight: Double, clusters: inout [Cluster]) {
        guard !vector.isEmpty, weight > 0.025 else { return }
        let weight = Float(weight)
        let affinities = clusters.map { Vectors.dot($0.center, vector) }
        let evidence = clusters.reduce(Float(0)) { $0 + $1.weight }
        let capacity = min(12, max(3, 2 + Int(sqrt(evidence))))
        if let index = affinities.indices.max(by: { affinities[$0] < affinities[$1] }),
           affinities[index] >= 0.76 || clusters.count >= capacity {
            let cluster = clusters[index]
            let share = weight / (cluster.weight + weight)
            clusters[index] = Cluster(center: Vectors.unit(zip(cluster.center, vector).map {
                $0.0 * (1 - share) + $0.1 * share
            }), weight: min(12, cluster.weight + weight))
        } else {
            clusters.append(Cluster(center: vector, weight: weight))
        }
    }

    package static func reward(_ event: ListeningSessionEvent) -> Double {
        if event.reason == .failure || event.reason == .sleepTimer || event.reason == .interruption { return 0 }
        if event.isRejection { return event.reward }
        let manual = event.manuallySelected == true && event.engagement >= 0.35 ? 0.18 : 0
        return event.reward * 0.75 + manual + (event.favorited == true ? 0.65 : 0)
    }

    package static func fit(events: [ListeningSessionEvent], analyses: [String: Analysis],
        favorites: Set<String>, previous: String?, now: Double, hour: Int, weekday: Int,
        favoriteChanges: [ListeningFavoriteChange] = []) -> Profile {
        var profile = Profile()
        profile.hour = hour
        profile.weekday = weekday
        var completion: [String: (Double, Double)] = [:]
        var skips: [String: (Double, Double)] = [:]
        var seen = Set<String>()
        var novelty = (total: 0.0, success: 0.0)
        var prior: ListeningSessionEvent?
        var sessionStart = now
        var nextStart = now
        for event in events.reversed() where event.timestamp <= now {
            guard nextStart - event.timestamp <= 25 * 60, event.reason != .interruption else { break }
            let start = event.startedAt ?? event.timestamp
            sessionStart = start
            nextStart = start
            profile.sessionEvents += 1
        }
        for event in events.suffix(1000) where event.timestamp <= now {
            defer { prior = event; seen.insert(event.filename) }
            let age = max(0, now - event.timestamp) / 86_400
            let long = exp(-age / 75)
            let measurable = event.reason != .interruption && event.reason != .sleepTimer && event.reason != .failure
            let repeatPlay = measurable && prior?.filename == event.filename
                && event.manuallySelected == true && event.engagement >= 0.5
            let signal = reward(event) + (repeatPlay ? 0.16 : 0)
            if measurable && (signal != 0 || event.engagement >= 0.35) {
                let id = event.filename
                let complete = completion[id] ?? (0, 0)
                completion[id] = (complete.0 + long * event.engagement, complete.1 + long)
                let skip = skips[id] ?? (0, 0)
                skips[id] = (skip.0 + (event.isRejection ? long : 0), skip.1 + long)
                if event.source == .pulseVibe, !seen.contains(id) {
                    novelty.total += long
                    if signal > 0 { novelty.success += long }
                }
            }
            if let prior, prior.filename == previous, signal > 0,
               (event.startedAt ?? event.timestamp) >= prior.timestamp - 5,
               (event.startedAt ?? event.timestamp) - prior.timestamp < 900 {
                profile.transitions[event.filename, default: 0] += signal * long
            }
            guard let analysis = analyses[event.filename] else { continue }
            let vector = analysis.embedding
            let inSession = event.timestamp >= sessionStart
            if let text = analysis.lyricEmbedding {
                if signal > 0 { learn(text, weight: signal * long, clusters: &profile.semantic) }
                else if signal < 0 { learn(text, weight: -signal * long, clusters: &profile.semanticNegative) }
            }
            profile.musicTaste.observe(analysis.acousticDescriptors + (analysis.tags ?? []),
                reward: signal * long, currentSession: inSession)
            if signal > 0 && inSession {
                learn(vector, weight: signal * exp(-max(0, now - event.timestamp) / 2700), clusters: &profile.session)
            }
            if measurable && (event.isRejection || event.engagement >= 0.35) {
                profile.completionHead.observe(vector, hour: event.hour, weekday: event.weekday,
                    target: event.engagement >= 0.8, weight: long)
                profile.skipHead.observe(vector, hour: event.hour, weekday: event.weekday,
                    target: event.isRejection, weight: long)
            }
            if signal < 0 {
                learn(vector, weight: -signal * exp(-age / 22), clusters: &profile.negative)
            } else if signal > 0 {
                let hourDifference = abs(hour - event.hour)
                let proximity = max(0, 1 - Double(min(hourDifference, 24 - hourDifference)) / 6)
                let dayWeight = weekday == event.weekday ? 1.0 : 0.55
                learn(vector, weight: signal * long, clusters: &profile.longTerm)
                learn(vector, weight: signal * exp(-age / 4), clusters: &profile.recent)
                learn(vector, weight: signal * long * proximity * dayWeight, clusters: &profile.context)
            }
            for replay in event.replayedRanges ?? [] where measurable && signal >= 0 && replay.end - replay.start >= 1 {
                for segment in analysis.segments {
                    let overlap = min(segment.end, replay.end) - max(segment.start, replay.start)
                    if overlap >= 1 {
                        learn(segment.embedding, weight: min(1, overlap / 3) * long, clusters: &profile.fragments)
                    }
                }
            }
        }
        var lastFavoriteChange: [String: ListeningFavoriteChange] = [:]
        for change in favoriteChanges where change.timestamp <= now {
            lastFavoriteChange[change.filename] = change
        }
        for change in lastFavoriteChange.values.sorted(by: { $0.filename < $1.filename })
            where !change.added && !favorites.contains(change.filename) {
            if let analysis = analyses[change.filename] {
                let age = max(0, now - change.timestamp) / 86_400
                learn(analysis.embedding, weight: 0.22 * exp(-age / 12), clusters: &profile.negative)
            }
        }
        for id in favorites.sorted() {
            if let analysis = analyses[id] {
                learn(analysis.embedding, weight: 1.3, clusters: &profile.longTerm)
                profile.musicTaste.observe(analysis.acousticDescriptors + (analysis.tags ?? []),
                    reward: 0.8, currentSession: false)
            }
        }
        if !profile.fragments.isEmpty, let projection = FragmentRetrieval.matrix {
            profile.fragmentQueries = profile.fragments.compactMap { cluster in
                FragmentRetrieval.signature(cluster.center, matrix: projection).map { ($0, cluster.weight) }
            }
        }
        profile.completion = completion.mapValues { ($0.0 + 1) / ($0.1 + 2) }
        profile.skip = skips.mapValues { ($0.0 + 0.5) / ($0.1 + 2) }
        profile.noveltyAcceptance = (novelty.success + 2) / (novelty.total + 4)
        return profile
    }

    package static func evidence(for analysis: Analysis?, id: String, profile: Profile, includeDescriptors: Bool = true) -> Evidence {
        func affinity(_ vector: [Float], _ clusters: [Cluster]) -> Double {
            clusters.map { cluster in
                Double(max(0, (Vectors.dot(vector, cluster.center) - 0.45) / 0.55))
                    * Double(min(1, cluster.weight / 1.1))
            }.max() ?? 0
        }
        var evidence = Evidence()
        evidence.completion = profile.completion[id] ?? 0.5
        evidence.skip = profile.skip[id] ?? 0.25
        if let analysis {
            if let predicted = profile.completionHead.estimate(analysis.embedding, hour: profile.hour, weekday: profile.weekday) {
                evidence.completion = profile.completion[id].map { $0 * 0.60 + predicted * 0.40 } ?? predicted
            }
            if let predicted = profile.skipHead.estimate(analysis.embedding, hour: profile.hour, weekday: profile.weekday) {
                evidence.skip = profile.skip[id].map { $0 * 0.60 + predicted * 0.40 } ?? predicted
            }
            evidence.preference = affinity(analysis.embedding, profile.longTerm)
            evidence.session = affinity(analysis.embedding, profile.session)
            if includeDescriptors, let text = analysis.lyricEmbedding {
                evidence.semantic = affinity(text, profile.semantic) - 0.75 * affinity(text, profile.semanticNegative)
            }
            if includeDescriptors {
                evidence.features = profile.musicTaste.contributions(analysis.acousticDescriptors + (analysis.tags ?? []))
            }
            evidence.recent = affinity(analysis.embedding, profile.recent)
            evidence.context = affinity(analysis.embedding, profile.context)
            evidence.avoidance = affinity(analysis.embedding, profile.negative)
            if !profile.fragments.isEmpty {
                if !analysis.segments.isEmpty {
                    evidence.fragment = analysis.segments.map { affinity($0.embedding, profile.fragments) }.max() ?? 0
                } else if let anchors = analysis.fragmentAnchors, !anchors.isEmpty, !profile.fragmentQueries.isEmpty {
                    evidence.fragment = anchors.map { anchor in
                        profile.fragmentQueries.map { query in
                            let similarity = FragmentRetrieval.cosine(anchor.signature, query.signature)
                            return max(0, (similarity - 0.45) / 0.55) * Double(min(1, query.weight / 1.1))
                        }.max() ?? 0
                    }.max() ?? 0
                } else {
                    evidence.fragment = affinity(analysis.embedding, profile.fragments) * 0.6
                }
            }
        }
        return evidence
    }

    package static func rankingAdjustment(_ evidence: Evidence, candidate: Candidate, vibe: Mode,
        profile: Profile, now: Double) -> Double {
        rankingComponents(evidence, candidate: candidate, vibe: vibe, profile: profile, now: now,
            includeDescriptors: true).sorted { $0.key < $1.key }.reduce(0) { $0 + $1.value }
    }

    package static func rankingComponents(_ evidence: Evidence, candidate: Candidate, vibe: Mode,
        profile: Profile, now: Double, includeDescriptors: Bool) -> [String: Double] {
        var parts = [
            "MERT long-term": evidence.preference * 0.31,
            "Loved fragments": evidence.fragment * 0.22,
            "MERT avoidance": -evidence.avoidance * 0.42,
            "Completion estimate": (evidence.completion - 0.5) * 0.28,
            "Skip estimate": -evidence.skip * 0.18
        ]
        switch vibe {
        case .forYou:
            parts["MERT recent"] = evidence.recent * 0.23
            parts["Time context"] = evidence.context * 0.21
            parts["Session"] = evidence.session * 0.12
            parts["Learned transition"] = min(0.15, profile.transitions[candidate.id, default: 0] * 0.05)
        case .discover:
            let familiarity = candidate.isUnheard ? 0 : min(1, max(0.22, candidate.equivalentPlays / 3))
            parts["Novelty"] = (1 - familiarity) * (0.22 + profile.noveltyAcceptance * 0.30)
            parts["MERT recent"] = evidence.recent * 0.12
            parts["Exploration"] = candidate.isUnheard ? max(0, 0.25 - abs(evidence.preference - 0.5) * 0.4) : 0
        case .favorites:
            parts["Manual favorite"] = candidate.isFavorite ? 0.45 : 0
            parts["Completion preference"] = evidence.completion * 0.22
            parts["MERT recent"] = evidence.recent * 0.10
        case .rediscover:
            let days = candidate.lastPlayedAt.map { max(0, now - $0) / 86_400 } ?? 0
            parts["Rediscovery"] = min(1, days / 35) * max(0, candidate.taste - 0.35) * 0.67
            parts["MERT recent"] = evidence.recent * 0.18
            parts["Prior familiarity"] = candidate.isUnheard ? -0.25 : 0
        }
        if includeDescriptors {
            parts["Lyric semantics"] = evidence.semantic * 0.07
            let weights: [String: Double] = ["mood": 0.05, "genre": 0.05, "instrument": 0.04,
                "acoustic": 0.06, "vocal": 0.035, "rhythm": 0.04, "harmony": 0.03, "structure": 0.02,
                "session_descriptors": vibe == .forYou ? 0.06 : 0.02]
            for (group, weight) in weights {
                if let score = evidence.features[group] { parts["DSP/tag " + group] = score * weight }
            }
        }
        return parts
    }

    /// Chronological holdout. The caller supplies the catalog that existed at
    /// the split. Recent exclusions and available embeddings match live ranking.
    package static func evaluate(candidates: [Candidate], analyses: [String: Analysis],
        events: [ListeningSessionEvent], splitAt: Double, vibe: Mode, k: Int)
        -> (recall: Double, ndcg: Double)? {
        let training = events.filter { $0.timestamp < splitAt }
        let known = Set(candidates.map(\.id))
        let holdout = events.filter { $0.timestamp >= splitAt && known.contains($0.filename) }
        let relevant = Set(holdout.filter { reward($0) >= 0.5 }.map(\.filename))
        guard let first = holdout.first, !relevant.isEmpty, k > 0 else { return nil }
        let previous = training.last?.filename
        let profile = fit(events: training, analyses: analyses, favorites: [], previous: previous,
            now: splitAt, hour: first.hour, weekday: first.weekday)
        let scores = Dictionary(candidates.map { candidate in
            let evidence = evidence(for: analyses[candidate.id], id: candidate.id, profile: profile)
            return (candidate.id, rankingAdjustment(evidence, candidate: candidate, vibe: vibe,
                profile: profile, now: splitAt))
        }, uniquingKeysWith: { left, _ in left })
        let ranked = Flow.nextTracks(from: candidates, vibe: vibe, previousTrackID: previous,
            recentTrackIDs: Array(training.suffix(8).map(\.filename)), reservedTrackIDs: Set(previous.map { [$0] } ?? []),
            seed: 0, limit: k, personalization: scores, embeddings: analyses.mapValues(\.embedding))
        return metrics(ranked: ranked, relevant: relevant, k: k)
    }

    package static func metrics(ranked: [String], relevant: Set<String>, k: Int) -> (recall: Double, ndcg: Double) {
        guard !relevant.isEmpty, k > 0 else { return (0, 0) }
        var seen = Set<String>()
        let hits = ranked.prefix(k).enumerated().filter {
            relevant.contains($0.element) && seen.insert($0.element).inserted
        }
        let gain = hits.reduce(0.0) { $0 + 1 / log2(Double($1.offset + 2)) }
        let ideal = (0..<min(k, relevant.count)).reduce(0.0) { $0 + 1 / log2(Double($1 + 2)) }
        return (Double(hits.count) / Double(relevant.count), gain / ideal)
    }
}
