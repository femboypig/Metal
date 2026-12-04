import Audio
import Design
import Index
import Match
import Player
import Library
import Bridge
import Core
import UIKit
import CoreImage
import WidgetKit

private func makeWidgetArtworkData(_ artwork: UIImage?) -> Data? {
    guard let artwork, artwork.size.width > 0, artwork.size.height > 0 else { return nil }
    let size = CGSize(width: 300, height: 300)
    let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
    return UIGraphicsImageRenderer(size: size, format: format).image { context in
        context.cgContext.setFillColor(UIColor.black.cgColor)
        context.cgContext.fill(CGRect(origin: .zero, size: size))
        let scale = max(size.width / artwork.size.width, size.height / artwork.size.height)
        let drawn = CGSize(width: artwork.size.width * scale, height: artwork.size.height * scale)
        artwork.draw(in: CGRect(x: (size.width - drawn.width) / 2, y: (size.height - drawn.height) / 2,
            width: drawn.width, height: drawn.height))
    }.jpegData(compressionQuality: 0.78)
}

extension ViewController {
    func scheduleWidgetRecommendationsPublish(delay: TimeInterval = 1.0) {
        widgetPublishWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.publishWidgetRecommendations()
        }
        widgetPublishWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    func publishWidgetRecommendations() {
        widgetPublishWorkItem?.cancel()
        widgetPublishWorkItem = nil
        let now = Date()
        let bits = listeningTelemetry.sessions?.last?.timestamp ?? 0
        let changedFavorites = listeningTelemetry.favoriteChanges?.last?.timestamp ?? 0
        let preferenceRevision = max(bits, changedFavorites)
        let featureCount = indexCatalog.summaries.values.filter { !$0.embedding.isEmpty }.count
        let elapsed = lastWidgetSelection.map { now.timeIntervalSince($0) } ?? .infinity
        let libraryChanged = widgetLibraryRevision != libraryLoadGeneration
        let preferencesChanged = widgetPreferenceRevision != preferenceRevision || featureCount != widgetFeatureCount
        guard libraryChanged || elapsed >= 8 * 3600 ||
            elapsed >= 15 * 60 && preferencesChanged ||
            widgetFeatureCount == 0 && featureCount > 0 else { return }
        lastWidgetSelection = now
        widgetLibraryRevision = libraryLoadGeneration
        widgetPreferenceRevision = preferenceRevision
        widgetFeatureCount = featureCount
        widgetPublicationGeneration += 1
        let generation = widgetPublicationGeneration
        let playing = currentPlaybackTrack()?.url.lastPathComponent
        let recent = pulseRecentListeningIDs
        let vibe = match.mode
        let seed = UInt64(max(0, now.timeIntervalSince1970 / MetalWidgetBridge.recommendationInterval))
        let work = intelligenceRankingWork(from: vibeCandidates(now: now), previousTrackID: playing,
            recentTrackIDs: recent, reservedTrackIDs: [], previousUpcoming: [], seed: seed, mode: vibe, date: now)
        let byID = Dictionary(library.tracks.map { ($0.url.lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
        let pipeline = widgetPublicationQueue
        pipeline.async { [weak self] in
            let previous = MetalWidgetBridge.load()?.tracks.map(\.id) ?? []
            let context = work()
            var ranked = context.rank(.expanded).map(\.trackID)
            if ranked.isEmpty, context.vibe != .forYou, context.customization.language == nil {
                var fallback = context
                fallback.vibe = .forYou
                ranked = fallback.rank(.expanded).map(\.trackID)
            }
            // If all tracks were just rejected, preserve the ranker's exclusions
            // and keep the last valid widget until an eligible candidate exists.
            if context.customization.language == nil, ranked.isEmpty, previous.contains(where: { byID[$0] != nil }) { return }
            let ids = MetalWidgetBridge.sample(ranked, excluding: Set(previous), seed: seed, count: 3)
            let records: [MetalWidgetTrack] = ids.compactMap { id in
                guard let track = byID[id] else { return nil }
                let signature = Track.fileSignature(for: track.url)
                guard signature.fileSize >= 0 else { return nil }
                return MetalWidgetTrack(id: id, title: String(track.title.prefix(1024)),
                    artist: track.artist == "Unknown Artist" ? "" : String(track.artist.prefix(1024)),
                    artworkData: makeWidgetArtworkData(track.artwork), fileSize: signature.fileSize,
                    modificationDate: signature.modificationDate, vibe: vibe.rawValue)
            }
            DispatchQueue.main.async {
                guard let self, self.widgetPublicationGeneration == generation,
                      records != self.lastPublishedWidgetTracks else { return }
                let snapshot = MetalWidgetSnapshot(updatedAt: now, tracks: records)
                pipeline.async { [weak self] in
                    do {
                        try MetalWidgetBridge.save(snapshot)
                        DispatchQueue.main.async {
                            guard let self, self.widgetPublicationGeneration == generation else { return }
                            self.lastPublishedWidgetTracks = records
                            WidgetCenter.shared.reloadTimelines(ofKind: MetalWidgetBridge.kind)
                        }
                    } catch {
                        print("Widget snapshot could not be shared: \(error.localizedDescription)")
                        DispatchQueue.main.async {
                            guard let self, self.widgetPublicationGeneration == generation else { return }
                            self.lastWidgetSelection = nil
                        }
                    }
                }
            }
        }
    }
}
