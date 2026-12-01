import UIKit
import Darwin

extension ViewController {
    func showIntelligenceDiagnostics() {
        ensureIntelligenceLibrarySubmitted()
        let controller = IntelligenceDiagnosticsController(owner: self)
        present(UINavigationController(rootViewController: controller), animated: true)
    }
}

private struct IntelligenceDeviceReport: Codable {
    let system: String
    let thermal: String
    let lowPower: Bool
    let residentBytes: UInt64?
    let peakResidentBytes: UInt64?

    init() {
        let info = ProcessInfo.processInfo
        system = info.operatingSystemVersionString
        switch info.thermalState {
        case .nominal: thermal = "Nominal"
        case .fair: thermal = "Fair"
        case .serious: thermal = "Serious"
        case .critical: thermal = "Critical"
        @unknown default: thermal = "Unknown"
        }
        lowPower = info.isLowPowerModeEnabled
        var usage = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        residentBytes = status == KERN_SUCCESS ? UInt64(usage.resident_size) : nil
        peakResidentBytes = status == KERN_SUCCESS ? UInt64(usage.resident_size_max) : nil
    }
}

private struct IntelligenceModelReport: Codable {
    let model: String
    let revision: String
    let compiledBytes: Int?
    let computeUnits: String
    let measuredDevices: String?
}

private struct IntelligenceInspection: Codable {
    struct Span: Codable {
        let start: Double
        let end: Double
        var descriptors: [MusicDescriptor]?
        var boundaryStrength: Float?
        var repeatedSection: Int?
        var containsMERT: Bool?
        var source: String?
    }
    struct Similar: Codable {
        let trackID: String
        let similarity: Float
    }

    let trackID: String
    let dsp: [MusicDescriptor]
    let tags: [MusicDescriptor]
    let coverage: IntelligenceCoverage
    let beats: [Double]
    let chords: [String?]
    let notes: [TranscribedMusic.Note]?
    let key: String?
    let keyConfidence: Float?
    let sections: [Span]
    let segments: [Span]
    let similarTracks: [Similar]
    var similarFragments: [IntelligenceFragmentMatch]
    var comparedSegment: Span?
    var vocalWindows: [VocalAnalysis.Window]?
    var soundSourceFrames: [MusicSourceTimeline.Frame]?
    var lyricPassages: [LyricSemanticProfile.Passage]?
    var similarLyricTracks: [Similar]?

    init(id: String, result: IntelligenceAnalysis, peers: [String: IntelligenceAnalysis]) {
        trackID = id
        dsp = result.acousticDescriptors
        tags = result.tags ?? []
        coverage = IntelligenceCoverage(result)
        beats = result.survey?.beatTimes ?? []
        chords = result.survey?.chords ?? []
        notes = result.survey?.transcription?.notes.sorted { $0.start < $1.start }
        vocalWindows = result.survey?.vocal?.windows
        soundSourceFrames = result.survey?.soundSources?.frames
        key = result.survey?.key
        keyConfidence = result.survey?.keyConfidence
        sections = (result.survey?.sections ?? []).map {
            Span(start: $0.start, end: $0.end, descriptors: $0.descriptors,
                boundaryStrength: $0.boundaryStrength, repeatedSection: $0.repeatedSection,
                containsMERT: !($0.embedding?.isEmpty ?? true), source: $0.boundarySource)
        }
        segments = result.segments.map {
            Span(start: $0.start, end: $0.end, descriptors: [
                MusicDescriptor(id: "rms_dbfs", value: $0.rmsDBFS, source: "DSP"),
                MusicDescriptor(id: "peak_dbfs", value: $0.peakDBFS, source: "DSP")
            ] + ($0.tags ?? []), containsMERT: true)
        }
        similarTracks = Array(peers.compactMap { file, peer -> Similar? in
            guard file != id, !result.embedding.isEmpty, !peer.embedding.isEmpty else { return nil }
            return Similar(trackID: file, similarity: MetalIntelligence.dot(result.embedding, peer.embedding))
        }.sorted { $0.similarity == $1.similarity ? $0.trackID < $1.trackID : $0.similarity > $1.similarity }.prefix(16))
        similarFragments = []
    }
}

private struct IntelligenceProfileReport: Codable {
    struct Period: Codable {
        let daysAgo: Int
        let interactions: Int
        var averageReward: Double?
    }
    let interactionCount: Int
    let clusters: [String: Int]
    let completionTraining: [String: Int]
    let skipTraining: [String: Int]
    let descriptorPreferences: MusicTaste?
    let sessionEvents: Int
    let hour: Int
    let weekday: Int
    let replayedFragments: [String: [ListeningRange]]
    let changes: [Period]
}

private struct IntelligenceDiagnosticReport: Codable {
    let build: String
    let collected: Date
    let models: [IntelligenceModelReport]
    let supported: [String]
    let unavailable: [String]
    let training: MusicTagManifest?
    let soundSourceTraining: MusicSourceManifest?
    let fragmentProjection: FragmentProjectionReport?
    let vocalBenchmark: VocalBenchmark?
    let device: IntelligenceDeviceReport
    let index: IntelligenceIndexStats
    let backgroundStatus: String
    let backgroundSession: IntelligenceBackgroundAnalysis.Session?
    let lastInterruption: IntelligenceBackgroundAnalysis.Session?
    let libraryTracks: Int
    let libraryScanError: String?
    let historyWithMERT: Int
    let profile: IntelligenceProfileReport
    let recommendations: IntelligenceRankComparison?
    let track: IntelligenceInspection?
}

final class IntelligenceDiagnosticsController: UITableViewController, UISearchResultsUpdating {
    private weak var owner: ViewController?
    private var stats = IntelligenceIndexStats()
    private var latestProfile: MetalIntelligence.Profile?
    private var inspectorID: String?
    private var inspection: IntelligenceInspection?
    private var detail: IntelligenceAnalysis?
    private var comparison: IntelligenceRankComparison?
    private var comparing = false
    private var fetching = false
    private var snapshotTimer: Timer?
    private var picker = false
    private var query = ""
    private var rows: [(String, [(String, String?, (() -> Void)?)])] = []
    private var unavailable: [String] {
        let supported = Set(repertoire)
        let requested = [
            "mood/theme": ["melancholic", "nostalgic", "sad", "happy", "euphoric", "anxious", "aggressive", "romantic", "serene", "tense", "dark", "atmospheric"],
            "genre": ["pop", "rock", "hiphop", "rap", "trap", "electronic", "house", "techno", "ambient", "phonk", "indie", "alternative", "metal", "punk", "jazz", "classical", "rnb", "soul", "experimental"],
            "instrument": ["acousticguitar", "electricguitar", "bass", "synthesizer", "piano", "keyboard", "strings", "brass", "drums", "drummachine", "percussion", "voice"]
        ]
        let missing = requested.sorted { $0.key < $1.key }.compactMap { group, labels -> String? in
            let absent = labels.filter { !supported.contains(group + "---" + $0) }
            return absent.isEmpty ? nil : group + ": " + absent.joined(separator: ", ")
        }
        return missing + [
        "Emotion labels without qualified models, within-track valence dynamics and lyric–audio emotion alignment",
        "Lead/backing-vocal separation, singing technique and vocal processing",
        "Slowed/sped-up, reverb time, compression ratio, live/studio verification",
        "Loudness for unrecognized surround layouts, true peak outside 44.1–192 kHz, lead-melody separation, groove and syncopation",
        "Semantic intro/verse/chorus/bridge/drop labels",
        "Measured CPU/GPU/Neural Engine placement (requires device Instruments)"
        ]
    }

    init(owner: ViewController) {
        self.owner = owner
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Metal Intelligence"
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(close))
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .action, target: self, action: #selector(export))
        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(reloadSnapshot), for: .valueChanged)
        refreshControl = refresh
        rebuild()
        reloadSnapshot()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        snapshotTimer?.invalidate()
        snapshotTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.updateLiveSnapshot() }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        snapshotTimer?.invalidate()
        snapshotTimer = nil
    }

    @objc private func close() { dismiss(animated: true) }

    @objc private func reloadSnapshot() {
        guard let owner else { return }
        owner.ensureIntelligenceLibrarySubmitted()
        stats = owner.intelligenceIndexer.snapshot()
        refreshControl?.endRefreshing()
        if let id = inspectorID, !picker { inspect(id) }
        else { rebuild() }
        owner.loadCurrentIntelligenceProfile { [weak self] profile in
            guard let self, !self.comparing else { return }
            self.latestProfile = profile
            self.rebuild()
        }
    }

    private func updateLiveSnapshot() {
        guard let snapshot = owner?.intelligenceIndexer.snapshot() else { return }
        if snapshot.snapshotAt == stats.snapshotAt {
            if lastBackgroundStatus != IntelligenceBackgroundAnalysis.shared.status, !picker { rebuild() }
            return
        }
        stats = snapshot
        if !picker { rebuild() }
    }

    private var lastBackgroundStatus: String?

    private func chooseTrack() {
        picker = true
        let search = UISearchController(searchResultsController: nil)
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = "Search tracks"
        navigationItem.searchController = search
        definesPresentationContext = true
        rebuild()
    }

    func updateSearchResults(for searchController: UISearchController) {
        query = searchController.searchBar.text ?? ""
        if picker { rebuild() }
    }

    private func inspect(_ id: String) {
        picker = false
        navigationItem.searchController?.isActive = false
        navigationItem.searchController = nil
        inspection = nil
        detail = nil
        inspectorID = id
        navigationItem.prompt = nil
        fetching = true
        rebuild()
        owner?.intelligenceIndexer.loadDetails(id: id) { [weak self] result in
            guard let self, self.inspectorID == id else { return }
            self.fetching = false
            if let result {
                self.detail = result
                self.inspection = IntelligenceInspection(id: id, result: result, peers: self.owner?.intelligenceAnalyses ?? [:])
                if let segment = result.segments.first { self.inspectFragment(segment) }
                self.loadLyricPassages(trackID: id)
            } else {
                self.navigationItem.prompt = "This track is waiting for analysis."
            }
            self.rebuild()
        }
    }

    private func loadLyricPassages(trackID: String) {
        guard let owner, let track = owner.tracks.first(where: { $0.url.lastPathComponent == trackID }) else { return }
        Task { [weak self] in
            let profile = await LyricSemanticsIndex.shared.details(track.url)
            guard let self, let profile, self.inspectorID == trackID else { return }
            self.inspection?.lyricPassages = profile.passages
            let peers = self.owner?.intelligenceLyricProfiles ?? [:]
            self.inspection?.similarLyricTracks = Array(peers.filter { $0.key != trackID }.map {
                IntelligenceInspection.Similar(trackID: $0.key,
                    similarity: MetalIntelligence.dot(profile.embedding, $0.value.embedding))
            }.sorted { $0.similarity > $1.similarity }.prefix(8))
            self.rebuild()
        }
    }

    private func inspectFragment(_ segment: IntelligenceSegment) {
        guard var current = inspection else { return }
        current.comparedSegment = .init(start: segment.start, end: segment.end, containsMERT: true)
        current.similarFragments = []
        inspection = current
        let id = current.trackID
        guard let owner else { return }
        let fallback = current.similarTracks.map(\.trackID)
        let summaries = owner.intelligenceAnalyses
        let indexer = owner.intelligenceIndexer
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var ids: [String] = []
            if let projection = FragmentRetrieval.matrix,
               let query = segment.fragmentSignature ?? FragmentRetrieval.signature(segment.embedding, matrix: projection) {
                ids = Self.fragmentShortlist(summaries, query: query, excluding: id)
            }
            var seen = Set<String>()
            ids = Array((ids + fallback).filter { seen.insert($0).inserted }.prefix(16))
            indexer.inspect(ids: ids, embedding: segment.embedding) { [weak self] matches in
                guard let self, self.inspection?.trackID == id,
                      self.inspection?.comparedSegment?.start == segment.start else { return }
                self.inspection?.similarFragments = matches
                self.rebuild()
            }
        }
        rebuild()
    }

    nonisolated private static func fragmentShortlist(_ analyses: [String: IntelligenceAnalysis],
                                          query: Data, excluding: String) -> [String] {
        let matches: [(String, Double)] = analyses.compactMap { id, analysis in
            guard id != excluding, analysis.fragmentRevision == FragmentRetrieval.revision,
                  let anchors = analysis.fragmentAnchors,
                  let score = anchors.map({ FragmentRetrieval.cosine(query, $0.signature) }).max() else { return nil }
            return (id, score)
        }
        return matches.sorted { a, b in a.1 == b.1 ? a.0 < b.0 : a.1 > b.1 }.prefix(12).map(\.0)
    }

    private func compare() {
        guard let owner, !comparing else { return }
        comparing = true
        rebuild()
        let work = owner.intelligenceComparisonWork()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let context = work()
            let result = context.comparison()
            DispatchQueue.main.async {
                guard let self else { return }
                self.latestProfile = context.profile
                self.comparison = result
                self.comparing = false
                self.rebuild()
            }
        }
    }

    private var repertoire: [String] {
        Set(MusicDSP.descriptorIDs + TranscribedMusic.descriptorIDs + VocalAnalysis.ids + (MusicTagModel.manifest?.descriptorIDs ?? [])
            + (MusicSourceModel.manifest?.labels.map(\.id) ?? [])).sorted()
    }

    private func size(_ model: String) -> Int? {
        guard let url = Bundle.main.url(forResource: model, withExtension: "mlmodelc"),
              let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return nil }
        return files.compactMap { $0 as? URL }.reduce(0) {
            $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    private func format(_ value: Double?) -> String { value.map { String(format: "%.3f", $0) } ?? "Unavailable" }
    private func titleFor(_ id: String) -> String {
        owner?.tracks.first { $0.url.lastPathComponent == id }?.title ?? id
    }

    private func profile() -> IntelligenceProfileReport {
        let events = owner?.listeningTelemetry.sessions ?? []
        let state = latestProfile ?? owner?.intelligenceRanking?.profile
        let now = Date().timeIntervalSince1970
        let history = [0, 7, 14, 21].map { offset -> IntelligenceProfileReport.Period in
            let week = events.filter { now - $0.timestamp >= Double(offset * 86_400)
                && now - $0.timestamp < Double((offset + 7) * 86_400) }
            return .init(daysAgo: offset, interactions: week.count,
                averageReward: week.isEmpty ? nil : week.reduce(0) { $0 + MetalIntelligence.reward($1) } / Double(week.count))
        }
        var replays: [String: [ListeningRange]] = [:]
        for event in events.suffix(60) where !(event.replayedRanges ?? []).isEmpty {
            replays[event.filename, default: []].append(contentsOf: event.replayedRanges ?? [])
        }
        return IntelligenceProfileReport(interactionCount: events.count,
            clusters: ["long-term": state?.longTerm.count ?? 0, "recent": state?.recent.count ?? 0,
                "time": state?.context.count ?? 0, "negative": state?.negative.count ?? 0,
                "session": state?.session.count ?? 0, "fragment": state?.fragments.count ?? 0,
                "semantic": state?.semantic.count ?? 0, "semantic negative": state?.semanticNegative.count ?? 0],
            completionTraining: state?.completionHead.trainingCounts ?? [:], skipTraining: state?.skipHead.trainingCounts ?? [:],
            descriptorPreferences: state?.musicTaste, sessionEvents: state?.sessionEvents ?? 0,
            hour: state?.hour ?? Calendar.current.component(.hour, from: Date()),
            weekday: state?.weekday ?? Calendar.current.component(.weekday, from: Date()),
            replayedFragments: replays, changes: history)
    }

    private func rebuild() {
        if picker {
            let tracks = (owner?.tracks ?? []).filter { query.isEmpty ||
                $0.title.localizedCaseInsensitiveContains(query) || $0.artist.localizedCaseInsensitiveContains(query) }
            rows = [("Track Inspector", tracks.map { track in
                (track.title, track.artist, { [weak self] in self?.inspect(track.url.lastPathComponent) })
            })]
            tableView.reloadData()
            return
        }
        let device = IntelligenceDeviceReport()
        let model = MusicTagModel.manifest
        let state = profile()
        let avg = stats.averageAnalysisSeconds
        let expected = max(0, stats.total - stats.skipped.count)
        let completed = stats.coverage.filter {
            stats.skipped[$0.key] == nil && ($0.value.completedSurvey ?? ($0.value.dsp >= 0.999))
        }.count
        let background = IntelligenceBackgroundAnalysis.shared
        lastBackgroundStatus = background.status
        let progress = expected > 0 ? min(100, 100 * completed / expected) : 0
        rows = [
            ("Models", [
                ("MERT-v1-95M", "\(stats.mertStatus) · \(stats.mertLoaded ? "resident" : "unloaded") · \(size("MERT95M").map { "\($0 / 1_000_000) MB" } ?? "Unavailable")", nil),
                ("MTG-Jamendo heads", stats.tagError ?? model.map { "\($0.revision) · \($0.labels.count) tags · \(stats.tagStatus)" } ?? "Unavailable", nil),
                ("Core ML configuration", "MERT: \(stats.mertComputeUnits ?? "Pending"). Other models: CPU. Actual device placement: unavailable.", nil),
                ("YAMNet instruments and vocals",
                    "\(stats.soundSourceStatus ?? "Queued") · \(MusicSourceModel.manifest?.labels.count ?? 0) labels · \(size("YAMNet").map { "\($0 / 1024) KiB" } ?? "Unavailable")", nil),
                ("Open-Unmix HQ vocals", "\(stats.vocalStatus ?? "Queued") · \(size("OpenUnmixVocals").map { "\($0 / 1024) KiB" } ?? "Unavailable")", nil),
                ("Basic Pitch", "\(stats.pitchStatus ?? "Queued") · \(TranscribedMusic.revision) · \(size("BasicPitch").map { "\($0 / 1024) KiB" } ?? "Unavailable")", nil),
                ("Fragment retrieval", FragmentRetrieval.report.map { "MTG-Jamendo · Recall@10 " + format($0.recallAt10) } ?? "Unavailable", nil),
                ("Lyric semantics", owner?.intelligenceLyricError ?? "\(owner?.intelligenceLyricProfiles.count ?? 0) indexed texts · CPU · \(LyricSemanticProfile.revision)", nil),
                ("Implemented descriptors", "\(repertoire.count) · \(MusicDSP.descriptorIDs.count) DSP + \(TranscribedMusic.descriptorIDs.count) note-derived + \(model?.descriptorIDs.count ?? 0) MERT tags and emotion · \(MusicSourceModel.manifest?.labels.count ?? 0) instrument/voice labels before deduplication · \(VocalAnalysis.ids.count) vocal stem descriptors", nil)
            ]),
            ("Indexing Library", [
                ("Overall progress", stats.queueReady == true
                    ? "\(stats.completedTracks ?? 0) complete · \(stats.pendingTrackIDs?.count ?? 0) pending · \(stats.skipped.count) skipped"
                    : "Restoring checkpoints", nil),
                ("Background execution", background.status, nil),
                ("Last background session", background.lastSession?.summary, nil),
                ("Last interruption", background.lastInterruption?.summary, nil),
                ("Current checkpoint", stats.activeCheckpoint, nil),
                ("Checkpoints saved this session", stats.savedCheckpoints.map(String.init), nil),
                ("DSP survey", "\(completed)/\(expected) · \(progress)%", nil),
                ("Library / submitted / discovered / eligible / skipped", "\(owner?.tracks.count ?? 0) / \(stats.submittedFiles) / \(stats.total) / \(stats.eligible) / \(stats.skipped.count)", nil),
                ("Queued DSP / detail", "\(stats.queuedSurvey) / \(stats.queuedDetail)", nil),
                ("Worker", [stats.workerState, stats.workerReason].compactMap { $0 }.joined(separator: " · "), nil),
                ("Pending by stage", stats.pendingStages?.sorted { $0.key < $1.key }
                    .map { "\($0.key) \($0.value)" }.joined(separator: " · "), nil),
                ("Last saved checkpoint", [stats.lastCheckpointTrack.map(titleFor), stats.lastCheckpointStage,
                    stats.lastCheckpointAt?.formatted()].compactMap { $0 }.joined(separator: " · "), nil),
                ("Playback priority", stats.playbackTrack.map(titleFor), nil),
                ("MERT fallback", stats.mertFallbackReason.map { "CPU-only retry · " + $0 } ?? "None recorded", nil),
                ("MERT failed at", stats.mertFailureStage, nil),
                ("Last MERT model load", stats.mertLoadSeconds.last.map { format($0) + " s" }, nil),
                ("Index activity", owner?.intelligenceLibraryError ?? stats.phase, nil),
                ("Current stage", stats.inFlightStage.map { stage in
                    (stats.activeTrack.map(titleFor).map { $0 + " · " } ?? "") + stage +
                        (stats.stageStartedAt.map { " · \(Int(max(0, Date().timeIntervalSince($0)))) s" } ?? "")
                }, nil),
                ("Analysis pace", stats.analysisPace, nil),
                ("Audio index", "\(stats.indexBytes / 1024) KB · \(stats.cacheEntries) disk records · \(stats.richCacheEntries) in memory", nil),
                ("Tracks with MERT", "\(stats.coverage.values.filter { $0.segments > 0 }.count)", nil),
                ("Average compute per track", format(avg) + " s", nil),
                ("Last MERT / tag inference", "\(format(stats.mertInferenceSeconds.last.map { $0 * 1000 })) / \(format(stats.tagInferenceSeconds.last.map { $0 * 1000 })) ms", nil),
                ("Last vocal model / window", "\(format(stats.vocalInferenceSeconds?.last.map { $0 * 1000 })) / \(format(stats.vocalWindowSeconds?.last.map { $0 * 1000 })) ms", nil),
                ("Last YAMNet inference", "\(format(stats.soundSourceInferenceSeconds?.last.map { $0 * 1000 })) ms", nil),
                ("Last note inference", "\(format(stats.pitchInferenceSeconds?.last.map { $0 * 1000 })) ms", nil),
                ("Process RSS / peak RSS", "\(device.residentBytes.map { "\($0 / 1_048_576)" } ?? "Unavailable") / \(device.peakResidentBytes.map { "\($0 / 1_048_576)" } ?? "Unavailable") MiB", nil),
                ("Thermal / Low Power", "\(device.thermal) / \(device.lowPower ? "On" : "Off")", nil),
                ("Recoverable errors and skipped work", "\(stats.errorCount) recorded · \(stats.skipped.count) skipped", nil)
            ] + (stats.pendingStages ?? [:]).sorted { $0.key < $1.key }.map { name, count in
                let complete = stats.completedStages?[name] ?? 0
                let blocked = stats.blockedStages?.contains(name) == true
                return (name, blocked ? "Unavailable · \(count) pending" : "\(complete) complete · \(count) pending", nil)
            }),
            ("Track Inspector", [
                ("Choose a track", inspectorID.map(titleFor), { [weak self] in self?.chooseTrack() }),
                ("Analyze selected track", inspectorID == nil ? "Select a track first" : "Prioritize analysis without deleting its cache",
                    inspectorID.map { id in { [weak self] in
                        self?.owner?.intelligenceIndexer.prioritizeTrack(id: id, trace: true)
                        self?.reloadSnapshot()
                    } })
            ]),
            ("Personalization", [
                ("Listening interactions", "\(state.interactionCount)", nil),
                ("Cluster counts", state.clusters.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: " · "), nil),
                ("Session / temporal context", "\(state.sessionEvents) interactions · hour \(state.hour) · weekday \(state.weekday)", nil),
                ("Completion head", state.completionTraining.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: " · "), nil),
                ("Skip head", state.skipTraining.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: " · "), nil)
            ] + state.changes.map { ("\($0.daysAgo) days ago", "\($0.interactions) interactions · avg reward \(format($0.averageReward))", nil) }),
            ("Ranking comparison", [("Compare three configurations",
                comparing ? "Computing…" : "Same candidates, seed and queue constraints",
                { [weak self] in self?.compare() })]),
            ("Unavailable", unavailable.map { ($0, nil, nil) })
        ]
        if let preferences = state.descriptorPreferences?.measurements {
            let leading = preferences.sorted { ($0.value.positive.weight + $0.value.negative.weight)
                > ($1.value.positive.weight + $1.value.negative.weight) }.prefix(12)
            rows.append(("Observed preferences", leading.map {
                ($0.key, "Positive μ \(format($0.value.positive.weight > 0 ? $0.value.positive.mean : nil)) · negative μ \(format($0.value.negative.weight > 0 ? $0.value.negative.mean : nil)) · session μ \(format($0.value.session.weight > 0 ? $0.value.session.mean : nil))", nil)
            }))
        }
        if !state.replayedFragments.isEmpty {
            rows.append(("Replayed fragments", state.replayedFragments.sorted { $0.key < $1.key }.map {
                (titleFor($0.key), $0.value.suffix(8).map { "\(format($0.start))–\(format($0.end)) s" }.joined(separator: " · "), nil)
            }))
        }
        if !stats.skipped.isEmpty { rows.append(("Skipped tracks", stats.skipped.sorted { $0.key < $1.key }.map { (titleFor($0.key), $0.value, nil) })) }
        if !stats.errors.isEmpty { rows.append(("Recent errors", stats.errors.suffix(20).map { (titleFor($0.trackID), $0.error, nil) })) }
        if let id = stats.tracedTrack {
            rows.append(("Analysis log · " + titleFor(id), stats.trace.map {
                ($0.time.formatted(date: .omitted, time: .standard) + " · " + $0.stage, $0.detail, nil)
            }))
        }
        if let comparison {
            rows.append(("Comparison coverage", [
                ("MERT / additional features", "\(comparison.mertCandidates ?? 0) / \(comparison.featureCandidates ?? 0) of \(comparison.candidates) candidates", nil),
                ("Observed contribution", comparison.contributionCounts?.keys.contains(where: { $0.hasPrefix("MERT") }) == true
                    ? "MERT contributes to at least one displayed recommendation" : "No measured MERT contribution in this queue", nil)
            ]))
            if let holdout = comparison.holdout {
                rows.append(("Rolling holdout · local history", holdout.sorted { $0.key < $1.key }.map {
                    ($0.key, "Recall@10 \((format($0.value.recallAt10))) · NDCG@10 \((format($0.value.ndcgAt10))) · \($0.value.relevantTracks) relevant tracks across \($0.value.windows ?? 1) windows", nil)
                }))
            }
            for (heading, results) in [("Legacy", comparison.legacy), ("MERT", comparison.mert), ("MERT + DSP and tags", comparison.expanded)] {
                rows.append((heading, results.map { item in
                    let parts = item.contributions.sorted { abs($0.value) > abs($1.value) }
                        .map { "\($0.key) \(format($0.value))" }.joined(separator: " · ")
                    return (titleFor(item.trackID),
                        "Score \(format(item.score)) · completion \(format(item.completion)) · skip \(format(item.skip))\n" + parts, nil)
                }))
            }
        }
        if let inspection { appendInspection(inspection) }
        tableView.reloadData()
    }

    private func appendInspection(_ inspection: IntelligenceInspection) {
        let coverage = inspection.coverage
        rows.append((titleFor(inspection.trackID), [
            ("Analysis coverage", "DSP \(format(coverage.dsp * 100))% · MERT \(format(coverage.mert * 100))% · notes \(format(coverage.pitch.map { $0 * 100 }))% · sources \(format(coverage.soundSources.map { $0 * 100 }))% · voice separation \(format(coverage.vocalCoverage.map { $0 * 100 }))% · \(coverage.segments) MERT windows", nil),
            ("Tonality", inspection.key.map { "\($0) · template margin \(format(inspection.keyConfidence.map(Double.init)))" } ?? "Unavailable", nil),
            ("Tempo grid / chords", "\(inspection.beats.count) estimated beats · \(inspection.chords.compactMap { $0 }.prefix(16).joined(separator: ", "))", nil)
        ]))
        for (group, descriptors) in Dictionary(grouping: inspection.dsp + inspection.tags, by: { MusicTaste.group($0.id) })
            .sorted(by: { $0.key < $1.key }) {
            rows.append((group.capitalized, descriptors.map {
                ($0.id, "\(format(Double($0.value))) · \($0.source)" + ($0.confidence.map { " · reliability " + format(Double($0)) } ?? ""), nil)
            }))
        }
        rows.append(("Structural boundaries", inspection.sections.enumerated().map { index, section in
            ("Section \(index + 1) · \(format(section.start))–\(format(section.end)) s",
                (section.source ?? "DSP") + " · " + (section.repeatedSection.map { "Similar to section \($0 + 1)" } ?? "Semantic label unavailable"),
                { [weak self] in self?.showSection(section, index: index) })
        }))
        rows.append(("MERT windows · tap to compare", (detail?.segments ?? []).map { segment in
            ("\(format(segment.start))–\(format(segment.end)) s",
                "RMS \(format(Double(segment.rmsDBFS))) dBFS · \(segment.tags?.count ?? 0) tags",
                { [weak self] in self?.inspectFragment(segment) })
        }))
        if let windows = inspection.vocalWindows, !windows.isEmpty {
            rows.append(("Estimated vocal stem · Open-Unmix", windows.map { window in
                let pitch = window.pitch.map {
                    " · F0 \(format(440 * pow(2, (Double($0.medianMIDI) - 69) / 12))) Hz" +
                        " · P10–P90 \(format(Double($0.spanSemitones))) st" +
                        " · measured \(format(Double($0.measuredFraction * 100)))%"
                } ?? ""
                return ("\(format(window.start))–\(format(window.end)) s",
                    "Vocal energy \(format(Double(window.energyFraction * 100)))% · level \(format(Double(window.levelDBFS))) dBFS" + pitch, nil)
            }))
        }
        if let frames = inspection.soundSourceFrames,
           let voice = MusicSourceModel.manifest?.labels.firstIndex(where: { $0.name == "voice" }) {
            rows.append(("Vocal activation · YAMNet", frames.prefix(32).compactMap { frame in
                guard frame.activations.indices.contains(voice) else { return nil }
                return ("\(format(frame.start))–\(format(frame.end)) s",
                        "Model activation \(format(Double(frame.activations[voice])))", nil)
            }))
        }
        if let notes = inspection.notes {
            rows.append(("Estimated note events · \(notes.count)", notes.prefix(32).map { note in
                let pitch = MusicDSP.notes[Int(note.midi) % 12] + String(Int(note.midi) / 12 - 1)
                return ("\(pitch) · \(format(note.startSeconds))–\(format(note.endSeconds)) s",
                    "MIDI \(note.midi) · model activation \(format(Double(note.activation)))", nil)
            }))
        }
        if let passages = inspection.lyricPassages {
            rows.append(("Lyric semantic changes", passages.enumerated().map { index, passage in
                let change = index > 0 ? Double(1 - MetalIntelligence.dot(passages[index - 1].embedding, passage.embedding)) : nil
                return ("Lines \(passage.firstLine + 1)–\(passage.lastLine + 1)",
                    "ruBERT · start \(format(passage.start)) s · change \(format(change))", nil)
            }))
        }
        if let peers = inspection.similarLyricTracks {
            rows.append(("Similar lyrics · ruBERT", peers.map {
                (titleFor($0.trackID), "Cosine \(format(Double($0.similarity)))", nil)
            }))
        }
        rows.append(("Similar tracks · MERT", inspection.similarTracks.map {
            (titleFor($0.trackID), "Cosine \(format(Double($0.similarity)))", nil)
        }))
        rows.append(("Similar fragments · full MERT reranking", inspection.similarFragments.map {
            (titleFor($0.trackID), "\(format($0.start))–\(format($0.end)) s · cosine \(format(Double($0.similarity)))", nil)
        }))
    }

    private func showSection(_ section: IntelligenceInspection.Span, index: Int) {
        let controller = UIViewController()
        controller.title = "Section \(index + 1)"
        controller.view.backgroundColor = .systemBackground
        let text = UITextView()
        text.translatesAutoresizingMaskIntoConstraints = false
        text.isEditable = false
        text.adjustsFontForContentSizeCategory = true
        text.font = .preferredFont(forTextStyle: .body)
        text.text = (section.descriptors ?? []).map { "\($0.id)   \(format(Double($0.value)))   \($0.source)" }
            .joined(separator: "\n")
        controller.view.addSubview(text)
        let safe = controller.view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([text.topAnchor.constraint(equalTo: safe.topAnchor),
            text.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            text.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 12),
            text.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -12)])
        navigationController?.pushViewController(controller, animated: true)
    }

    @objc private func export() {
        guard let owner, presentedViewController == nil else { return }
        let snapshot = owner.intelligenceIndexer.snapshot()
        let built = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "Unavailable"
        let report = IntelligenceDiagnosticReport(build: built, collected: Date(),
            models: [
                .init(model: "MERT-v1-95M", revision: IntelligenceAnalysis.revision, compiledBytes: size("MERT95M"),
                    computeUnits: snapshot.mertComputeUnits ?? "Pending", measuredDevices: nil),
                .init(model: "ruBERT-tiny", revision: LyricSemanticProfile.revision,
                    compiledBytes: size("LyricEncoder"), computeUnits: "cpuOnly", measuredDevices: nil),
                .init(model: "Open-Unmix HQ vocals", revision: VocalAnalysis.revision,
                    compiledBytes: size("OpenUnmixVocals"), computeUnits: "cpuOnly", measuredDevices: nil),
                .init(model: "YAMNet", revision: MusicSourceModel.manifest?.revision ?? "Unavailable",
                    compiledBytes: size("YAMNet"), computeUnits: "cpuOnly", measuredDevices: nil),
                .init(model: "Basic Pitch", revision: TranscribedMusic.revision,
                    compiledBytes: size("BasicPitch"), computeUnits: "cpuOnly", measuredDevices: nil),
                .init(model: "MTG-Jamendo MERT probes", revision: MusicTagModel.manifest?.revision ?? "Unavailable",
                    compiledBytes: size("MusicTags"), computeUnits: "cpuOnly", measuredDevices: nil)
            ], supported: repertoire, unavailable: unavailable, training: MusicTagModel.manifest,
            soundSourceTraining: MusicSourceModel.manifest, fragmentProjection: FragmentRetrieval.report, vocalBenchmark: VocalBenchmark.bundled, device: IntelligenceDeviceReport(),
            index: snapshot, backgroundStatus: IntelligenceBackgroundAnalysis.shared.status,
            backgroundSession: IntelligenceBackgroundAnalysis.shared.lastSession,
            lastInterruption: IntelligenceBackgroundAnalysis.shared.lastInterruption,
            libraryTracks: owner.tracks.count, libraryScanError: owner.intelligenceLibraryError,
            historyWithMERT: (owner.listeningTelemetry.sessions ?? []).filter {
                owner.intelligenceAnalyses[$0.filename]?.embedding.isEmpty == false
            }.count, profile: profile(), recommendations: comparison, track: inspection)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(report)
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("metal-diagnostics-\(UUID()).json")
            try data.write(to: file, options: .atomic)
            let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            sheet.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
            sheet.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: file) }
            present(sheet, animated: true)
        } catch {
            let alert = UIAlertController(title: "Could not export diagnostic report", message: error.localizedDescription, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { rows.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows[section].1.count }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { rows[section].0 }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = rows[indexPath.section].1[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "diagnostic") ?? UITableViewCell(style: .default, reuseIdentifier: "diagnostic")
        var content = cell.defaultContentConfiguration()
        content.text = row.0
        content.secondaryText = row.1
        content.secondaryTextProperties.numberOfLines = 0
        cell.contentConfiguration = content
        cell.accessoryType = row.2 == nil ? .none : .disclosureIndicator
        cell.selectionStyle = row.2 == nil ? .none : .default
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        rows[indexPath.section].1[indexPath.row].2?()
    }
}
