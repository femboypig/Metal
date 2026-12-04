import Library
import Core
import SwiftUI

/// A local cache keyed by file signature. Opening or importing Lyrics updates it
/// independently of audio indexing and of the lyric embedding model.
actor VibeLanguageIndex {
    static let shared = VibeLanguageIndex()
    private struct Entry: Codable {
        let bytes: Int
        let date: Double
        let evidence: VibeLanguageEvidence
        func matches(_ signature: (fileSize: Int, modificationDate: Double)) -> Bool {
            bytes == signature.fileSize && date == signature.modificationDate
        }
    }

    private let file = LyricsService.defaultDirectory.appendingPathComponent("vibe-languages-v1.json")
    private lazy var entries: [String: Entry] = {
        if case let .found(value) = LocalStateFiles.read([String: Entry].self, at: file) { return value }
        return [:]
    }()

    func record(_ document: LyricsDocument, at url: URL) -> VibeLanguageEvidence {
        let evidence = VibeLanguageEvidence.classify(document)
        let signature = Track.fileSignature(for: url)
        if signature.fileSize >= 0 {
            entries[url.lastPathComponent] = Entry(bytes: signature.fileSize, date: signature.modificationDate, evidence: evidence)
            LocalStateFiles.save(entries, at: file)
        }
        return evidence
    }

    func catalog(_ urls: [URL]) async throws -> [String: VibeLanguageEvidence] {
        let store = LyricsService.shared.store
        let hasSavedLyrics = (try? FileManager.default.contentsOfDirectory(atPath: store.directory.path))?
            .contains { $0.count == 69 && $0.hasSuffix(".json") } == true
        var results: [String: VibeLanguageEvidence] = [:]
        var changed = false
        defer { if changed { LocalStateFiles.save(entries, at: file) } }
        for url in urls {
            try Task.checkCancellation()
            let signature = Track.fileSignature(for: url)
            guard signature.fileSize >= 0 else { continue }
            let name = url.lastPathComponent
            if let cached = entries[name], cached.matches(signature) {
                results[name] = cached.evidence
                continue
            }
            let document: LyricsDocument?
            if hasSavedLyrics, let id = try? LyricsService.identity(url), let saved = await store.resolved(id) {
                document = saved
            } else {
                try Task.checkCancellation()
                document = LyricsService.embeddedDocument(url)
            }
            try Task.checkCancellation()
            let evidence = entries[name].flatMap { $0.matches(signature) ? $0.evidence : nil }
                ?? VibeLanguageEvidence.classify(document)
            entries[name] = Entry(bytes: signature.fileSize, date: signature.modificationDate, evidence: evidence)
            results[name] = evidence
            changed = true
        }
        return results
    }
}

struct VibeCustomizationScreen: View {
    @State var activity: PulseActivity?
    @State var character: PulseVibe
    @State var language: PulseLyricsLanguage?
    let close: () -> Void
    let apply: (PulseVibe, PulseCustomization) async -> Void
    @State private var applyTask: Task<Void, Never>?
    @ScaledMetric(relativeTo: .title2) private var titleSize = 29.0
    @ScaledMetric(relativeTo: .body) private var cardHeight = 105.0

    private let ink = Color(red: 0.065, green: 0.051, blue: 0.072)
    private let pink = Color(red: 0.93, green: 0.76, blue: 0.96)

    init(activity: PulseActivity?, character: PulseVibe, language: PulseLyricsLanguage?,
         close: @escaping () -> Void, apply: @escaping (PulseVibe, PulseCustomization) async -> Void) {
        _activity = State(initialValue: activity)
        _character = State(initialValue: character)
        _language = State(initialValue: language)
        self.close = close
        self.apply = apply
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack {
                    VStack(spacing: 25) {
                        header
                        section("Activity") {
                            HStack(spacing: 9) {
                                ForEach(PulseActivity.allCases, id: \.self) { value in
                                    pill(value.rawValue, symbol: activityIcon(value), selected: activity == value) {
                                        activity = activity == value ? nil : value
                                    }
                                }
                            }
                        }
                        section("Character") {
                            HStack(spacing: 8) {
                                characterCard(.favorites, title: "Favorite", emblem: .heart)
                                characterCard(.discover, title: "Unfamiliar", emblem: .star)
                                characterCard(.rediscover, title: "Rediscover", emblem: .bolt)
                            }
                        }
                        section("Language") {
                            HStack(spacing: 9) {
                                ForEach(PulseLyricsLanguage.allCases, id: \.self) { value in
                                    pill(value.rawValue, selected: language == value) {
                                        language = language == value ? nil : value
                                    }
                                }
                            }
                        }
                    }
                    .padding(.top, 40)
                    .padding(.bottom, 30)
                    .frame(maxWidth: 450)
                    .padding(.horizontal, 22)
                }
            }
            Button {
                let draft = PulseCustomization(activity: activity, language: language)
                let selected = character
                applyTask = Task { @MainActor in
                    await apply(selected, draft)
                    if !Task.isCancelled { applyTask = nil }
                }
            } label: {
                HStack(spacing: 8) {
                    if applyTask != nil { ProgressView().tint(ink) }
                    Text(applyTask == nil ? "Apply" : "Checking lyrics…")
                        .font(.system(.headline, design: .default))
                }
                .foregroundColor(ink)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Capsule().fill(LinearGradient(colors: [
                    Color(red: 0.93, green: 0.90, blue: 0.95),
                    Color(red: 0.78, green: 0.74, blue: 0.82)
                ], startPoint: .top, endPoint: .bottom)))
                .overlay(Capsule().strokeBorder(.white.opacity(0.55), lineWidth: 0.7))
            }
            .buttonStyle(.plain)
            .disabled(applyTask != nil)
            .frame(maxWidth: 430)
            .padding(.horizontal, 32)
            .padding(.top, 12)
            .padding(.bottom, 15)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                LinearGradient(colors: [Color(red: 0.09, green: 0.075, blue: 0.10), ink, .black.opacity(0.94)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [Color(red: 0.29, green: 0.12, blue: 0.27).opacity(0.52), .clear],
                    center: UnitPoint(x: 0.52, y: 0.37), startRadius: 2, endRadius: 255)
                RadialGradient(colors: [Color(red: 0.25, green: 0.13, blue: 0.28).opacity(0.32), .clear],
                    center: .bottom, startRadius: 8, endRadius: 195)
            }.ignoresSafeArea()
        }
        .overlay(alignment: .topTrailing) {
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 29, height: 29)
                    .background(Circle().fill(.white.opacity(0.10)))
                    .overlay(Circle().strokeBorder(.white.opacity(0.11), lineWidth: 1))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .padding(.top, 6)
            .padding(.trailing, 10)
        }
        .preferredColorScheme(.dark)
        .onDisappear { applyTask?.cancel() }
    }

    private var header: some View {
        Text("Customize Your Vibe")
            .font(.custom("Georgia-Bold", size: titleSize, relativeTo: .title2))
            .foregroundColor(.white)
            .multilineTextAlignment(.center)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 12)
            .padding(.bottom, 1)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 11) {
            Text(title)
                .font(.system(.subheadline))
                .foregroundColor(Color(red: 0.73, green: 0.67, blue: 0.75))
                .accessibilityAddTraits(.isHeader)
            content().disabled(applyTask != nil)
        }
    }

    private func activityIcon(_ activity: PulseActivity) -> String {
        switch activity {
        case .night: return "moon.fill"
        case .focus: return "scope"
        case .walk: return "figure.walk"
        }
    }

    private func pill(_ title: String, symbol: String? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
                Text(title)
            }
            .font(.system(.footnote, design: .default).weight(.medium))
            .foregroundColor(.white)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background { surface(Capsule(), selected: selected) }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func characterCard(_ vibe: PulseVibe, title: String, emblem: VibeEmblem.Kind) -> some View {
        let selected = character == vibe
        return Button {
            character = selected ? .forYou : vibe
        } label: {
            VStack(spacing: 7) {
                VibeEmblem(kind: emblem)
                    .frame(width: 50, height: 50)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(.footnote, design: .default).weight(.medium))
                    .multilineTextAlignment(.center)
                    .foregroundColor(.white)
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: cardHeight)
            .background { surface(RoundedRectangle(cornerRadius: 16, style: .continuous), selected: selected) }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func surface<S: InsettableShape>(_ shape: S, selected: Bool) -> some View {
        shape.fill(LinearGradient(colors: selected ? [
            Color(red: 0.24, green: 0.15, blue: 0.28), Color(red: 0.14, green: 0.09, blue: 0.17)
        ] : [.white.opacity(0.083), .white.opacity(0.043)], startPoint: .top, endPoint: .bottom))
        .overlay(shape.strokeBorder(selected ? pink : .white.opacity(0.045), lineWidth: selected ? 1.6 : 1))
        .shadow(color: selected ? pink.opacity(0.36) : .clear, radius: 5)
    }
}

private struct VibeEmblem: View {
    enum Kind { case heart, star, bolt }
    let kind: Kind

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 50
            var context = context
            context.scaleBy(x: scale, y: scale)
            let colors: [Color]
            let points: [(CGFloat, CGFloat)]
            let facets: [[(CGFloat, CGFloat)]]
            switch kind {
            case .heart:
                colors = [Color(red: 1, green: 0.42, blue: 0.32), .red, Color(red: 0.45, green: 0.015, blue: 0.08)]
                points = [(5, 25), (7, 11), (13, 5), (21, 5), (26, 13), (31, 5), (41, 5), (47, 11), (47, 20), (41, 29), (29, 37), (25, 48), (21, 34), (11, 28)]
                facets = [[(7, 11), (21, 5), (26, 13), (24, 30)], [(26, 13), (41, 5), (39, 20), (24, 30)], [(7, 11), (11, 28), (24, 30)]]
            case .star:
                colors = [Color(red: 1, green: 0.90, blue: 0.46), Color(red: 1, green: 0.66, blue: 0.12), Color(red: 0.61, green: 0.28, blue: 0.02)]
                points = [(24, 2), (30, 17), (47, 24), (31, 29), (24, 48), (18, 30), (2, 24), (17, 18)]
                facets = [[(24, 2), (24, 24), (2, 24), (17, 18)], [(47, 24), (24, 24), (24, 48), (31, 29)]]
            case .bolt:
                colors = [Color(red: 0.79, green: 1, blue: 0.63), Color(red: 0.21, green: 0.92, blue: 0.42), Color(red: 0, green: 0.38, blue: 0.25)]
                points = [(8, 8), (46, 5), (33, 17), (25, 20), (42, 19), (7, 46), (20, 27), (10, 26), (23, 16), (4, 17)]
                facets = [[(8, 8), (46, 5), (23, 16), (4, 17)], [(25, 20), (42, 19), (20, 27), (10, 26)], [(20, 27), (42, 19), (7, 46)]]
            }
            func path(_ vertices: [(CGFloat, CGFloat)]) -> Path {
                Path { path in
                    path.addLines(vertices.map { CGPoint(x: $0.0, y: $0.1) })
                    path.closeSubpath()
                }
            }
            let outline = path(points)
            context.fill(outline, with: .linearGradient(Gradient(colors: colors),
                startPoint: CGPoint(x: 10, y: 4), endPoint: CGPoint(x: 40, y: 45)))
            for (index, vertices) in facets.enumerated() {
                let light = index.isMultiple(of: 2) ? Color.white.opacity(0.58) : colors[2].opacity(0.75)
                context.fill(path(vertices), with: .linearGradient(Gradient(colors: [light, .clear]),
                    startPoint: CGPoint(x: 30, y: 5), endPoint: CGPoint(x: 12, y: 43)))
            }
            context.stroke(outline, with: .color(colors[0].opacity(0.72)), lineWidth: 0.6)
        }
        .shadow(color: .black.opacity(0.4), radius: 3, y: 2)
    }
}
