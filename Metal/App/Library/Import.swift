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

extension ViewController {
    func discoverExternalAudioChanges() {
        let folder = library.songsDirectoryURL
        let documents = library.metalRootDirectoryURL
        let old = library.observedAudioFiles
        let generation = libraryLoadGeneration
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let files = try? LocalAudioFiles.urls(in: folder) else { return }
            let signatures = LocalAudioFiles.signatures(files)
            let rootImports = (try? LocalAudioFiles.urls(in: documents)) ?? []
            let addedAtRoot = rootImports.contains { signatures[$0.lastPathComponent] == nil }
            guard signatures != old || addedAtRoot else { return }
            DispatchQueue.main.async {
                guard let self, self.libraryLoadGeneration == generation else { return }
                self.loadLocalTracks()
            }
        }
    }

    func loadLocalTracks() {
        do {
            let (audioFiles, invalidated, uncachedURLs) = try library.scan()
            libraryLoadGeneration += 1
            let generation = libraryLoadGeneration
            libraryMetadataTask?.cancel()
            refreshIntelligenceIndex(files: audioFiles, invalidated: invalidated)

            filterTracks()
            if playback.items.isEmpty {
                playback.source = .library
                playback.items = library.tracks
            }
            prepareAudioVibes()
            for track in library.tracks { Track.prepareThumbnail(for: track.url, visible: false) }
            rebuildFiltersRow()
            saveSettings()

            if !uncachedURLs.isEmpty {
                libraryMetadataTask = Task.detached(priority: .utility) { [weak self] in
                    var loaded: [String: TrackMetadataSnapshot] = [:]
                    for url in uncachedURLs {
                        guard !Task.isCancelled else { return }
                        loaded[url.lastPathComponent] = await Track.loadMetadata(for: url, parseMood: Mood.explicitLabels)
                    }
                    await MainActor.run {
                        guard let self, generation == self.libraryLoadGeneration else { return }
                        self.libraryMetadataTask = nil
                        self.applyLoadedTrackMetadata(loaded)
                    }
                }
            }
        } catch {
            print("Failed to scan songs directory: \(error)")
            intelligenceLibraryError = error.localizedDescription
        }

        scheduleWidgetRecommendationsPublish()
        if UIApplication.shared.applicationState == .active { updateInvitations() }
    }

    func applyLoadedTrackMetadata(_ loaded: [String: TrackMetadataSnapshot]) {
        guard !loaded.isEmpty else { return }
        let playingFilename = playback.audio?.url?.lastPathComponent
        let selectedFilename = playback.index.flatMap { index in
            currentQueue.indices.contains(index) ? currentQueue[index].url.lastPathComponent : nil
        }

        library.mergeMetadata(loaded)
        let byID = Dictionary(library.tracks.map { ($0.url.lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
        playback.items = playback.items.compactMap { byID[$0.url.lastPathComponent] }
        filterTracks()

        let currentFilename = !playback.isLoading
            ? playingFilename ?? selectedFilename
            : selectedFilename ?? playingFilename
        if let currentFilename,
           let newIndex = playback.index.flatMap({ currentQueue.indices.contains($0) && currentQueue[$0].url.lastPathComponent == currentFilename ? $0 : nil })
                ?? currentQueue.lastIndex(where: { $0.url.lastPathComponent == currentFilename }) {
            playback.index = newIndex
        }
        if playingFilename != nil {
            updateMiniPlayerUI()
            updateNowPlayingInfo()
        }
        tableView.reloadData()
        scheduleWidgetRecommendationsPublish()
        refreshCollectionMenus()
    }

    @objc func importMusicButtonTapped() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item, .data, .audio], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = true
        present(picker, animated: true, completion: nil)
    }

    // MARK: - UIDocumentPickerDelegate

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if controller.view.tag == 9321 {
            defer { lyricsImportTrack = nil }
            guard let url = urls.first, let track = lyricsImportTrack else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url), data.count <= 2_000_000,
               let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) {
                acceptLyrics(text, track: track, format: url.pathExtension.lowercased())
            } else { showToast(message: "Unable to read lyrics file", success: false) }
            return
        }
        library.importFiles(urls) { [weak self] completed in
            guard let self else { return }
            guard !completed.isEmpty else {
                self.showToast(message: "Could not import music", success: false)
                return
            }
            let now = Date().timeIntervalSince1970
            for id in completed where self.library.importedAt[id] == nil { self.library.importedAt[id] = now }
            self.loadLocalTracks()
            Background.shared.didImport(completed)
            self.showToast(message: "Imported \(completed.count) song(s)", success: true)
        }
    }
}
