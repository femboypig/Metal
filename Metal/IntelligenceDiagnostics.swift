import UIKit
import SwiftUI
import Darwin

extension ViewController {
    func showMetalIntelligence() {
        ensureIntelligenceLibrarySubmitted()
        let controller = MetalIntelligenceController(owner: self)
        controller.modalPresentationStyle = .pageSheet
        if let sheet = controller.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
        }
        present(controller, animated: true)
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

private struct IntelligenceDiagnosticReport: Encodable {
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
    let lastBackgroundCheckpointAt: Date?
    let lastInterruption: IntelligenceBackgroundAnalysis.Session?
    let libraryTracks: Int
    let libraryScanError: String?
    let historyWithMERT: Int
    let profile: IntelligenceProfileReport
    let recommendations: IntelligenceRankComparison?
    var vocalMelody: VocalMelodyReport?
}

private struct VocalMelodyReport: Encodable {
    let trackID: String
    let source = "YIN on the Open-Unmix estimated vocal stem"
    let windows: [VocalAnalysis.Window]

    var timeline: [Point] {
        windows.flatMap { window in
            (window.pitch?.contour ?? []).map { frame in
                Point(seconds: window.start + frame.time - Double(VocalSeparator.fftSize / 2) / VocalSeparator.sampleRate,
                    hertz: frame.hertz)
            }
        }.sorted { $0.seconds < $1.seconds }
    }

    struct Point: Codable {
        let seconds: Double
        let hertz: Float
    }

    enum CodingKeys: String, CodingKey { case trackID, source, timeline }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(trackID, forKey: .trackID)
        try container.encode(source, forKey: .source)
        try container.encode(timeline, forKey: .timeline)
    }
}

private final class MetalIntelligenceController: UIViewController {
    private weak var owner: ViewController?
    private let screen = MetalIntelligenceScreenState()
    private var timer: Timer?
    private var nextTasteRefresh = Date.distantPast
    private var exporting = false {
        didSet { screen.exporting = exporting }
    }

    init(owner: ViewController) {
        self.owner = owner
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        let background = owner?.primaryBackgroundColor() ?? .systemBackground
        view.backgroundColor = background
        let host = UIHostingController(rootView: MetalIntelligenceScreen(state: screen,
            background: Color(uiColor: background), textColor: owner?.primaryTextColor() ?? .label,
            share: { [weak self] in self?.export() }, close: { [weak self] in self?.dismiss(animated: true) },
            changeMood: { [weak self] mood in self?.owner?.setIntelligenceMood(mood) ?? false }))
        addChild(host)
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        host.didMove(toParent: self)
        updateSnapshot()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        nextTasteRefresh = .distantPast
        updateSnapshot()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.updateSnapshot() }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        timer?.invalidate()
        timer = nil
    }

    private func updateSnapshot() {
        guard let owner else { return }
        let status = MetalIntelligenceScreenStatus(stats: owner.intelligenceIndexer.snapshot(),
            libraryCount: owner.tracks.count, scanError: owner.intelligenceLibraryError != nil,
            backgroundStatus: IntelligenceBackgroundAnalysis.shared.status)
        let now = Date()
        if status.showsTaste && (!screen.status.showsTaste || now >= nextTasteRefresh) {
            let lines = IntelligenceTasteLines.make(events: owner.listeningTelemetry.sessions ?? [],
                analyses: owner.intelligenceAnalyses, thresholds: MusicTagModel.manifest?.classificationThresholds ?? [:],
                now: now.timeIntervalSince1970)
            if screen.tasteLines != lines { screen.tasteLines = lines }
            nextTasteRefresh = now.addingTimeInterval(15)
        }
        if screen.status != status { screen.status = status }
    }

    private var unavailable: [String] {
        let supported = Set(repertoire)
        let requested = [
            "mood/theme": ["melancholic", "nostalgic", "sad", "happy", "euphoric", "anxious", "aggressive", "romantic", "serene", "tense", "dark", "atmospheric"],
            "genre": ["pop", "rock", "hiphop", "rap", "trap", "electronic", "house", "techno", "ambient", "phonk", "indie", "alternative", "metal", "punk", "jazz", "classical", "rnb", "soul", "experimental"],
            "instrument": ["acousticguitar", "electricguitar", "bass", "synthesizer", "piano", "keyboard", "strings", "brass", "drums", "drummachine", "percussion", "voice"]
        ]
        let missing = requested.sorted { $0.key < $1.key }.compactMap { group, labels -> String? in
            let absent = labels.filter { label in
                let id = (label == "atmospheric" ? "genre" : group) + "---" + label
                return !supported.contains(id)
            }
            return absent.isEmpty ? nil : group + ": " + absent.joined(separator: ", ")
        }
        return missing + [
        "Emotion labels without qualified models, within-track valence dynamics and lyric–audio emotion alignment",
        "Lead/backing-vocal separation, singing technique and vocal processing",
        "Slowed/sped-up, reverb time, compression ratio, live/studio verification",
        "Loudness for unrecognized channel layouts, true peak outside 8–384 kHz or above 32 PCM channels, lead-melody separation, perceived groove, syncopation outside a reliable binary beat grid",
        "Semantic intro/verse/chorus/bridge/drop labels",
        "Measured CPU/GPU/Neural Engine placement (requires device Instruments)"
        ]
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

    private func profile(_ state: MetalIntelligence.Profile, events: [ListeningSessionEvent]) -> IntelligenceProfileReport {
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
            clusters: ["long-term": state.longTerm.count, "recent": state.recent.count,
                "time": state.context.count, "negative": state.negative.count,
                "session": state.session.count, "fragment": state.fragments.count,
                "semantic": state.semantic.count, "semantic negative": state.semanticNegative.count],
            completionTraining: state.completionHead.trainingCounts, skipTraining: state.skipHead.trainingCounts,
            descriptorPreferences: state.musicTaste, sessionEvents: state.sessionEvents,
            hour: state.hour,
            weekday: state.weekday,
            replayedFragments: replays, changes: history)
    }

    private func export() {
        guard let owner, presentedViewController == nil, !exporting else { return }
        exporting = true
        let work = owner.intelligenceComparisonWork()
        let catalog = owner.intelligenceAnalyses
        let events = owner.listeningTelemetry.sessions ?? []
        let trackID = owner.currentPlaybackTrack()?.url.lastPathComponent
        guard let trackID else {
            prepareExport(work: work, catalog: catalog, events: events, melody: nil)
            return
        }
        var started = false
        let proceed: (VocalMelodyReport?) -> Void = { [weak self] melody in
            guard !started else { return }
            started = true
            self?.prepareExport(work: work, catalog: catalog, events: events, melody: melody)
        }
        owner.intelligenceIndexer.loadDetails(id: trackID) { analysis in
            let windows = analysis?.survey?.vocal?.windows.filter { $0.pitch?.contour?.isEmpty == false } ?? []
            proceed(windows.isEmpty ? nil : VocalMelodyReport(trackID: trackID, windows: windows))
        }
        // An optional track read must not hold up the report during inference.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { proceed(nil) }
    }

    private func prepareExport(work: @escaping () -> IntelligenceRankingContext,
                               catalog: [String: IntelligenceAnalysis], events: [ListeningSessionEvent],
                               melody: VocalMelodyReport?) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let context = work()
            let comparison = context.comparison()
            DispatchQueue.main.async {
                guard let self else { return }
                self.exporting = false
                guard self.viewIfLoaded?.window != nil else { return }
                self.share(profile: context.profile, comparison: comparison, events: events, catalog: catalog, melody: melody)
            }
        }
    }

    private func share(profile snapshotProfile: MetalIntelligence.Profile, comparison: IntelligenceRankComparison,
                       events: [ListeningSessionEvent], catalog: [String: IntelligenceAnalysis], melody: VocalMelodyReport?) {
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
            lastBackgroundCheckpointAt: IntelligenceBackgroundAnalysis.shared.lastBackgroundCheckpointAt
                ?? snapshot.lastBackgroundCheckpointAt,
            lastInterruption: IntelligenceBackgroundAnalysis.shared.lastInterruption,
            libraryTracks: owner.tracks.count, libraryScanError: owner.intelligenceLibraryError,
            historyWithMERT: events.filter { catalog[$0.filename]?.embedding.isEmpty == false }.count,
            profile: profile(snapshotProfile, events: events), recommendations: comparison, vocalMelody: melody)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(report)
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("metal-diagnostics-\(UUID()).json")
            try data.write(to: file, options: .atomic)
            let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = view
            sheet.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.maxX - 40,
                y: view.safeAreaInsets.top + 28, width: 32, height: 32)
            sheet.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: file) }
            present(sheet, animated: true)
        } catch {
            let alert = UIAlertController(title: "Could not export diagnostic report", message: error.localizedDescription, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        }
    }

}

private struct MetalIntelligenceScreenStatus: Equatable {
    let fraction: Double?
    let subtitle: String
    let detail: String
    var showsTaste = false

    init(stats: IntelligenceIndexStats, libraryCount: Int, scanError: Bool, backgroundStatus: String) {
        if scanError || stats.storageError != nil {
            fraction = nil
            subtitle = "Your library is temporarily unavailable."
            detail = "Indexing will retry when your music is available."
        } else if libraryCount == 0 && stats.submittedFiles == 0 {
            fraction = nil
            subtitle = "Add music to start indexing."
            detail = ""
        } else if stats.queueReady != true {
            fraction = nil
            subtitle = "Preparing your music library."
            detail = ""
        } else {
            let eligible = max(0, stats.total - stats.skipped.count)
            let complete = min(eligible, stats.completedTracks ?? 0)
            let remaining = max(0, eligible - complete)
            let stage = stats.visibleProgress
            fraction = stage?.fraction
            if remaining == 0 {
                if eligible == 0 { subtitle = "No tracks could be indexed." }
                else {
                    showsTaste = true
                    subtitle = "Indexing complete."
                }
                detail = ""
            } else if stats.workerState == "Failed" {
                subtitle = "Some tracks could not be indexed."
                detail = "\(remaining) tracks remaining"
            } else {
                subtitle = stats.pauseReason.map { "Paused · " + $0 }
                    ?? stage?.name ?? "Analyzing your music library."
                let tracks = remaining == 1 ? "1 track remaining" : "\(remaining) tracks remaining"
                if backgroundStatus.hasPrefix("Running") {
                    detail = tracks + "  ·  Background session active"
                } else if backgroundStatus.hasPrefix("Queued") {
                    detail = tracks + "  ·  Waiting for iOS"
                } else {
                    detail = tracks
                }
            }
        }
    }
}

@MainActor
private final class MetalIntelligenceScreenState: ObservableObject {
    @Published var status = MetalIntelligenceScreenStatus(stats: IntelligenceIndexStats(), libraryCount: 0,
        scanError: false, backgroundStatus: "")
    @Published var exporting = false
    @Published var tasteLines: [String] = []
}

private struct MetalIntelligenceScreen: View {
    @ObservedObject var state: MetalIntelligenceScreenState
    let background: Color
    let textColor: UIColor
    let share: () -> Void
    let close: () -> Void
    let changeMood: (PulseMood?) -> Bool
    @State private var unavailableMood: PulseMood?
    @AppStorage(PulseMood.preferenceKey) private var mood = ""
    @ScaledMetric(relativeTo: .title) private var titleSize = 29.0
    @ScaledMetric(relativeTo: .title2) private var sectionSize = 22.5
    @ScaledMetric(relativeTo: .body) private var bodySize = 14.0
    @ScaledMetric(relativeTo: .title2) private var tasteLeadSize = 24.0
    @ScaledMetric(relativeTo: .body) private var tasteDetailSize = 17.0
    @ScaledMetric(relativeTo: .largeTitle) private var percentSize = 27.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var paper: Color { Color(uiColor: textColor) }
    private var secondary: Color { paper.opacity(0.68) }
    private let pink = Color(red: 1, green: 0.49, blue: 0.96)
    private let purple = Color(red: 0.52, green: 0.17, blue: 0.98)

    var body: some View {
        GeometryReader { geometry in
            let unit = min(1.14, max(0.82, geometry.size.width / 390))
            let waveCenter = geometry.size.height / 2 - 36 * unit
            ZStack(alignment: .top) {
                ScrollView {
                    Group {
                        if #available(iOS 16.0, *) {
                            IntelligenceScreenLayout(viewportHeight: geometry.size.height,
                                                     waveCenter: waveCenter, spacing: 16 * unit) {
                                pageHeading(unit: unit)
                                waveSection(unit: unit)
                                indexingSection(unit: unit, width: geometry.size.width)
                                customize
                            }
                        } else {
                            VStack(spacing: 16 * unit) {
                                pageHeading(unit: unit)
                                waveSection(unit: unit)
                                indexingSection(unit: unit, width: geometry.size.width)
                                customize
                                Spacer(minLength: 24 * unit)
                            }
                            .padding(.top, max(78, waveCenter - 210 * unit))
                            .frame(minHeight: geometry.size.height)
                        }
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 470)
                    .frame(maxWidth: .infinity)
                }
                toolbar
            }
        }
        .background(background.ignoresSafeArea())
        .foregroundStyle(paper)
        .alert("Mood unavailable", isPresented: Binding(
            get: { unavailableMood != nil }, set: { if !$0 { unavailableMood = nil } })) {
            Button("OK", role: .cancel) { unavailableMood = nil }
        } message: {
            Text("No imported tracks have the \(unavailableMood?.rawValue ?? "selected") mood tag, and automatic detection is unavailable for it.")
        }
    }

    private func pageHeading(unit: CGFloat) -> some View {
        VStack(spacing: 8 * unit) {
            heading("Metal Intelligence", size: titleSize * unit)
            Text("Metal learns your music to make Your Vibe more personal.")
                .font(.system(size: bodySize * unit, weight: .medium))
                .lineSpacing(2)
                .foregroundStyle(secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 250 * unit)
                .padding(.horizontal, 20)
        }
    }

    private func waveSection(unit: CGFloat) -> some View {
        wave
            .frame(height: 204 * unit)
            .accessibilityHidden(true)
    }

    @ViewBuilder private func indexingSection(unit: CGFloat, width: CGFloat) -> some View {
        if state.status.showsTaste {
            tasteSection(unit: unit)
        } else {
            VStack(spacing: 0) {
                heading("Indexing Library", size: sectionSize * unit)
                progress(unit: unit)
                    .padding(.top, 8 * unit)
                    .padding(.horizontal, max(26, width * 0.124))
                progressNote(unit: unit)
            }
        }
    }

    private func tasteSection(unit: CGFloat) -> some View {
        let lead = state.tasteLines.first ?? "Your taste takes shape as you listen."
        let details = state.tasteLines.dropFirst()
        return VStack(alignment: .leading, spacing: 10 * unit) {
            Text("Your Taste")
                .font(.system(size: tasteDetailSize, weight: .semibold))
                .foregroundStyle(secondary)
                .accessibilityAddTraits(.isHeader)
            Text(lead)
                .font(editorialFont(size: tasteLeadSize))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            if !details.isEmpty {
                Rectangle()
                    .fill(paper.opacity(0.16))
                    .frame(height: 1)
                    .padding(.vertical, 3 * unit)
                    .accessibilityHidden(true)
                ForEach(details, id: \.self) { observation in
                    Text(observation)
                        .font(.system(size: tasteDetailSize, weight: .medium))
                        .foregroundStyle(paper.opacity(0.82))
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: 350, alignment: .leading)
        .padding(.horizontal, 32 * unit)
    }

    @ViewBuilder private var wave: some View {
        if IntelligenceWaveView.isAvailable {
            IntelligenceWaveSurface()
        } else {
            IntelligenceWaveOutline()
                .fill(RadialGradient(colors: [Color(red: 0.15, green: 0.025, blue: 0.19), purple, pink],
                    center: .top, startRadius: 16, endRadius: 210))
                .overlay {
                    IntelligenceWaveOutline().stroke(
                        LinearGradient(colors: [purple, pink], startPoint: .topTrailing, endPoint: .bottomLeading),
                        lineWidth: 0.65)
                }
                .shadow(color: purple.opacity(0.55), radius: 19)
        }
    }

    private func heading(_ title: String, size: CGFloat) -> some View {
        Text(title)
            .font(editorialFont(size: size))
            .tracking(-0.65)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 20)
            .accessibilityAddTraits(.isHeader)
    }

    private func editorialFont(size: CGFloat) -> Font {
        .custom(UIFont(name: "Fraunces72pt-Bold", size: size)?.fontName ?? "Georgia-Bold", fixedSize: size)
    }

    private var toolbar: some View {
        HStack {
            IntelligenceToolbarButton(symbol: "xmark", label: "Close Metal Intelligence", tint: textColor, action: close)
                .frame(width: 44, height: 44)
            Spacer()
            IntelligenceToolbarButton(symbol: "square.and.arrow.up", label: "Share diagnostic report",
                tint: textColor, exporting: state.exporting, action: share)
                .frame(width: 44, height: 44)
                .overlay {
                    if state.exporting {
                        ProgressView().tint(paper).controlSize(.small)
                            .frame(width: 44, height: 44, alignment: .center)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        }
        .padding(.horizontal, 14)
        .padding(.top, 22)
    }

    private func progress(unit: CGFloat) -> some View {
        let fraction = state.status.fraction
        let percent = fraction.map { "\(Int($0 * 100))%" } ?? "—"
        return VStack(spacing: 13 * unit) {
            Text(state.status.subtitle)
                .font(.system(size: bodySize * unit))
                .foregroundStyle(secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(percent)
                .font(.system(size: percentSize * unit, weight: .heavy).monospacedDigit())
                .tracking(-0.6)
                .foregroundStyle(fraction == nil ? secondary : paper)
            GeometryReader { geometry in
                let height = geometry.size.height
                let width = geometry.size.width
                let fill = width * (fraction ?? 0)
                ZStack(alignment: .leading) {
                    Capsule().fill(paper.opacity(0.13))
                    Capsule()
                        .fill(LinearGradient(colors: [purple, Color(red: 0.86, green: 0.22, blue: 0.99), pink],
                            startPoint: .leading, endPoint: .trailing))
                        .frame(width: fill, height: height)
                }
                .clipShape(Capsule())
            }
            .frame(height: 15)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: fraction)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.status.subtitle)
        .accessibilityValue(fraction == nil ? "Progress unavailable" : percent)
    }

    @ViewBuilder private func progressNote(unit: CGFloat) -> some View {
        if !state.status.detail.isEmpty {
            Text(state.status.detail)
                .font(.system(size: bodySize * unit * 0.94))
                .foregroundStyle(secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .padding(.top, 13 * unit)
        }
    }

    private var customize: some View {
        Menu {
            Section("By Mood") {
                ForEach(PulseMood.allCases, id: \.self) { choice in
                    Button { if !changeMood(choice) { unavailableMood = choice } } label: {
                        Label(choice.rawValue, systemImage: mood == choice.rawValue ? "checkmark" : choice.symbol)
                    }
                }
            }
            Button { _ = changeMood(nil) } label: {
                Label("Reset", systemImage: "arrow.counterclockwise")
            }
            .accessibilityHint("Use your selected Your Vibe mode.")
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(LinearGradient(colors: [pink, purple], startPoint: .topTrailing, endPoint: .bottomLeading))
                    .accessibilityHidden(true)
                Text(mood.isEmpty ? "Customize" : mood)
                    .font(.system(size: bodySize, weight: .medium))
            }
            .padding(.horizontal, 17)
            .padding(.vertical, 9)
            .frame(minHeight: 42)
            .background(LinearGradient(colors: [purple.opacity(0.14), paper.opacity(0.08)],
                startPoint: .leading, endPoint: .trailing), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Customize")
        .accessibilityValue(mood.isEmpty ? "Your Vibe" : mood)
    }
}

@available(iOS 16.0, *)
private struct IntelligenceScreenLayout: Layout {
    let viewportHeight: CGFloat
    let waveCenter: CGFloat
    let spacing: CGFloat

    private func positions(in width: CGFloat?, subviews: Subviews) -> (sizes: [CGSize], top: [CGFloat], height: CGFloat) {
        let proposal = ProposedViewSize(width: width, height: nil)
        let sizes = subviews.map { $0.sizeThatFits(proposal) }
        let waveTop = max(78 + sizes[0].height + spacing, waveCenter - sizes[1].height / 2)
        let indexingTop = waveTop + sizes[1].height + spacing
        let indexingBottom = indexingTop + sizes[2].height
        let gap = max(2 * spacing, (viewportHeight - indexingBottom - sizes[3].height) / 2)
        let customizeTop = indexingBottom + gap
        return (sizes, [waveTop - spacing - sizes[0].height, waveTop, indexingTop, customizeTop],
                max(viewportHeight, customizeTop + sizes[3].height + gap))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let layout = positions(in: proposal.width, subviews: subviews)
        return CGSize(width: proposal.width ?? layout.sizes.map(\.width).max() ?? 0, height: layout.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = positions(in: bounds.width, subviews: subviews)
        for index in subviews.indices {
            subviews[index].place(at: CGPoint(x: bounds.midX, y: bounds.minY + layout.top[index]),
                                  anchor: .top, proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}

private struct IntelligenceToolbarButton: UIViewRepresentable {
    let symbol: String
    let label: String
    let tint: UIColor
    var exporting = false
    let action: () -> Void

    final class Coordinator {
        var action: () -> Void

        init(action: @escaping () -> Void) {
            self.action = action
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.addAction(UIAction { [weak coordinator = context.coordinator] _ in
            coordinator?.action()
        }, for: .touchUpInside)
        button.accessibilityLabel = label
        var configuration: UIButton.Configuration
        if #available(iOS 26.0, *) {
            configuration = .glass()
        } else {
            configuration = .tinted()
        }
        configuration.cornerStyle = .capsule
        configuration.baseForegroundColor = tint
        configuration.image = UIImage(systemName: symbol)
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)
        button.configuration = configuration
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.action = action
        if (button.configuration?.image == nil) != exporting {
            button.configuration?.image = exporting ? nil : UIImage(systemName: symbol)
        }
        button.isUserInteractionEnabled = !exporting
        button.accessibilityLabel = exporting ? "Preparing report" : label
    }
}

private struct IntelligenceWaveSurface: UIViewRepresentable {
    func makeUIView(context: Context) -> IntelligenceWaveView { IntelligenceWaveView() }
    func updateUIView(_ uiView: IntelligenceWaveView, context: Context) {}
}

private struct IntelligenceWaveOutline: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = rect.width / 941
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.midX + (x - 470) * scale, y: rect.midY + (y - 682) * scale)
        }
        var path = Path()
        path.move(to: point(460, 507))
        path.addCurve(to: point(607, 620), control1: point(532, 506), control2: point(559, 612))
        path.addCurve(to: point(712, 755), control1: point(676, 625), control2: point(694, 682))
        path.addCurve(to: point(598, 843), control1: point(732, 822), control2: point(675, 876))
        path.addCurve(to: point(432, 818), control1: point(528, 811), control2: point(496, 788))
        path.addCurve(to: point(269, 803), control1: point(375, 849), control2: point(312, 854))
        path.addCurve(to: point(268, 678), control1: point(213, 750), control2: point(192, 700))
        path.addCurve(to: point(376, 579), control1: point(336, 663), control2: point(353, 635))
        path.addCurve(to: point(460, 507), control1: point(396, 528), control2: point(427, 507))
        path.closeSubpath()
        return path
    }
}
