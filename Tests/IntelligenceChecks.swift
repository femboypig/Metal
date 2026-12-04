import Foundation

private func expect(_ condition: @autoclosure () -> Bool, _ message: String = "",
    file: StaticString = #file, line: UInt = #line) {
    guard condition() else {
        let diagnostic = "\(file):\(line): Check failed. \(message)\n"
        FileHandle.standardError.write(Data(diagnostic.utf8))
        exit(1)
    }
}

@main
enum IntelligenceChecks {
    static func main() throws {
        let suite = "metal.match.checks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let match = Engine(defaults: defaults)
        expect(match.mode == .forYou && match.settings == Settings())
        match.select(.rediscover)
        match.configure(Settings(activity: .night, mood: .calm, language: .russian))
        let reopened = Engine(defaults: defaults)
        expect(reopened.mode == .rediscover)
        expect(reopened.settings == Settings(activity: .night, mood: .calm, language: .russian))
        expect(defaults.string(forKey: "Metal_PulseVibe") == "rediscover")
        let legacy = try JSONDecoder().decode(Settings.self, from: Data(#"{"activity":"Walk","language":"Russian"}"#.utf8))
        expect(legacy == Settings(activity: .walk, language: .russian))
        reopened.configure(Settings())
        reopened.select(.forYou)
        let reset = Engine(defaults: defaults)
        expect(reset.settings == Settings() && reset.mode == .forYou)

        let waveform = IntelligenceAudio.normalizedWaveform([1, 2, 3, 4])
        expect(abs(waveform.reduce(0, +)) < 0.0001)
        expect(abs(waveform.reduce(0) { $0 + $1 * $1 } / 4 - 1) < 0.0001)
        expect(IntelligenceAudio.windows(duration: 1.2) == [0])
        let windows = IntelligenceAudio.windows(duration: 183)
        expect(windows.count == 8 && windows.last == 180)
        let tone = (0..<4096).map { Float(sin(2 * Double.pi * 750 * Double($0) / 24_000)) }
        let spectrum = IntelligenceSpectrum.measure(tone)!
        expect(abs(spectrum.centroidHz - 750) < 10)
        expect(spectrum.bandEnergyFractions[4] > 0.98)
        expect(IntelligenceSpectrum.measure(Array(repeating: 0, count: 4096)) == nil)
        let now = 1_700_000_000.0
        func event(_ id: String, days: Double, hour: Int = 10, reason: ListeningEndReason = .completed,
            seconds: Double = 95) -> ListeningSessionEvent {
            ListeningSessionEvent(filename: id, timestamp: now - days * 86_400, hour: hour, weekday: 1,
                listenedSeconds: seconds, progress: 1, skipped: reason == .next,
                source: .pulseVibe, reason: reason, duration: 100, manuallySelected: true)
        }
        func analysis(_ vector: [Float], fragment: [Float]? = nil) -> Analysis {
            Analysis(revision: Analysis.revision, size: 1, modified: Date(),
                embedding: vector, segments: fragment.map {
                    [Segment(start: 6, end: 9, embedding: $0, rmsDBFS: -15,
                        peakDBFS: -3, zeroCrossingRate: 0.03, crestFactorDB: 12)]
                } ?? [])
        }
        var coverage = ListeningCoverage()
        coverage.record(from: 0, to: 25)
        coverage.record(from: 65, to: 75)
        coverage.record(from: 7, to: 20)
        expect(coverage.uniqueSeconds == 35)
        var first = event("a", days: 10, hour: 23)
        first.replayedRanges = [ListeningRange(start: 6, end: 9)]
        let second = event("b", days: 1)
        let rejected = event("c", days: 0.1, reason: .next, seconds: 7)
        let technical = event("d", days: 0.01, reason: .interruption, seconds: 15)
        let catalog = ["a": analysis([1, 0, 0], fragment: [0, 1, 0]), "b": analysis([0, 1, 0]),
            "c": analysis([0, 0, 1]), "d": analysis([0, 0, 1])]
        let profile = Taste.fit(events: [first, second, rejected, technical], analyses: catalog,
            favorites: [], previous: "b", now: now, hour: 10, weekday: 1)
        expect(profile.longTerm.count == 2 && profile.negative.count == 1)
        expect(Taste.reward(technical) == 0)
        expect(Taste.reward(rejected) < 0)
        expect(profile.skip["c"]! > profile.skip["b"]!)
        let a = Taste.evidence(for: catalog["a"], id: "a", profile: profile)
        let b = Taste.evidence(for: catalog["b"], id: "b", profile: profile)
        let c = Taste.evidence(for: catalog["c"], id: "c", profile: profile)
        expect(a.preference > 0 && b.preference > 0 && c.preference == 0)
        expect(b.context > a.context && b.recent > a.recent && c.avoidance > 0)
        expect(a.fragment > 0)
        var learner = Taste.BehaviorHead()
        expect(learner.estimate([1, 0, 0], hour: 10, weekday: 1) == nil)
        for _ in 0..<20 {
            learner.observe([1, 0, 0], hour: 10, weekday: 1, target: true, weight: 1)
            learner.observe([0, 0, 1], hour: 10, weekday: 1, target: false, weight: 1)
        }
        expect(learner.estimate([1, 0, 0], hour: 10, weekday: 1)!
            > learner.estimate([0, 0, 1], hour: 10, weekday: 1)!)
        let encoded = try PropertyListEncoder().encode(catalog["a"]!)
        let decoded = try PropertyListDecoder().decode(Analysis.self, from: encoded)
        expect(decoded.embedding == [1, 0, 0] && decoded.segments.first?.start == 6)
        expect(decoded.segments.first?.embedding == [0, 1, 0])
        let oldSegment = Data(#"{"start":6,"end":9,"embedding":[0,1,0],"rmsDBFS":-15,"peakDBFS":-3,"zeroCrossingRate":0.03,"crestFactorDB":12}"#.utf8)
        expect(try! JSONDecoder().decode(Segment.self, from: oldSegment).embedding == [0, 1, 0])
        let history = try JSONEncoder().encode([first, second])
        let restored = try JSONDecoder().decode([ListeningSessionEvent].self, from: history)
        expect(restored.first?.replayedRanges?.first?.end == 9)
        let metrics = Taste.metrics(ranked: ["unrelated", "b", "a"], relevant: ["a", "b"], k: 2)
        expect(metrics.recall == 0.5 && metrics.ndcg > 0 && metrics.ndcg < 1)
        let cold = Taste.fit(events: [], analyses: catalog, favorites: [], previous: nil,
            now: now, hour: 10, weekday: 1)
        expect(cold.longTerm.isEmpty && cold.noveltyAcceptance == 0.5)
        let audio = Features(bpm: 110, energy: 0.5, brightness: 0.5, dynamics: 0.5)
        func candidate(_ id: String, unheard: Bool) -> Candidate {
            Candidate(id: id, artist: id, duration: 100, taste: 0.65,
                isUnheard: unheard, lastPlayedAt: unheard ? nil : now - 40 * 86_400, vibe: audio,
                equivalentPlays: unheard ? 0 : 0.95)
        }
        let candidates = [candidate("a", unheard: false), candidate("b", unheard: false),
            candidate("neighbor", unheard: true), candidate("unrelated", unheard: true)]
        var heldOutCatalog = catalog.merging(["neighbor": analysis([1, 0, 0]),
            "unrelated": analysis([0, 0, 1])]) { left, _ in left }
        let level = MusicDescriptor(id: IntegratedLoudness.descriptorID, value: -12, source: IntegratedLoudness.source)
        heldOutCatalog["a"]?.survey = MusicSurvey(descriptors: [level])
        let heldOut = [first, second, rejected, event("neighbor", days: 0)]
        let result = Taste.evaluate(candidates: candidates, analyses: heldOutCatalog,
            events: heldOut, splitAt: now - 10, vibe: .discover, k: 1)
        expect(result?.recall == 1 && result?.ndcg == 1)
        heldOutCatalog["a"]?.tags = [
            .init(id: Mood.calm.descriptorID, value: 0.8, source: "MTG-Jamendo / MERT"),
            .init(id: "instrument---drummachine", value: 0.7, source: "MTG-Jamendo / MERT")
        ]
        let signature = Data([127] + Array(repeating: 0, count: FragmentRetrieval.dimensions - 1))
        var compressedFragment = analysis([0, 0, 1])
        compressedFragment.fragmentAnchors = [FragmentAnchor(start: 18, end: 21, signature: signature)]
        var queryProfile = profile
        queryProfile.fragmentQueries = [(signature, 1.1)]
        let compressedEvidence = Taste.evidence(for: compressedFragment.globalOnly,
            id: "compressed-fragment", profile: queryProfile)
        expect(compressedEvidence.fragment > 0.98 && compressedEvidence.preference == 0)
        var instruments = MusicTaste()
        let yamnet = MusicDescriptor(id: "instrument---synthesizer", value: 0.8, source: "YAMNet", confidence: 0.8)
        let probe = MusicDescriptor(id: yamnet.id, value: 0.8, source: "MERT probe", confidence: 0.8)
        instruments.observe([yamnet], reward: 2, currentSession: true)
        expect(instruments.contributions([yamnet])["instrument"] ?? 0 > 0)
        expect(instruments.contributions([probe]).isEmpty)
        let replayEvents = (0..<55).map { i in
            event(candidates[i % candidates.count].id, days: Double(55 - i) / 48)
        }
        let context = Ranking(candidates: candidates, profile: profile, analyses: heldOutCatalog,
            vibe: .discover, now: now, previous: "a", recent: [], reserved: [], upcoming: [], seed: 17, events: replayEvents)
        var customized = context
        customized.customization = Settings(activity: .walk, language: .russian)
        customized.languages = ["neighbor": .russian, "unrelated": .foreign]
        let selected = customized.rank(.expanded)
        expect(selected.map(\.trackID) == ["neighbor"])
        expect(selected.first?.contributions["Activity · Walk"] != nil)
        customized.customization.language = .wordless
        expect(customized.rank(.expanded).isEmpty)
        expect(Activity.night.adjustment(bpm: 75, energy: 0.26, brightness: 0.34, dynamics: 0.2) >
            Activity.night.adjustment(bpm: 145, energy: 0.95, brightness: 0.9, dynamics: 0.8))
        let matrixCandidates = TrackLanguage.allCases.flatMap { language in
            [false, true].map { unheard in
                Candidate(id: language.rawValue + (unheard ? "-new" : "-known"), artist: language.rawValue,
                    duration: 180, taste: 0.6, isUnheard: unheard, lastPlayedAt: unheard ? nil : now - 20 * 86_400,
                    vibe: .init(bpm: 120, energy: 0.55, brightness: 0.5, dynamics: 0.5),
                    isFavorite: !unheard, isRediscovery: !unheard, explicitMoodLabels: Mood.allCases.map(\.descriptorID))
            }
        }
        let matrixLanguages = Dictionary(uniqueKeysWithValues: TrackLanguage.allCases.flatMap { language in
            [(language.rawValue + "-new", language), (language.rawValue + "-known", language)]
        })
        let matrix = Engine(defaults: defaults)
        for mode in Mode.allCases {
            matrix.select(mode)
            for activity in Activity.allCases {
                for mood in Mood.allCases {
                    for language in TrackLanguage.allCases {
                        matrix.configure(Settings(activity: activity, mood: mood, language: language))
                        let request = matrix.prepare(candidates: matrixCandidates, analyses: [:], history: [],
                            favorites: [], favoriteChanges: [], previous: nil, recent: [], reserved: [],
                            upcoming: [], seed: 1, mode: nil, reference: nil, languages: matrixLanguages,
                            moodThresholds: [:], date: Date(timeIntervalSince1970: now))
                        let output = request().rank(.expanded)
                        expect(!output.isEmpty)
                        expect(output.allSatisfy {
                            matrixLanguages[$0.trackID] == language &&
                                $0.contributions["Activity · " + activity.rawValue] != nil &&
                                ($0.contributions["Mood · " + mood.rawValue] ?? 0) > 0
                        })
                        if mode != .forYou {
                            expect(output.map(\.trackID) == [language.rawValue + (mode == .discover ? "-new" : "-known")])
                        }
                    }
                }
            }
        }

        func rediscovery(_ id: String, days: Double, strong: Bool = false, unheard: Bool = false) -> Candidate {
            Candidate(id: id, artist: id, duration: 180, taste: 0.2, isUnheard: unheard,
                lastPlayedAt: now - days * 86_400,
                vibe: .init(bpm: 120, energy: 0.55, brightness: 0.5, dynamics: 0.5), isRediscovery: strong)
        }
        let preferred = rediscovery("preferred", days: 30, strong: true)
        let older = rediscovery("older", days: 10)
        let lapsed = rediscovery("lapsed", days: 4)
        let unheard = rediscovery("unheard", days: 30, unheard: true)
        let recent = rediscovery("recent", days: 1)
        var rejectedReturn = rediscovery("rejected", days: 26)
        rejectedReturn.recentRejection = 1
        let returnCandidates = [preferred, older, lapsed, unheard, recent, rejectedReturn]
        let unrestricted = Ranking(candidates: returnCandidates, profile: .init(), analyses: [:],
            vibe: .rediscover, now: now, recent: [], reserved: [], upcoming: [], seed: 1)
        expect(unrestricted.rank(.expanded).map(\.trackID) == ["preferred"])
        var russian = unrestricted
        russian.customization = Settings(language: .russian)
        russian.languages = ["preferred": .foreign, "older": .russian, "lapsed": .russian]
        expect(russian.rank(.expanded).map(\.trackID) == ["older"])
        let reservedReturn = Ranking(candidates: returnCandidates, profile: .init(), analyses: [:],
            vibe: .rediscover, now: now, recent: [], reserved: ["preferred", "older"], upcoming: [], seed: 1)
        expect(reservedReturn.rank(.expanded).map(\.trackID) == ["lapsed"])
        expect(Ranking.select([unheard, recent, rejectedReturn], mode: .rediscover, now: now).isEmpty)
        let anchored = Ranking(candidates: candidates, profile: .init(), analyses: heldOutCatalog,
            vibe: .forYou, now: now, previous: "a", recent: [], reserved: [], upcoming: [], seed: 17,
            referenceTrackID: "a")
        let matches = anchored.rank(.expanded)
        expect(!matches.map(\.trackID).contains("a"))
        expect(matches.first?.trackID == "neighbor")
        expect((matches.first?.contributions["Reference MERT"] ?? 0) > 0.75)
        let audit = context.comparison()
        let rolling = audit.holdout
        expect(rolling?.count == 3 && (rolling?["expanded"]?.windows ?? 0) > 1)
        expect(rolling?.values.allSatisfy { (0...1).contains($0.recallAt10) && (0...1).contains($0.ndcgAt10) } == true)
        expect(audit.holdoutByVibe?.count == 4 && audit.diversityByVibe?.count == 4)
        expect(audit.featureCandidatesBySource?["loudness"] == 1 && audit.featureCandidatesBySource?["truePeak"] == 0)
        expect(audit.featureCandidatesBySource?["moodTags"] == 1 && audit.featureCandidatesBySource?["mertInstrumentTags"] == 1)
        for mode in Mode.allCases {
            let baseline = audit.holdoutByVibe?[mode.rawValue]?["expanded"]
            let ablation = audit.featureAblationByVibe?[mode.rawValue]?["without_loudness"]
            expect(ablation != nil && baseline?.windows == ablation?.windows)
            expect(audit.featureAblationByVibe?[mode.rawValue]?["without_truePeak"] == nil)
            expect(audit.featureAblationByVibe?[mode.rawValue]?["without_moodTags"]?.windows == baseline?.windows)
            expect(audit.featureAblationByVibe?[mode.rawValue]?["without_mertInstrumentTags"]?.windows == baseline?.windows)
        }
        var levelProfile = profile
        levelProfile.musicTaste.observe([level], reward: 4, currentSession: false)
        let levelContext = Ranking(candidates: candidates, profile: levelProfile,
            analyses: heldOutCatalog, vibe: .forYou, now: now, previous: nil,
            recent: [], reserved: [], upcoming: [], seed: 17)
        let withLevel = levelContext.rank(.expanded).first { $0.trackID == "a" }
        let withoutLevel = levelContext.rank(.expanded, omitting: .loudness).first { $0.trackID == "a" }
        expect((withLevel?.contributions["DSP/tag acoustic"] ?? 0) > 0 && withoutLevel != nil)
        expect(withoutLevel?.contributions["DSP/tag acoustic"] == nil)
        var afterWindow = candidate("future import", unheard: true)
        afterWindow.availableSince = now + 86_400
        let auditedFuture = Ranking(candidates: candidates + [afterWindow], profile: profile,
            analyses: heldOutCatalog, vibe: .discover, now: now, previous: "a", recent: [], reserved: [],
            upcoming: [], seed: 17, events: replayEvents,
            favoriteChanges: [.init(filename: "a", timestamp: now + 86_400, added: true)]).comparison()
        for mode in Mode.allCases {
            for name in ["legacy", "mert", "expanded"] {
                expect(audit.holdoutByVibe?[mode.rawValue]?[name]?.ndcgAt10 ==
                    auditedFuture.holdoutByVibe?[mode.rawValue]?[name]?.ndcgAt10,
                    "A future import or favorite changed a historical queue")
            }
        }
        var lyricA = analysis([1, 0, 0])
        var lyricB = analysis([1, 0, 0])
        lyricA.lyricEmbedding = [1, 0, 0]
        lyricB.lyricEmbedding = [0, 1, 0]
        var transcription = TranscribedMusic()
        transcription.append([.init(start: 0, end: 27_000, midi: 60, activation: 0.8, continues: false)], through: 32_000)
        lyricA.survey = MusicSurvey(descriptors: transcription.descriptors())
        let semanticProfile = Taste.fit(events: [first], analyses: ["a": lyricA], favorites: [],
            previous: nil, now: now, hour: 10, weekday: 1)
        let expanded = Taste.evidence(for: lyricA, id: "a", profile: semanticProfile)
        let different = Taste.evidence(for: lyricB, id: "neighbor", profile: semanticProfile)
        let mertOnly = Taste.evidence(for: lyricA, id: "a", profile: semanticProfile, includeDescriptors: false)
        expect(expanded.semantic > 0 && different.semantic == 0 && expanded.features["harmony"] != nil)
        expect(expanded.preference == mertOnly.preference && mertOnly.semantic == 0 && mertOnly.features.isEmpty)
        var bright = analysis([1, 0, 0])
        bright.tags = [Mood.cheerful, .energetic].map { mood in
            MusicDescriptor(id: mood.descriptorID, value: 0.80, source: "fixture", confidence: 0.65)
        }
        var subdued = analysis([1, 0, 0])
        subdued.tags = [
            MusicDescriptor(id: Mood.sad.descriptorID, value: 0.75, source: "fixture", confidence: 0.65),
            MusicDescriptor(id: Mood.calm.descriptorID, value: 0.77, source: "fixture", confidence: 0.65),
            MusicDescriptor(id: "mood/theme---arousal", value: -0.8, source: "fixture")
        ]
        let moodCandidates = ["bright", "subdued"].map { id in
            Candidate(id: id, artist: id, duration: 100, taste: 0.6, isUnheard: id == "bright",
                lastPlayedAt: nil, vibe: .init(bpm: 120, energy: 0.55, brightness: 0.5, dynamics: 0.5),
                isFavorite: id == "subdued", equivalentPlays: id == "subdued" ? 4 : 0, isRediscovery: id == "subdued")
        }
        let moodCatalog = ["bright": bright, "subdued": subdued]
        var moodRanking = Ranking(candidates: moodCandidates, profile: profile, analyses: moodCatalog,
            vibe: .forYou, now: now, previous: nil, recent: [], reserved: [], upcoming: [], seed: 1)
        let original = moodRanking.rank(.expanded).map(\.trackID)
        for mode in [Mode.favorites, .rediscover] {
            moodRanking.vibe = mode
            expect(moodRanking.rank(.expanded).map(\.trackID) == ["subdued"])
        }
        moodRanking.vibe = .discover
        expect(moodRanking.rank(.expanded).map(\.trackID) == ["bright"])
        moodRanking.vibe = .forYou
        moodRanking.moodThresholds = [Mood.sad.descriptorID: 0.5, Mood.cheerful.descriptorID: 0.5]
        moodRanking.mood = .sad
        expect(moodRanking.rank(.expanded).map(\.trackID) == ["subdued", "bright"])
        expect(moodRanking.rank(.expanded).first?.contributions["Mood · Sad"] ?? 0 > 0)
        for mode in [Mode.favorites, .rediscover] {
            moodRanking.vibe = mode
            let result = moodRanking.rank(.expanded)
            expect(result.map(\.trackID) == ["subdued"] && (result.first?.contributions["Mood · Sad"] ?? 0) > 0)
        }
        moodRanking.vibe = .forYou
        moodRanking.mood = .cheerful
        expect(moodRanking.rank(.expanded).first?.trackID == "bright")
        moodRanking.vibe = .discover
        expect(moodRanking.rank(.expanded).map(\.trackID) == ["bright"])
        expect((moodRanking.rank(.expanded).first?.contributions["Mood · Cheerful"] ?? 0) > 0)
        moodRanking.mood = .sad
        let discoveryWithoutMatches = moodRanking.rank(.expanded).map(\.trackID)
        moodRanking.mood = nil
        expect(moodRanking.rank(.expanded).map(\.trackID) == discoveryWithoutMatches)
        moodRanking.vibe = .forYou
        moodRanking.mood = .calm
        expect(moodRanking.rank(.expanded).map(\.trackID) == original)
        expect(moodRanking.rank(.expanded).allSatisfy { $0.contributions["Mood · Calm"] == nil })
        moodRanking.moodThresholds[Mood.calm.descriptorID] = 0.5
        moodRanking.moodThresholds[Mood.energetic.descriptorID] = 0.5
        expect(moodRanking.rank(.expanded).first?.trackID == "subdued")
        moodRanking.mood = .energetic
        expect(moodRanking.rank(.expanded).first?.trackID == "bright")
        expect(Mood.explicitLabels("not calm / HAPPY; Calm") ==
            [Mood.cheerful.descriptorID, Mood.calm.descriptorID])
        expect(Mood.explicitLabels("not calm / very sad").isEmpty)
        var taggedCandidates = moodCandidates
        taggedCandidates[0].explicitMoodLabels = Mood.explicitLabels("Calm")
        var taggedRanking = Ranking(candidates: taggedCandidates, profile: profile, analyses: moodCatalog,
            vibe: .forYou, now: now, previous: nil, recent: [], reserved: [], upcoming: [], seed: 1)
        taggedRanking.mood = .calm
        expect(taggedRanking.rank(.expanded).first?.trackID == "bright")
        expect(taggedRanking.rank(.expanded).first?.contributions["Mood · Calm"] == 1)
        expect(Mood.energetic.boost(score: 0.2, threshold: 0.3, reliability: 0.8) == nil)
        let largeLibrary = Set((0..<30).map { "track-\($0)" })
        let targets = DetailTargets.select(library: largeLibrary,
            favorites: largeLibrary.union(["removed"]), events: [])
        expect(targets.enriched.count == 12 && targets.full.count == 3)
        expect(targets.full.isSubset(of: targets.enriched) && targets.enriched.isSubset(of: largeLibrary))
        let coldStart = DetailTargets.select(library: largeLibrary, favorites: [], events: [])
        expect(coldStart.enriched.isEmpty && coldStart.full.isEmpty)
        moodRanking.mood = nil
        expect(moodRanking.rank(.expanded).map(\.trackID) == original)
        print("Metal Intelligence: audio input, clusters, contextual taste, rejection, replay segments, persistence and metrics passed")
    }
}
