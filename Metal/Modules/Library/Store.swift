import Foundation
#if canImport(Core)
import Core
#endif

/// File inventory, metadata and user library collections share one owner.
package final class Store {
    private let root: URL
    private let importQueue = DispatchQueue(label: "metal.library.import", qos: .userInitiated)
    package private(set) var tracks: [Track] = []
    package var favorites: Set<String> = []
    package var playlists: [String: [String]] = [:]
    package var importedAt: [String: TimeInterval] = [:]
    package var collection: LibraryCollection = .all
    package private(set) var observedAudioFiles: [String: LocalAudioFiles.Signature] = [:]
    private var trackMetadataCache: [String: TrackMetadataSnapshot] = [:]

    package init(root: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]) {
        self.root = root
    }

    package var songsDirectoryURL: URL {
        let fileManager = FileManager.default
        let allFolder = metalRootDirectoryURL.appendingPathComponent("All", isDirectory: true)
        if !fileManager.fileExists(atPath: allFolder.path) {
            try? fileManager.createDirectory(at: allFolder, withIntermediateDirectories: true, attributes: nil)
        }
        return allFolder
    }

    package var metalRootDirectoryURL: URL {
        root
    }

    package var settingsFileURL: URL {
        metalRootDirectoryURL.appendingPathComponent("settings.json")
    }

    private var playlistsFileURL: URL {
        metalRootDirectoryURL.appendingPathComponent("playlists.json")
    }

    package func restorePlaylists(defaults: UserDefaults = .standard) {
        let saved = LocalStateFiles.read([String: [String]].self, at: playlistsFileURL)
        if case let .found(value) = saved {
            playlists = value
        } else {
            playlists = defaults.dictionary(forKey: "Metal_Playlists") as? [String: [String]] ?? [:]
            if case .missing = saved { savePlaylists(defaults: defaults) }
        }
    }

    package func savePlaylists(defaults: UserDefaults = .standard) {
        defaults.set(playlists, forKey: "Metal_Playlists")
        LocalStateFiles.save(playlists, at: playlistsFileURL)
    }

    package var trackMetadataCacheFileURL: URL {
        metalRootDirectoryURL.appendingPathComponent("track-metadata.json")
    }

    package func loadTrackMetadataCache() {
        guard let data = try? Data(contentsOf: trackMetadataCacheFileURL),
              let cache = try? JSONDecoder().decode([String: TrackMetadataSnapshot].self, from: data) else {
            trackMetadataCache = [:]
            return
        }
        trackMetadataCache = cache
    }

    package func saveTrackMetadataCache() {
        LocalStateFiles.save(trackMetadataCache, at: trackMetadataCacheFileURL)
    }

    package func migrateNestedMetalLayoutIfNeeded() {
        let fileManager = FileManager.default
        let nestedRoot = metalRootDirectoryURL.appendingPathComponent("Metal", isDirectory: true)
        let nestedAll = nestedRoot.appendingPathComponent("All", isDirectory: true)
        let audioExtensions = ["mp3", "m4a", "wav", "aac", "flac", "ogg", "wma", "aiff", "alac"]

        migrateAudioFiles(from: nestedAll, to: songsDirectoryURL, extensions: audioExtensions)

        for filename in ["settings.json", "playlists.json", "telemetry.json", "daily-mix-vibes.json", "track-metadata.json"] {
            let sourceURL = nestedRoot.appendingPathComponent(filename)
            let destinationURL = metalRootDirectoryURL.appendingPathComponent(filename)
            if fileManager.fileExists(atPath: sourceURL.path),
               !fileManager.fileExists(atPath: destinationURL.path) {
                try? fileManager.moveItem(at: sourceURL, to: destinationURL)
            }
        }
    }

    package func scan() throws -> (files: [URL], invalidated: Set<String>, uncached: [URL]) {
        let fileManager = FileManager.default
        let songsDir = songsDirectoryURL
        let audioExtensions = LocalAudioFiles.extensions

        // Documents is shown as the Metal app folder in Files, so this becomes Metal/All.
        do {
            let documentsURL = root
            let legacyDirectories = [
                documentsURL.appendingPathComponent("Songs", isDirectory: true),
                documentsURL.appendingPathComponent("MetalSongs", isDirectory: true),
                documentsURL.appendingPathComponent("Metal/All", isDirectory: true)
            ]

            for directory in legacyDirectories {
                migrateAudioFiles(from: directory, to: songsDir, extensions: audioExtensions)
            }

            if let rootFiles = try? fileManager.contentsOfDirectory(at: documentsURL, includingPropertiesForKeys: nil) {
                for fileURL in rootFiles {
                    if audioExtensions.contains(fileURL.pathExtension.lowercased()) {
                        let targetURL = songsDir.appendingPathComponent(fileURL.lastPathComponent)
                        if !fileManager.fileExists(atPath: targetURL.path) {
                            try? fileManager.moveItem(at: fileURL, to: targetURL)
                        }
                    }
                }
            }
        }

        let audioFiles = try LocalAudioFiles.urls(in: songsDir)
        let signatures = LocalAudioFiles.signatures(audioFiles)
        let invalidated = Set(audioFiles.compactMap { url -> String? in
            let id = url.lastPathComponent
            return observedAudioFiles[id] != signatures[id] ? id : nil
        })
        for url in audioFiles where observedAudioFiles[url.lastPathComponent] != signatures[url.lastPathComponent] {
            Track.invalidateArtwork(for: url)
        }
        observedAudioFiles = signatures
        let liveIDs = Set(audioFiles.map(\.lastPathComponent))
        importedAt = importedAt.filter { liveIDs.contains($0.key) }
        for url in audioFiles where importedAt[url.lastPathComponent] == nil {
            // Legacy Files imports predate the explicit import journal.
            let created = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
            importedAt[url.lastPathComponent] = min(Date().timeIntervalSince1970,
                created?.timeIntervalSince1970 ?? Date().timeIntervalSince1970)
        }

        var uncachedURLs: [URL] = []
        tracks = audioFiles.map { url in
            let filename = url.lastPathComponent
            let signature = signatures[filename].map { ($0.size, $0.modified.timeIntervalSince1970) }
                ?? Track.fileSignature(for: url)
            if let cached = trackMetadataCache[filename], cached.matches(signature),
               cached.explicitMoodLabels != nil || url.pathExtension.lowercased() != "mp3" {
                return Track(url: url, metadata: cached)
            }
            uncachedURLs.append(url)
            return Track(url: url)
        }
        tracks.sort { $0.title.localizedCompare($1.title) == .orderedAscending }
        return (audioFiles, invalidated, uncachedURLs)
    }

    package func mergeMetadata(_ loaded: [String: TrackMetadataSnapshot]) {
        trackMetadataCache.merge(loaded) { _, new in new }
        let liveFilenames = Set(tracks.map { $0.url.lastPathComponent })
        trackMetadataCache = trackMetadataCache.filter { liveFilenames.contains($0.key) }
        saveTrackMetadataCache()

        tracks = tracks.map { track in
            Track(url: track.url, metadata: trackMetadataCache[track.url.lastPathComponent])
        }
        tracks.sort { $0.title.localizedCompare($1.title) == .orderedAscending }
    }

    package func importFiles(_ urls: [URL], completion: @escaping (Set<String>) -> Void) {
        let songsDir = songsDirectoryURL
        importQueue.async {
            var imported = Set<String>()
            for url in urls {
                let shouldAccess = url.startAccessingSecurityScopedResource()
                defer { if shouldAccess { url.stopAccessingSecurityScopedResource() } }
                do {
                    let destination = try LocalAudioFiles.copy(url, into: songsDir)
                    imported.insert(destination.lastPathComponent)
                } catch {
                    print("Failed to import audio: \(error)")
                }
            }
            let completed = imported
            DispatchQueue.main.async { completion(completed) }
        }
    }

    private func migrateAudioFiles(from sourceDirectory: URL, to destinationDirectory: URL, extensions: [String]) {
        let fileManager = FileManager.default
        guard sourceDirectory.standardizedFileURL != destinationDirectory.standardizedFileURL,
              let files = try? fileManager.contentsOfDirectory(at: sourceDirectory, includingPropertiesForKeys: nil) else {
            return
        }

        for fileURL in files where extensions.contains(fileURL.pathExtension.lowercased()) {
            let targetURL = destinationDirectory.appendingPathComponent(fileURL.lastPathComponent)
            guard !fileManager.fileExists(atPath: targetURL.path) else { continue }
            try? fileManager.moveItem(at: fileURL, to: targetURL)
        }
    }
}
