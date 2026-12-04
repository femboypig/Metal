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

struct MetalSettingsDocument: Codable {
    var version: Int = 1
    var favoriteTracks: [String] = []
    var aidjEnabled: Bool = true
    var shuffleEnabled: Bool = false
    var repeatEnabled: Bool = false
    var lastTrackFile: String?
    var playbackPosition: TimeInterval = 0
    var playerFontStyle: String = "wide"
    var queue: PlaybackQueueSnapshot?
    var libraryCollection: String?
    var importedTrackDates: [String: TimeInterval]?
}

extension ViewController {
    func loadLocalUserData() {
        _ = library.songsDirectoryURL
        library.migrateNestedMetalLayoutIfNeeded()
        library.loadTrackMetadataCache()

        let savedSettings = LocalStateFiles.read(MetalSettingsDocument.self, at: library.settingsFileURL)
        if case let .found(savedSettings) = savedSettings {
            persistedSettings = savedSettings
        } else {
            let defaults = UserDefaults.standard
            persistedSettings = MetalSettingsDocument(
                favoriteTracks: defaults.stringArray(forKey: "Metal_Favorites") ?? [],
                aidjEnabled: true,
                shuffleEnabled: defaults.bool(forKey: "Metal_Shuffle"),
                repeatEnabled: defaults.bool(forKey: "Metal_Repeat"),
                lastTrackFile: defaults.string(forKey: "Metal_LastTrackFile"),
                playbackPosition: 0,
                playerFontStyle: "wide"
            )
            if case .missing = savedSettings { writeSettingsDocument() }
        }

        library.favorites = Set(persistedSettings.favoriteTracks)
        library.collection = persistedSettings.libraryCollection.flatMap(LibraryCollection.init(rawValue:)) ?? .all
        library.importedAt = persistedSettings.importedTrackDates ?? [:]

        library.restorePlaylists()
    }

    func savePlaylists() {
        library.savePlaylists()
        publishWidgetRecommendations()
    }

    func saveSettings() {
        guard !isRestoringPersistentState else { return }

        persistedSettings.favoriteTracks = library.favorites.sorted()
        persistedSettings.shuffleEnabled = playback.shuffle
        persistedSettings.repeatEnabled = playback.repeats
        persistedSettings.libraryCollection = library.collection.rawValue
        persistedSettings.importedTrackDates = library.importedAt

        let queue = currentQueue
        let selected = currentPlaybackTrack() ?? playback.index.flatMap { queue.indices.contains($0) ? queue[$0] : nil }
        if let selected {
            let filename = selected.url.lastPathComponent
            if playback.audio?.url == selected.url, let player = playback.audio {
                persistedSettings.playbackPosition = player.currentTime
            } else if persistedSettings.lastTrackFile != filename {
                persistedSettings.playbackPosition = 0
            }
            persistedSettings.lastTrackFile = filename
        }
        persistedSettings.queue = playbackQueueSnapshot()

        writeSettingsDocument()
        scheduleWidgetRecommendationsPublish()
    }

    private func writeSettingsDocument() {
        writeJSON(persistedSettings, to: library.settingsFileURL)
    }

    private func writeJSON<T: Encodable>(_ value: T, to url: URL) {
        LocalStateFiles.save(value, at: url)
    }
}
