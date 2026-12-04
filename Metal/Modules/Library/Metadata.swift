import AVFoundation

package struct TrackMetadataSnapshot: Codable, Equatable {
    package let fileSize: Int
    package let modificationDate: TimeInterval
    package let title: String
    package let artist: String
    package let duration: TimeInterval
    package var explicitMoodLabels: [String]?

    package func matches(_ signature: (fileSize: Int, modificationDate: TimeInterval)) -> Bool {
        fileSize == signature.fileSize && modificationDate == signature.modificationDate
    }
}

extension Track {
    package static func loadMetadata(for url: URL, parseMood: (String) -> [String]) async -> TrackMetadataSnapshot {
        let signature = fileSignature(for: url)
        let asset = AVURLAsset(url: url)
        var title = url.deletingPathExtension().lastPathComponent
        var artist = "Unknown Artist"
        var duration: TimeInterval = 0
        var moodLabels = Set<String>()
        func isID3Mood(_ item: AVMetadataItem) -> Bool {
            item.keySpace == .id3 && (item.key as? String) == "TMOO"
        }

        if #available(iOS 16.0, *) {
            let loadedDuration = try? await asset.load(.duration)
            duration = loadedDuration.map { CMTimeGetSeconds($0) } ?? 0
            let metadata = (try? await asset.load(.commonMetadata)) ?? []
            if url.pathExtension.lowercased() == "mp3" {
                for item in ((try? await asset.load(.metadata)) ?? []) where isID3Mood(item) {
                    if let text = try? await item.load(.stringValue) {
                        moodLabels.formUnion(parseMood(text))
                    }
                }
            }
            for item in metadata {
                switch item.commonKey {
                case .commonKeyTitle:
                    if let value = try? await item.load(.stringValue), !value.isEmpty {
                        title = value
                    }
                case .commonKeyArtist:
                    if let value = try? await item.load(.stringValue), !value.isEmpty {
                        artist = value
                    }
                default:
                    break
                }
            }
        } else {
            duration = CMTimeGetSeconds(asset.duration)
            let metadata = asset.commonMetadata
            if url.pathExtension.lowercased() == "mp3" {
                for item in asset.metadata where isID3Mood(item) {
                    if let text = item.stringValue { moodLabels.formUnion(parseMood(text)) }
                }
            }
            for item in metadata {
                switch item.commonKey {
                case .commonKeyTitle:
                    if let value = item.stringValue, !value.isEmpty {
                        title = value
                    }
                case .commonKeyArtist:
                    if let value = item.stringValue, !value.isEmpty {
                        artist = value
                    }
                default:
                    break
                }
            }
        }

        if duration.isNaN || duration.isInfinite || duration < 0 {
            duration = 0
        }
        return TrackMetadataSnapshot(
            fileSize: signature.fileSize,
            modificationDate: signature.modificationDate,
            title: title,
            artist: artist,
            duration: duration,
            explicitMoodLabels: moodLabels.sorted()
        )
    }
}
