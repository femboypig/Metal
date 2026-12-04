import Foundation

/// The queue is independent of the current search/filter and can include repeated
/// filenames in its played history. Preserve the selected occurrence on restore.
package struct PlaybackQueueSnapshot: Codable {
    package let trackIDs: [String]
    package let source: String
    package let context: String
    package let seedTrackID: String?
    package let currentIndex: Int?

    package init(trackIDs: [String], source: String, context: String, seedTrackID: String?, currentIndex: Int?) {
        self.trackIDs = trackIDs
        self.source = source
        self.context = context
        self.seedTrackID = seedTrackID
        self.currentIndex = currentIndex
    }

    package func restored(availableIDs: Set<String>, currentTrackID: String?) -> (ids: [String], index: Int?) {
        let retained = trackIDs.enumerated().filter { availableIDs.contains($0.element) }
        let ids = retained.map(\.element)
        if let currentIndex,
           let index = retained.firstIndex(where: {
               $0.offset == currentIndex && (currentTrackID == nil || $0.element == currentTrackID)
           }) {
            return (ids, index)
        }
        return (ids, currentTrackID.flatMap { id in ids.lastIndex(of: id) })
    }
}
