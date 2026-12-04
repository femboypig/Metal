//
//  Track.swift
//  Metal
//

import UIKit
import AVFoundation
import CryptoKit
import ImageIO

extension Notification.Name {
    package static let metalTrackArtworkDidLoad = Notification.Name("MetalTrackArtworkDidLoad")
}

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

package struct Track {
    package let url: URL
    package var title: String
    package var artist: String
    package var duration: TimeInterval
    package let explicitMoodLabels: [String]

    private static let artworkCache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 96
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    private static let missingArtwork: NSCache<NSURL, NSNumber> = {
        let cache = NSCache<NSURL, NSNumber>()
        cache.countLimit = 512
        return cache
    }()
    private static let artworkQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "metal.artwork"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 2
        return queue
    }()
    private static let artworkLock = NSLock()
    private static var artworkRequests: [URL: UUID] = [:]
    private static let thumbnailCache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()
    private static let missingThumbnails: NSCache<NSURL, NSNumber> = {
        let cache = NSCache<NSURL, NSNumber>()
        cache.countLimit = 1024
        return cache
    }()
    private static let thumbnailQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "metal.library-thumbnails"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 1
        return queue
    }()
    private static var thumbnailRequests: [URL: (id: UUID, operation: Operation)] = [:]
    private static let thumbnailDirectory: URL? = {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let directory = caches.appendingPathComponent("MetalThumbnails-v1", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }()

    package var cachedArtwork: UIImage? { Self.artworkCache.object(forKey: url as NSURL) }
    package var cachedThumbnail: UIImage? { Self.thumbnailCache.object(forKey: url as NSURL) }

    package var presentationArtwork: UIImage? {
        if let cachedArtwork { return cachedArtwork }
        Self.prepareArtwork(for: url)
        return cachedThumbnail
    }

    // Widget generation runs on its own utility queue.
    package var artwork: UIImage? {
        cachedArtwork ?? Self.extractArtwork(from: url)
    }

    package init(url: URL, metadata: TrackMetadataSnapshot? = nil) {
        self.url = url
        self.title = metadata?.title ?? url.deletingPathExtension().lastPathComponent
        self.artist = metadata?.artist ?? "Unknown Artist"
        self.duration = metadata?.duration ?? 0
        self.explicitMoodLabels = metadata?.explicitMoodLabels ?? []
    }

    package static func fileSignature(for url: URL) -> (fileSize: Int, modificationDate: TimeInterval) {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return (
            values?.fileSize ?? -1,
            values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        )
    }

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

    package static func prepareArtwork(for url: URL) {
        let nsURL = url as NSURL
        artworkLock.lock()
        defer { artworkLock.unlock() }
        guard artworkCache.object(forKey: nsURL) == nil, missingArtwork.object(forKey: nsURL) == nil,
              artworkRequests[url] == nil else { return }
        let request = UUID()
        artworkRequests[url] = request
        artworkQueue.addOperation {
            let image = autoreleasepool { extractArtwork(from: url) }
            artworkLock.lock()
            guard artworkRequests[url] == request else { artworkLock.unlock(); return }
            artworkRequests[url] = nil
            if let image, let cgImage = image.cgImage {
                artworkCache.setObject(image, forKey: nsURL, cost: cgImage.bytesPerRow * cgImage.height)
            } else {
                missingArtwork.setObject(1, forKey: nsURL)
            }
            artworkLock.unlock()
            guard image != nil else { return }
            notifyArtwork(for: url)
        }
    }

    package static func preheatArtwork(for urls: [URL]) {
        urls.forEach(prepareArtwork(for:))
    }

    package static func prepareThumbnail(for url: URL, visible: Bool = true) {
        let key = url as NSURL
        artworkLock.lock()
        defer { artworkLock.unlock() }
        guard thumbnailCache.object(forKey: key) == nil, missingThumbnails.object(forKey: key) == nil else { return }
        if let request = thumbnailRequests[url] {
            if visible { request.operation.queuePriority = .veryHigh }
            return
        }
        let id = UUID()
        let operation = BlockOperation {
            let image = autoreleasepool { loadThumbnail(for: url) }
            let noArtwork = image == nil && FileManager.default.isReadableFile(atPath: url.path)
            artworkLock.lock()
            guard thumbnailRequests[url]?.id == id else { artworkLock.unlock(); return }
            thumbnailRequests[url] = nil
            if let image, let cgImage = image.cgImage {
                thumbnailCache.setObject(image, forKey: key, cost: cgImage.bytesPerRow * cgImage.height)
            } else if noArtwork {
                missingThumbnails.setObject(1, forKey: key)
            }
            artworkLock.unlock()
            if image != nil { notifyArtwork(for: url) }
        }
        operation.queuePriority = visible ? .veryHigh : .low
        thumbnailRequests[url] = (id, operation)
        thumbnailQueue.addOperation(operation)
    }

    private static func loadThumbnail(for url: URL) -> UIImage? {
        let signature = fileSignature(for: url)
        let key = SHA256.hash(data: Data(url.lastPathComponent.utf8)).map { String(format: "%02x", $0) }.joined()
        // One cache entry per library file. Its header distinguishes replacements
        // and remembers files with no artwork without evicting decoded covers.
        let header = Data("\(signature.fileSize):\(signature.modificationDate)\n".utf8)
        let record = signature.fileSize >= 0 ? thumbnailDirectory?.appendingPathComponent(key) : nil
        if let record, let data = try? Data(contentsOf: record), data.starts(with: header) {
            if data.count == header.count { return nil }
            if let image = decodeArtwork(Data(data.dropFirst(header.count)), maxPixels: 144) { return image }
        }
        let image = extractArtwork(from: url, maxPixels: 144)
        let currentSignature = fileSignature(for: url)
        if let record, currentSignature == signature, FileManager.default.isReadableFile(atPath: url.path) {
            if let data = image?.jpegData(compressionQuality: 0.88) {
                try? (header + data).write(to: record, options: .atomic)
            } else if image == nil {
                try? header.write(to: record, options: .atomic)
            }
        }
        return image
    }

    private static func notifyArtwork(for url: URL) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .metalTrackArtworkDidLoad, object: nil, userInfo: ["url": url])
        }
    }

    package static func invalidateArtwork(for url: URL) {
        artworkLock.lock()
        defer { artworkLock.unlock() }
        artworkRequests[url] = nil
        thumbnailRequests.removeValue(forKey: url)?.operation.cancel()
        artworkCache.removeObject(forKey: url as NSURL)
        thumbnailCache.removeObject(forKey: url as NSURL)
        missingThumbnails.removeObject(forKey: url as NSURL)
        missingArtwork.removeObject(forKey: url as NSURL)
    }

    private static func extractArtwork(from url: URL, maxPixels: Int = 1_200) -> UIImage? {
        let asset = AVURLAsset(url: url)

        // 1. Common metadata (ID3, iTunes, Vorbis, etc.)
        for item in asset.commonMetadata where item.commonKey == .commonKeyArtwork {
            if let img = imageFromMetadataItem(item, maxPixels: maxPixels) {
                return img
            }
        }

        // 2. All metadata (APIC, covr, attached picture)
        for item in asset.metadata {
            if isArtworkMetadataItem(item), let img = imageFromMetadataItem(item, maxPixels: maxPixels) {
                return img
            }
        }

        // 3. Format-specific metadata
        for format in asset.availableMetadataFormats {
            for item in asset.metadata(forFormat: format) {
                if isArtworkMetadataItem(item), let img = imageFromMetadataItem(item, maxPixels: maxPixels) {
                    return img
                }
            }
        }

        return nil
    }

    private static func isArtworkMetadataItem(_ item: AVMetadataItem) -> Bool {
        if item.commonKey == .commonKeyArtwork { return true }
        if let key = item.key as? String, key.caseInsensitiveCompare("APIC") == .orderedSame || key.caseInsensitiveCompare("covr") == .orderedSame { return true }
        if let id = item.identifier {
            if id == .commonIdentifierArtwork || id == .id3MetadataAttachedPicture || id == .iTunesMetadataCoverArt {
                return true
            }
            let raw = id.rawValue.lowercased()
            if raw.contains("artwork") || raw.contains("picture") || raw.contains("covr") {
                return true
            }
        }
        return false
    }

    private static func imageFromMetadataItem(_ item: AVMetadataItem, maxPixels: Int) -> UIImage? {
        guard let data = item.dataValue ?? (item.value as? Data)
            ?? (item.value as? [String: Any])?["data"] as? Data
            ?? (item.extraAttributes as? [String: Any])?["data"] as? Data else { return nil }
        return decodeArtwork(data, maxPixels: maxPixels)
    }

    private static func decodeArtwork(_ data: Data, maxPixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}
