import Foundation
#if SWIFT_PACKAGE
import Core
#endif

package struct Track {
    package let url: URL
    package var title: String
    package var artist: String
    package var duration: TimeInterval
    package let explicitMoodLabels: [String]

    package init(url: URL, metadata: TrackMetadataSnapshot? = nil) {
        self.url = url
        self.title = metadata?.title ?? url.deletingPathExtension().lastPathComponent
        self.artist = metadata?.artist ?? "Unknown Artist"
        self.duration = metadata?.duration ?? 0
        self.explicitMoodLabels = metadata?.explicitMoodLabels ?? []
    }

    package static func fileSignature(for url: URL) -> (fileSize: Int, modificationDate: TimeInterval) {
        LocalAudioFiles.signature(for: url)
    }
}
