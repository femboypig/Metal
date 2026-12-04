#if os(iOS)
import SwiftUI
import Match
import Core
import Audio

package struct Customize: View {
    @State private var character: Mode
    @State private var settings: Settings
    let close: () -> Void
    let change: (Mode, Settings) -> Void
    @ScaledMetric(relativeTo: .title2) private var titleSize = 29.0
    @ScaledMetric(relativeTo: .body) private var cardHeight = 114.0

    package init(character: Mode, settings: Settings,
                 close: @escaping () -> Void, change: @escaping (Mode, Settings) -> Void) {
        _character = State(initialValue: character)
        _settings = State(initialValue: settings)
        self.close = close
        self.change = change
    }

    package var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 21) {
                    Text("Customize Your Vibe")
                        .font(.custom("Georgia-Bold", size: titleSize, relativeTo: .title2))
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.horizontal, 12)
                    section("by activity") {
                        HStack(spacing: 8) {
                            ForEach(Activity.allCases, id: \.self) { value in
                                pill(value.rawValue, symbol: activityIcon(value), selected: settings.activity == value) {
                                    settings.activity = settings.activity == value ? nil : value
                                    change(character, settings)
                                }
                            }
                        }
                    }
                    section("by character") {
                        HStack(spacing: 8) {
                            characterCard(.favorites, title: "Favorite", emblem: .heart)
                            characterCard(.discover, title: "Unfamiliar", emblem: .star)
                            characterCard(.rediscover, title: "Rediscover", emblem: .bolt)
                        }
                    }
                    section("by mood") {
                        HStack(spacing: 5) {
                            ForEach(Mood.allCases, id: \.self) { mood in
                                moodButton(mood)
                            }
                        }
                    }
                    section("by language") {
                        HStack(spacing: 8) {
                            ForEach(TrackLanguage.allCases, id: \.self) { value in
                                pill(value.rawValue, selected: settings.language == value) {
                                    settings.language = settings.language == value ? nil : value
                                    change(character, settings)
                                }
                            }
                        }
                    }
                    Spacer(minLength: 4)
                    Button {
                        character = .forYou
                        settings = Settings()
                        change(character, settings)
                    } label: {
                        Text("Reset")
                            .font(.system(.subheadline, design: .rounded).weight(.bold))
                            .foregroundStyle(Color(uiColor: .systemBackground))
                            .frame(maxWidth: .infinity, minHeight: 47)
                            .background(Capsule().fill(Color.primary))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 12)
                }
                .padding(.top, 47)
                .padding(.bottom, 14)
                .frame(maxWidth: 450, minHeight: proxy.size.height, alignment: .top)
                .padding(.horizontal, 17)
                .frame(maxWidth: .infinity)
            }
            .overlay(alignment: .topTrailing) {
                closeButton.padding(.top, 4).padding(.trailing, 12)
            }
        }
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
    }

    private var closeButton: some View {
        let button = Button(action: close) {
            Image(systemName: "xmark")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 23, height: 23)
        }
        .buttonBorderShape(.circle)
        .accessibilityLabel("Close")
        return Group {
            if #available(iOS 26, *) { button.buttonStyle(.glass) }
            else { button.buttonStyle(.bordered) }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 9) {
            Text(title)
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func activityIcon(_ activity: Activity) -> String {
        switch activity {
        case .night: return "moon.fill"
        case .focus: return "scope"
        case .walk: return "figure.walk"
        }
    }

    private func pill(_ title: String, symbol: String? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
                Text(title)
            }
            .font(.system(.footnote, design: .rounded).weight(.semibold))
            .foregroundStyle(Color.primary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 42)
            .background { surface(Capsule(), selected: selected) }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func characterCard(_ vibe: Mode, title: String, emblem: VibeEmblem.Kind) -> some View {
        let selected = character == vibe
        return Button {
            character = selected ? .forYou : vibe
            change(character, settings)
        } label: {
            VStack(spacing: 7) {
                VibeEmblem(kind: emblem)
                    .frame(width: 55, height: 55)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(.footnote, design: .rounded).weight(.semibold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Color.primary)
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: cardHeight)
            .background { surface(RoundedRectangle(cornerRadius: 19, style: .continuous), selected: selected) }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func moodButton(_ mood: Mood) -> some View {
        let color: Color
        switch mood {
        case .energetic: color = Color(red: 0.99, green: 0.45, blue: 0.15)
        case .cheerful: color = Color(red: 0.46, green: 0.75, blue: 0.20)
        case .calm: color = Color(red: 0.17, green: 0.71, blue: 0.84)
        case .sad: color = Color(red: 0.24, green: 0.35, blue: 0.90)
        }
        let selected = settings.mood == mood
        return Button {
            settings.mood = selected ? nil : mood
            change(character, settings)
        } label: {
            VStack(spacing: 6) {
                Circle()
                    .fill(color)
                    .padding(4)
                    .overlay(Circle().strokeBorder(selected ? Color.primary : .clear, lineWidth: 1.5))
                    .frame(width: 45, height: 45)
                Text(mood.rawValue)
                    .font(.system(.caption2, design: .rounded).weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func surface<S: InsettableShape>(_ shape: S, selected: Bool) -> some View {
        shape.fill(Color(uiColor: selected ? .tertiarySystemFill : .quaternarySystemFill))
            .overlay(shape.strokeBorder(selected ? Color.primary.opacity(0.75) : .clear, lineWidth: 1.25))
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
                points = [(4, 25), (5, 17), (8, 10), (13, 6), (19, 5), (24, 9), (26, 13), (30, 7), (35, 4), (42, 5), (47, 10), (48, 16), (46, 22), (40, 29), (30, 35), (24, 47), (21, 36), (14, 30)]
                facets = [[(7, 11), (21, 5), (26, 13), (24, 30)], [(26, 13), (41, 5), (39, 20), (24, 30)], [(7, 11), (11, 28), (24, 30)]]
            case .star:
                colors = [Color(red: 1, green: 0.90, blue: 0.46), Color(red: 1, green: 0.66, blue: 0.12), Color(red: 0.61, green: 0.28, blue: 0.02)]
                points = [(24, 1), (28, 12), (31, 17), (36, 20), (48, 24), (36, 28), (32, 31), (28, 37), (24, 49), (20, 37), (17, 32), (11, 28), (1, 24), (12, 21), (17, 17), (20, 11)]
                facets = [[(24, 2), (24, 24), (2, 24), (17, 18)], [(47, 24), (24, 24), (24, 48), (31, 29)]]
            case .bolt:
                colors = [Color(red: 0.79, green: 1, blue: 0.63), Color(red: 0.21, green: 0.92, blue: 0.42), Color(red: 0, green: 0.38, blue: 0.25)]
                points = [(4, 11), (47, 5), (43, 13), (31, 21), (43, 20), (8, 47), (19, 31), (12, 31), (27, 16), (5, 18)]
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
    }
}
#endif
