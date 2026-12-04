import Foundation
import Bridge
import Match

enum Route {
    case track(MetalWidgetPlaybackRequest)
    case library
    case vibe(Mode, autoplay: Bool)

    init?(_ url: URL) {
        guard url.scheme?.lowercased() == "metal" else { return nil }
        switch url.host?.lowercased() {
        case "play":
            guard let request = MetalWidgetBridge.request(from: url) else { return nil }
            self = .track(request)
        case "library":
            self = .library
        case "your-vibe", "daily-mix":
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let mode = query.first(where: { $0.name == "mode" })?.value.flatMap(Mode.init(rawValue:)) ?? .forYou
            let autoplay = query.contains { $0.name == "autoplay" && $0.value == "1" }
            self = .vibe(mode, autoplay: autoplay)
        default:
            return nil
        }
    }
}

extension ViewController {
    func updateInvitations() {
        let version = libraryLoadGeneration
        InvitationNotice.shared.update(hasTracks: !library.tracks.isEmpty, hours: { [weak self] in
            (self?.listeningTelemetry.sessions ?? []).suffix(80).filter { $0.engagement >= 0.3 }.map(\.hour)
        }, prepare: { [weak self] date in
            guard let self else { return nil }
            let recent = self.pulseRecentListeningIDs
            return self.intelligenceRankingWork(from: self.vibeCandidates(now: date), previousTrackID: recent.last,
                recentTrackIDs: recent, reservedTrackIDs: [], previousUpcoming: [],
                seed: UInt64(max(0, date.timeIntervalSince1970)), date: date)
        }, isCurrent: { [weak self] in
            guard let self else { return false }
            return self.libraryLoadGeneration == version && !self.library.tracks.isEmpty
        })
    }

    func open(_ route: Route) {
        switch route {
        case let .track(request):
            playTrackFromWidget(request)
        case .library:
            library.collection = .all
            activeFilter = .all
            searchBar.text = ""
            filterTracks()
            rebuildFiltersRow()
            setPlayerPresented(false)
            scheduleWidgetRecommendationsPublish()
        case let .vibe(mode, autoplay):
            openYourVibe(mode, autoplay: autoplay)
        }
    }
}
