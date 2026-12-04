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
            var context = context
            let scale = min(size.width, size.height) / 50
            context.scaleBy(x: scale, y: scale)
            switch kind {
            case .heart: heart(in: context)
            case .star: star(in: context)
            case .bolt: bolt(in: context)
            }
        }
    }

    private func heart(in context: GraphicsContext) {
        let silhouette = Path { path in
            path.move(to: CGPoint(x: 24, y: 48))
            path.addQuadCurve(to: CGPoint(x: 16, y: 34), control: CGPoint(x: 22, y: 38))
            path.addQuadCurve(to: CGPoint(x: 5, y: 29), control: CGPoint(x: 12, y: 29))
            path.addCurve(to: CGPoint(x: 17, y: 5), control1: CGPoint(x: 4, y: 16), control2: CGPoint(x: 8, y: 6))
            path.addQuadCurve(to: CGPoint(x: 25, y: 14), control: CGPoint(x: 22, y: 5))
            path.addCurve(to: CGPoint(x: 46, y: 8), control1: CGPoint(x: 30, y: 2), control2: CGPoint(x: 41, y: 2))
            path.addCurve(to: CGPoint(x: 36, y: 33), control1: CGPoint(x: 51, y: 18), control2: CGPoint(x: 45, y: 29))
            path.addQuadCurve(to: CGPoint(x: 24, y: 48), control: CGPoint(x: 29, y: 37))
            path.closeSubpath()
        }
        let red = Color(red: 0.96, green: 0.12, blue: 0.18)
        let ruby = Color(red: 0.42, green: 0.013, blue: 0.065)
        let scarlet = Color(red: 0.98, green: 0.48, blue: 0.36)
        fill(silhouette, in: context, colors: [scarlet, red, ruby], from: (9, 8), to: (36, 44))
        var facets = context
        facets.clip(to: silhouette)
        fill(polygon([(10, 4), (25, 14), (26, 29), (5, 28)]), in: facets,
            colors: [scarlet, red, ruby], from: (11, 6), to: (23, 28))
        fill(polygon([(25, 14), (40, 4), (46, 16), (26, 29)]), in: facets,
            colors: [scarlet, red, ruby], from: (45, 7), to: (29, 26))
        fill(polygon([(5, 28), (26, 29), (24, 48)]), in: facets,
            colors: [ruby, red], from: (5, 29), to: (23, 45))
        fill(polygon([(26, 29), (48, 23), (36, 33), (24, 48)]), in: facets,
            colors: [red, ruby], from: (37, 26), to: (31, 40))
    }

    private func star(in context: GraphicsContext) {
        let silhouette = Path { path in
            path.move(to: CGPoint(x: 25, y: 2))
            path.addQuadCurve(to: CGPoint(x: 48, y: 25), control: CGPoint(x: 30, y: 21))
            path.addQuadCurve(to: CGPoint(x: 25, y: 48), control: CGPoint(x: 30, y: 29))
            path.addQuadCurve(to: CGPoint(x: 2, y: 25), control: CGPoint(x: 20, y: 29))
            path.addQuadCurve(to: CGPoint(x: 25, y: 2), control: CGPoint(x: 20, y: 21))
            path.closeSubpath()
        }
        let pale = Color(red: 1, green: 0.91, blue: 0.52)
        let gold = Color(red: 1, green: 0.68, blue: 0.13)
        let amber = Color(red: 0.62, green: 0.33, blue: 0.05)
        fill(silhouette, in: context, colors: [pale, gold, amber], from: (8, 3), to: (40, 40))
        var facets = context
        facets.clip(to: silhouette)
        fill(polygon([(25, 0), (25, 25), (0, 25)]), in: facets, colors: [pale, gold], from: (12, 9), to: (25, 25))
        fill(polygon([(25, 0), (50, 25), (25, 25)]), in: facets, colors: [amber, gold, pale], from: (26, 4), to: (40, 25))
        fill(polygon([(25, 25), (50, 25), (25, 50)]), in: facets, colors: [pale, gold, amber], from: (29, 25), to: (29, 44))
    }

    private func bolt(in context: GraphicsContext) {
        let mint = Color(red: 0.67, green: 0.99, blue: 0.64)
        let green = Color(red: 0.16, green: 0.83, blue: 0.39)
        let jade = Color(red: 0.012, green: 0.37, blue: 0.24)
        let silhouette = polygon([(4, 10), (47, 5), (42, 14), (29, 22), (42, 20), (8, 46), (19, 31), (11, 31), (26, 17), (11, 21)])
        fill(silhouette, in: context, colors: [mint, green, jade], from: (9, 10), to: (41, 38))
        fill(polygon([(4, 10), (47, 5), (27, 16), (11, 21)]), in: context,
            colors: [mint, jade, green], from: (24, 8), to: (20, 19))
        fill(polygon([(27, 16), (47, 5), (42, 14), (29, 22), (11, 31)]), in: context,
            colors: [mint, green, jade], from: (35, 10), to: (27, 28))
        fill(polygon([(19, 31), (42, 20), (8, 46)]), in: context, colors: [mint, green], from: (37, 23), to: (16, 43))
    }

    private func polygon(_ points: [(CGFloat, CGFloat)]) -> Path {
        Path { path in
            path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
            path.closeSubpath()
        }
    }

    private func fill(_ shape: Path, in context: GraphicsContext, colors: [Color],
                      from start: (CGFloat, CGFloat), to end: (CGFloat, CGFloat)) {
        context.fill(shape, with: .linearGradient(Gradient(colors: colors),
            startPoint: CGPoint(x: start.0, y: start.1), endPoint: CGPoint(x: end.0, y: end.1)))
    }
}
#endif
