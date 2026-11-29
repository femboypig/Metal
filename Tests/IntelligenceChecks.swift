import Foundation

@main
enum IntelligenceChecks {
    static func main() throws {
        let waveform = IntelligenceAudio.normalizedWaveform([1, 2, 3, 4])
        precondition(abs(waveform.reduce(0, +)) < 0.0001)
        precondition(abs(waveform.reduce(0) { $0 + $1 * $1 } / 4 - 1) < 0.0001)
        precondition(IntelligenceAudio.windows(duration: 1.2) == [0])
        let windows = IntelligenceAudio.windows(duration: 183)
        precondition(windows.count == 8 && windows.last == 180)
        let tone = (0..<4096).map { Float(sin(2 * Double.pi * 750 * Double($0) / 24_000)) }
        let spectrum = IntelligenceSpectrum.measure(tone)!
        precondition(abs(spectrum.centroidHz - 750) < 10)
        precondition(spectrum.bandEnergyFractions[4] > 0.98)
        precondition(IntelligenceSpectrum.measure(Array(repeating: 0, count: 4096)) == nil)
        let now = 1_700_000_000.0
        func event(_ id: String, days: Double, hour: Int = 10, reason: ListeningEndReason = .completed,
            seconds: Double = 95) -> ListeningSessionEvent {
            ListeningSessionEvent(filename: id, timestamp: now - days * 86_400, hour: hour, weekday: 1,
                listenedSeconds: seconds, progress: 1, skipped: reason == .next,
                source: .pulseVibe, reason: reason, duration: 100, manuallySelected: true)
        }
        func analysis(_ vector: [Float], fragment: [Float]? = nil) -> IntelligenceAnalysis {
            IntelligenceAnalysis(revision: IntelligenceAnalysis.revision, size: 1, modified: Date(),
                embedding: vector, segments: fragment.map {
                    [IntelligenceSegment(start: 6, end: 9, embedding: $0, rmsDBFS: -15,
                        peakDBFS: -3, zeroCrossingRate: 0.03, crestFactorDB: 12)]
                } ?? [])
        }
        var coverage = ListeningCoverage()
        coverage.record(from: 0, to: 25)
        coverage.record(from: 65, to: 75)
        coverage.record(from: 7, to: 20)
        precondition(coverage.uniqueSeconds == 35)
        var first = event("a", days: 10, hour: 23)
        first.replayedRanges = [ListeningRange(start: 6, end: 9)]
        let second = event("b", days: 1)
        let rejected = event("c", days: 0.1, reason: .next, seconds: 7)
        let technical = event("d", days: 0.01, reason: .interruption, seconds: 15)
        let catalog = ["a": analysis([1, 0, 0], fragment: [0, 1, 0]), "b": analysis([0, 1, 0]),
            "c": analysis([0, 0, 1]), "d": analysis([0, 0, 1])]
        let profile = MetalIntelligence.fit(events: [first, second, rejected, technical], analyses: catalog,
            favorites: [], previous: "b", now: now, hour: 10, weekday: 1)
        precondition(profile.longTerm.count == 2 && profile.negative.count == 1)
        precondition(MetalIntelligence.reward(technical) == 0)
        precondition(MetalIntelligence.reward(rejected) < 0)
        precondition(profile.skip["c"]! > profile.skip["b"]!)
        let a = MetalIntelligence.evidence(for: catalog["a"], id: "a", profile: profile)
        let b = MetalIntelligence.evidence(for: catalog["b"], id: "b", profile: profile)
        let c = MetalIntelligence.evidence(for: catalog["c"], id: "c", profile: profile)
        precondition(a.preference > 0 && b.preference > 0 && c.preference == 0)
        precondition(b.context > a.context && b.recent > a.recent && c.avoidance > 0)
        precondition(a.fragment > 0)
        var learner = MetalIntelligence.BehaviorHead()
        precondition(learner.estimate([1, 0, 0], hour: 10, weekday: 1) == nil)
        for _ in 0..<20 {
            learner.observe([1, 0, 0], hour: 10, weekday: 1, target: true, weight: 1)
            learner.observe([0, 0, 1], hour: 10, weekday: 1, target: false, weight: 1)
        }
        precondition(learner.estimate([1, 0, 0], hour: 10, weekday: 1)!
            > learner.estimate([0, 0, 1], hour: 10, weekday: 1)!)
        let encoded = try PropertyListEncoder().encode(catalog["a"]!)
        let decoded = try PropertyListDecoder().decode(IntelligenceAnalysis.self, from: encoded)
        precondition(decoded.embedding == [1, 0, 0] && decoded.segments.first?.start == 6)
        let history = try JSONEncoder().encode([first, second])
        let restored = try JSONDecoder().decode([ListeningSessionEvent].self, from: history)
        precondition(restored.first?.replayedRanges?.first?.end == 9)
        let metrics = MetalIntelligence.metrics(ranked: ["unrelated", "b", "a"], relevant: ["a", "b"], k: 2)
        precondition(metrics.recall == 0.5 && metrics.ndcg > 0 && metrics.ndcg < 1)
        let cold = MetalIntelligence.fit(events: [], analyses: catalog, favorites: [], previous: nil,
            now: now, hour: 10, weekday: 1)
        precondition(cold.longTerm.isEmpty && cold.noveltyAcceptance == 0.5)
        let audio = AudioVibeProfile(bpm: 110, energy: 0.5, brightness: 0.5, dynamics: 0.5)
        func candidate(_ id: String, unheard: Bool) -> DailyMixCandidate {
            DailyMixCandidate(id: id, artist: id, duration: 100, taste: 0.65,
                isUnheard: unheard, lastPlayedAt: unheard ? nil : now - 40 * 86_400, vibe: audio)
        }
        let candidates = [candidate("a", unheard: false), candidate("b", unheard: false),
            candidate("neighbor", unheard: true), candidate("unrelated", unheard: true)]
        let heldOutCatalog = catalog.merging(["neighbor": analysis([1, 0, 0]),
            "unrelated": analysis([0, 0, 1])]) { left, _ in left }
        let heldOut = [first, second, rejected, event("neighbor", days: 0)]
        let result = MetalIntelligence.evaluate(candidates: candidates, analyses: heldOutCatalog,
            events: heldOut, splitAt: now - 10, vibe: .discover, k: 1)
        precondition(result?.recall == 1 && result?.ndcg == 1)
        print("Metal Intelligence: audio input, clusters, contextual taste, rejection, replay segments, persistence and metrics passed")
    }
}
